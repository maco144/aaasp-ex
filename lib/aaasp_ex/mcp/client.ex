defmodule AaaspEx.Mcp.Client do
  @moduledoc """
  MCP (Model Context Protocol) client for connecting to external tool servers.

  Manages the lifecycle of an MCP server connection over stdio or SSE transport.
  Handles the JSON-RPC 2.0 protocol, initialization handshake, tool discovery,
  and tool invocation.

  ## Stdio (local process)

      {:ok, client} = AaaspEx.Mcp.Client.start_link(
        transport: :stdio,
        command: "npx",
        args: ["-y", "some-mcp-server"]
      )

  ## SSE (remote HTTP server)

      {:ok, client} = AaaspEx.Mcp.Client.start_link(
        transport: :sse,
        url: "https://mcp.example.com/mcp"
      )

  ## Common API

      {:ok, tools} = AaaspEx.Mcp.Client.list_tools(client)
      {:ok, result} = AaaspEx.Mcp.Client.call_tool(client, "tool_name", %{"arg" => "value"})
      AaaspEx.Mcp.Client.disconnect(client)
  """

  use GenServer
  require Logger

  @call_timeout 60_000

  defstruct [
    :transport_mod,
    :transport_pid,
    :next_id,
    :pending,
    :server_info,
    # :pending until the server answers `initialize`, then :ok or {:error, error}
    :init,
    # calls that arrived before that answer, newest first, as
    # {kind, method, params, from, deadline}
    :waiting,
    # monitor of the `:owner` process, or nil
    :owner_ref
  ]

  # -- Public API --

  @doc """
  Start an MCP client and connect to the server.

  ## Options

    * `:transport` — `:stdio` (default) or `:sse`

    * `:owner` — a pid; when that process exits, the client stops and its
      server with it. Use it when the client must not outlive the process
      that needs it, even if that process never calls `disconnect/1`

  ### Stdio options
    * `:command` — executable to spawn (required)
    * `:args` — list of command arguments (default: `[]`)
    * `:env` — list of `{key, value}` env vars (default: `[]`); the process
      gets only these, nothing from the BEAM environment

  ### SSE options
    * `:url` — HTTP endpoint URL (required)
    * `:headers` — extra HTTP headers (default: `[]`)
  """
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc "List tools exposed by the connected MCP server."
  def list_tools(client, timeout \\ @call_timeout) do
    GenServer.call(client, {:list_tools, deadline(timeout)}, timeout)
  end

  @doc "Call a tool on the MCP server with the given arguments."
  def call_tool(client, tool_name, arguments \\ %{}, timeout \\ @call_timeout) do
    GenServer.call(client, {:call_tool, tool_name, arguments, deadline(timeout)}, timeout)
  end

  # When the caller stops waiting, in monotonic milliseconds.
  defp deadline(:infinity), do: :infinity
  defp deadline(timeout), do: System.monotonic_time(:millisecond) + timeout

  @doc "Gracefully disconnect from the MCP server."
  def disconnect(client) do
    GenServer.stop(client, :normal)
  end

  # -- GenServer callbacks --

  @impl true
  def init(opts) do
    owner_ref = if owner = Keyword.get(opts, :owner), do: Process.monitor(owner)
    transport_type = Keyword.get(opts, :transport, :stdio)
    {transport_mod, transport_opts} = build_transport_opts(transport_type, opts)

    with {:ok, transport_pid} <- transport_mod.start_link([{:owner, self()} | transport_opts]),
         state = %__MODULE__{
           transport_mod: transport_mod,
           transport_pid: transport_pid,
           next_id: 1,
           pending: %{},
           server_info: nil,
           init: :pending,
           waiting: [],
           owner_ref: owner_ref
         },
         {:ok, state} <-
           request(
             state,
             "initialize",
             %{
               protocolVersion: "2024-11-05",
               capabilities: %{},
               clientInfo: %{name: "aaasp-ex", version: "0.1.0"}
             },
             :initialize
           ) do
      {:ok, state}
    else
      {:error, reason, _state} -> {:stop, reason}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:list_tools, deadline}, from, state) do
    call_server(state, {:list_tools, "tools/list", %{}, from, deadline})
  end

  def handle_call({:call_tool, name, arguments, deadline}, from, state) do
    params = %{name: name, arguments: arguments}
    call_server(state, {:call_tool, "tools/call", params, from, deadline})
  end

  # A call made before the server has answered `initialize` waits for that
  # answer; once `initialize` has failed, every call fails with that error.
  defp call_server(%{init: :pending} = state, call) do
    {:noreply, %{state | waiting: [call | state.waiting]}}
  end

  defp call_server(%{init: :ok} = state, {kind, method, params, from, _deadline}) do
    case request(state, method, params, {kind, from}) do
      {:ok, state} -> {:noreply, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  defp call_server(%{init: {:error, error}} = state, _call) do
    {:reply, {:error, {:initialize_failed, error}}, state}
  end

  # Settles the calls that were waiting for `initialize`, oldest first. A call
  # whose caller has already timed out is dropped, so that a tool does not run
  # after its caller gave up on it.
  defp release_waiting(state) do
    now = System.monotonic_time(:millisecond)

    state.waiting
    |> Enum.reverse()
    |> Enum.filter(fn {_, _, _, _, deadline} -> deadline == :infinity or deadline > now end)
    |> Enum.reduce(%{state | waiting: []}, fn {_, _, _, from, _} = call, state ->
      case call_server(state, call) do
        {:noreply, state} ->
          state

        {:reply, reply, state} ->
          GenServer.reply(from, reply)
          state
      end
    end)
  end

  @impl true
  def handle_info({:mcp_message, msg}, state) do
    {:noreply, handle_message(msg, state)}
  end

  def handle_info({:mcp_transport_closed, status}, state) do
    Logger.warning("[MCP] transport closed: #{inspect(status)}")

    for {_id, pending} <- state.pending do
      case pending do
        {:list_tools, from} -> GenServer.reply(from, {:error, :transport_closed})
        {:call_tool, from} -> GenServer.reply(from, {:error, :transport_closed})
        _ -> :ok
      end
    end

    for {_kind, _method, _params, from, _deadline} <- state.waiting do
      GenServer.reply(from, {:error, :transport_closed})
    end

    {:stop, {:transport_closed, status}, %{state | pending: %{}, waiting: []}}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{owner_ref: ref} = state) do
    {:stop, :normal, state}
  end

  def handle_info(msg, state) do
    Logger.debug("[MCP] unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, %{transport_mod: mod, transport_pid: pid}) when not is_nil(pid) do
    try do
      mod.stop(pid)
    catch
      :exit, _ -> :ok
    end

    :ok
  end

  def terminate(_reason, _state), do: :ok

  # -- Message handling --

  defp handle_message(%{"id" => id, "result" => result}, state) do
    {pending_value, remaining} = Map.pop(state.pending, id)
    state = %{state | pending: remaining}

    case pending_value do
      :initialize ->
        Logger.info("[MCP] initialized: #{inspect(result["serverInfo"])}")

        send_rpc(state, %{
          jsonrpc: "2.0",
          method: "notifications/initialized"
        })

        release_waiting(%{state | server_info: result, init: :ok})

      {:list_tools, from} ->
        tools = Map.get(result, "tools", [])
        GenServer.reply(from, {:ok, tools})
        state

      {:call_tool, from} ->
        content = Map.get(result, "content", [])

        text =
          content
          |> Enum.filter(&(&1["type"] == "text"))
          |> Enum.map_join("\n", & &1["text"])

        is_error = Map.get(result, "isError", false)

        if is_error do
          GenServer.reply(from, {:error, text})
        else
          GenServer.reply(from, {:ok, text})
        end

        state

      nil ->
        Logger.warning("[MCP] response for unknown id=#{id}")
        state
    end
  end

  defp handle_message(%{"id" => id, "error" => error}, state) do
    {pending_value, remaining} = Map.pop(state.pending, id)
    state = %{state | pending: remaining}

    case pending_value do
      nil ->
        Logger.warning("[MCP] error for unknown id=#{id}: #{inspect(error)}")
        state

      :initialize ->
        Logger.error("[MCP] initialization failed: #{inspect(error)}")
        release_waiting(%{state | init: {:error, error}})

      {_, from} ->
        GenServer.reply(from, {:error, error})
        state
    end
  end

  defp handle_message(%{"method" => method}, state) do
    Logger.debug("[MCP] notification: #{method}")
    state
  end

  defp handle_message(msg, state) do
    Logger.debug("[MCP] unhandled message: #{inspect(msg)}")
    state
  end

  # -- Helpers --

  defp next_id(state) do
    {state.next_id, %{state | next_id: state.next_id + 1}}
  end

  # Sends a JSON-RPC request and waits for its answer under `pending`. A request
  # the transport could not deliver (an HTTP error, for example) is not
  # registered, so its caller gets the error at once instead of a timeout.
  defp request(state, method, params, pending) do
    {id, state} = next_id(state)

    case send_rpc(state, %{jsonrpc: "2.0", id: id, method: method, params: params}) do
      :ok -> {:ok, %{state | pending: Map.put(state.pending, id, pending)}}
      {:error, reason} -> {:error, reason, state}
    end
  end

  defp send_rpc(state, message) do
    state.transport_mod.send_message(state.transport_pid, message)
  end

  defp build_transport_opts(:stdio, opts) do
    {AaaspEx.Mcp.Transport.Stdio, Keyword.take(opts, [:command, :args, :env])}
  end

  defp build_transport_opts(:sse, opts) do
    {AaaspEx.Mcp.Transport.Sse, Keyword.take(opts, [:url, :headers])}
  end
end
