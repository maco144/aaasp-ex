defmodule AaaspEx.Mcp.Transport.Stdio do
  @moduledoc """
  MCP transport over stdio — spawns a local process and communicates
  via newline-delimited JSON on stdin/stdout.

  The process starts with only the environment variables given in `:env`;
  nothing is inherited from the BEAM's own environment (not even `PATH`).

  Incoming messages are forwarded to the `owner` process as
  `{:mcp_message, map()}`.
  """

  @behaviour AaaspEx.Mcp.Transport

  use GenServer
  require Logger

  defstruct [:port, :owner, :buffer]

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
      path -> {:ok, open_port(to_charlist(path), args, env, owner)}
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

    %__MODULE__{port: port, owner: owner, buffer: ""}
  end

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
  def terminate(_reason, %{port: port}) do
    if Port.info(port), do: Port.close(port)
    :ok
  end
end
