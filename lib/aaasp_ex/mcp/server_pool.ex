defmodule AaaspEx.Mcp.ServerPool do
  @moduledoc """
  Manages a set of MCP server connections and resolves their tools as
  `ReqLLM.Tool` structs ready for use in executor loops.

  This is the main integration point — callers pass a list of server specs
  and get back a flat list of tools plus a cleanup function.

  ## Example

      servers = [
        %{transport: "stdio", command: "npx", args: ["-y", "get-physics-done"], prefix: "physics_"},
        %{transport: "sse", url: "https://mcp.example.com/mcp", prefix: "remote_"}
      ]

      {:ok, tools, cleanup_fn} = AaaspEx.Mcp.ServerPool.connect_and_resolve(servers)
      # tools is a list of ReqLLM.Tool structs — use in ReAct loop
      # call cleanup_fn.() when done to disconnect all servers
  """

  alias AaaspEx.Mcp.{Client, ToolBridge}
  require Logger

  @type server_spec :: %{
          optional(:transport) => String.t(),
          optional(:command) => String.t(),
          optional(:args) => [String.t()],
          optional(:env) => [{String.t(), String.t()}],
          optional(:url) => String.t(),
          optional(:headers) => [{String.t(), String.t()}],
          optional(:prefix) => String.t()
        }

  @doc """
  Connect to all MCP servers, discover their tools, and return them as
  `ReqLLM.Tool` structs.

  Returns `{:ok, tools, cleanup_fn}` where `cleanup_fn` is a zero-arity
  function that disconnects all servers. The caller is responsible for
  invoking cleanup when the run completes. Should the owner exit without
  doing so, each client stops on its own and its server with it.

  ## Options

    * `:timeout` — per server, in milliseconds (default: `60_000`)
    * `:owner` — the process whose exit stops the clients (default: the caller)

  On partial failure, servers that connected successfully are still returned
  and the failed servers are logged.
  """
  @spec connect_and_resolve([server_spec()], keyword()) ::
          {:ok, [ReqLLM.Tool.t()], (-> :ok)} | {:error, term()}
  def connect_and_resolve(server_specs, opts \\ []) when is_list(server_specs) do
    timeout = Keyword.get(opts, :timeout, 60_000)
    owner = Keyword.get(opts, :owner, self())

    results =
      server_specs
      |> Task.async_stream(
        fn spec -> connect_one(spec, owner, timeout) end,
        timeout: timeout + 5_000,
        on_timeout: :kill_task
      )
      |> Enum.to_list()

    {successes, failures} =
      Enum.split_with(results, fn
        {:ok, {:ok, _}} -> true
        _ -> false
      end)

    for failure <- failures do
      Logger.warning("[MCP.ServerPool] server failed to connect: #{inspect(failure)}")
    end

    connected =
      Enum.map(successes, fn {:ok, {:ok, data}} -> data end)

    all_tools = Enum.flat_map(connected, fn %{tools: tools} -> tools end)
    pids = Enum.map(connected, fn %{pid: pid} -> pid end)

    cleanup = fn ->
      Enum.each(pids, fn pid ->
        try do
          Client.disconnect(pid)
        catch
          :exit, _ -> :ok
        end
      end)

      :ok
    end

    {:ok, all_tools, cleanup}
  end

  # Runs in its own task. The client is linked to that task, so a server that
  # dies while connecting would take the task, and with it the caller of
  # `connect_and_resolve/2`, down. Trapping exits and catching a call that
  # exits turns both into an `{:error, _}` that is logged like any other. A
  # client that started but could not be used is stopped, not left running.
  # The task ends once the tools are listed, so the client also watches
  # `owner` (by default the caller) and stops when it exits.
  defp connect_one(spec, owner, timeout) do
    Process.flag(:trap_exit, true)
    transport = Map.get(spec, :transport, Map.get(spec, "transport", "stdio"))

    with {:ok, pid} <- Client.start_link([{:owner, owner} | build_client_opts(transport, spec)]) do
      case resolve_tools(pid, spec, transport, timeout) do
        {:ok, _} = ok ->
          ok

        error ->
          Process.exit(pid, :kill)
          error
      end
    end
  end

  defp resolve_tools(pid, spec, transport, timeout) do
    prefix = Map.get(spec, :prefix, Map.get(spec, "prefix", ""))

    with {:ok, mcp_tools} <- Client.list_tools(pid, timeout) do
      tools = ToolBridge.to_tools(mcp_tools, pid, prefix: prefix, timeout: timeout)
      label = transport_label(transport, spec)

      Logger.info("[MCP.ServerPool] connected to #{label} — #{length(tools)} tools discovered")

      {:ok, %{pid: pid, tools: tools, label: label}}
    end
  catch
    :exit, reason -> {:error, reason}
  end

  defp build_client_opts("sse", spec) do
    url = Map.get(spec, :url) || Map.fetch!(spec, "url")
    headers = Map.get(spec, :headers, Map.get(spec, "headers", []))

    [transport: :sse, url: url, headers: headers]
  end

  defp build_client_opts(_stdio, spec) do
    command = Map.get(spec, :command) || Map.fetch!(spec, "command")
    args = Map.get(spec, :args, Map.get(spec, "args", []))
    env = Map.get(spec, :env, Map.get(spec, "env", []))

    [transport: :stdio, command: command, args: args, env: env]
  end

  defp transport_label("sse", spec),
    do: "SSE #{AaaspEx.Http.loggable_url(Map.get(spec, :url) || Map.get(spec, "url", "?"))}"

  defp transport_label(_, spec) do
    command = Map.get(spec, :command) || Map.get(spec, "command", "?")
    args = Map.get(spec, :args, Map.get(spec, "args", []))
    "#{command} #{Enum.join(args, " ")}"
  end
end
