defmodule AaaspEx.Mcp.Transport.Stdio do
  @grace_ms 500

  @moduledoc """
  MCP transport over stdio — spawns a local process and communicates
  via newline-delimited JSON on stdin/stdout.

  The process starts with only the environment variables given in `:env`;
  nothing is inherited from the BEAM's own environment (not even `PATH`).

  Incoming messages are forwarded to the `owner` process as
  `{:mcp_message, map()}`.

  Stopping the transport closes the server's stdin, then gives the server
  #{@grace_ms} ms to exit. Whatever is still running in its process group
  after that (a server that ignores EOF, or a child of a wrapper such as
  `npx` or `sh`) gets SIGTERM, then SIGKILL after another #{@grace_ms} ms.
  """

  @behaviour AaaspEx.Mcp.Transport

  use GenServer
  require Logger

  defstruct [:port, :os_pid, :owner, :buffer]

  @impl AaaspEx.Mcp.Transport
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @impl AaaspEx.Mcp.Transport
  def send_message(transport, message) do
    GenServer.call(transport, {:send, message})
  end

  @impl AaaspEx.Mcp.Transport
  def stop(transport) do
    GenServer.stop(transport, :normal)
  end

  # -- GenServer --

  @impl true
  def init(opts) do
    command = Keyword.fetch!(opts, :command)
    args = Keyword.get(opts, :args, [])
    env = Keyword.get(opts, :env, [])
    owner = Keyword.fetch!(opts, :owner)

    case System.find_executable(command) do
      nil -> {:stop, {:executable_not_found, command}}
      path -> open_port(to_charlist(path), args, env, owner)
    end
  end

  defp open_port(executable, args, env, owner) do
    port_opts = [
      :binary,
      :exit_status,
      :use_stdio,
      {:args, args},
      {:env, port_env(env)},
      {:line, 1_048_576}
    ]

    port = Port.open({:spawn_executable, executable}, port_opts)
    # nil if the program has already exited; there is then nothing to stop.
    os_pid = with {:os_pid, pid} <- Port.info(port, :os_pid), do: pid

    {:ok, %__MODULE__{port: port, os_pid: os_pid, owner: owner, buffer: ""}}
  rescue
    # A failed Port.open (or env conversion) carries the server's arguments
    # and env values in its stacktrace or message, so only the kind of error
    # leaves this process: a POSIX code such as :eacces, else the exception.
    e -> {:stop, {:port_open_failed, error_kind(e)}}
  end

  defp error_kind(%ErlangError{original: code}) when is_atom(code), do: code
  defp error_kind(e), do: e.__struct__

  # Port `:env` only adds to the inherited environment, so every inherited
  # variable the spec does not name is unset explicitly.
  defp port_env(env) do
    named = Map.new(env, fn {k, v} -> {to_string(k), to_string(v)} end)

    unset =
      for name <- Map.keys(System.get_env()), not Map.has_key?(named, name) do
        {to_charlist(name), false}
      end

    unset ++ Enum.map(named, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)
  end

  @impl true
  def handle_call({:send, message}, _from, state) do
    json = Jason.encode!(message)
    Port.command(state.port, json <> "\n")
    {:reply, :ok, state}
  end

  @impl true
  def handle_info({port, {:data, {:eol, line}}}, %{port: port} = state) do
    line = state.buffer <> line

    case Jason.decode(line) do
      {:ok, msg} ->
        send(state.owner, {:mcp_message, msg})

      {:error, _} ->
        Logger.debug("[MCP.Stdio] non-JSON line: #{inspect(line)}")
    end

    {:noreply, %{state | buffer: ""}}
  end

  def handle_info({port, {:data, {:noeol, chunk}}}, %{port: port} = state) do
    {:noreply, %{state | buffer: state.buffer <> chunk}}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    send(state.owner, {:mcp_transport_closed, status})
    {:stop, {:server_exited, status}, state}
  end

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, %{port: port, os_pid: os_pid}) do
    if Port.info(port), do: Port.close(port)
    stop_process_group(os_pid)
    :ok
  end

  # The BEAM starts every port program in a session of its own (setsid), so
  # its OS pid is also the id of a process group holding it and its children.
  defp stop_process_group(nil), do: :ok

  defp stop_process_group(os_pid) do
    if System.find_executable("kill"),
      do: signal_process_group(os_pid),
      else: Logger.warning("[MCP.Stdio] no kill command; server #{os_pid} may outlive its run")
  end

  defp signal_process_group(os_pid) do
    group = "-#{os_pid}"

    with false <- gone_within?(group, @grace_ms),
         _ <- kill(["-TERM", "--", group]),
         false <- gone_within?(group, @grace_ms) do
      kill(["-KILL", "--", group])
    end
  end

  defp gone_within?(group, ms) do
    cond do
      not alive?(group) ->
        true

      ms <= 0 ->
        false

      true ->
        Process.sleep(50)
        gone_within?(group, ms - 50)
    end
  end

  defp alive?(group), do: kill(["-0", "--", group]) == 0

  defp kill(args) do
    {_, status} = System.cmd("kill", args, stderr_to_stdout: true)
    status
  end
end
