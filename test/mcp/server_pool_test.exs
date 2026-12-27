defmodule AaaspEx.Mcp.ServerPoolTest do
  use ExUnit.Case, async: false

  alias AaaspEx.Mcp.ServerPool

  # Answers 500 on http://down.test/, refuses initialize on http://refuses.test/
  # and acts as a one-tool MCP server elsewhere.
  defmodule Http do
    @behaviour AaaspEx.Http

    @impl true
    def request(%Finch.Request{host: "down.test"}, _opts) do
      {:ok, %Finch.Response{status: 500, headers: [], body: "internal error"}}
    end

    def request(%Finch.Request{host: "refuses.test", body: body}, _opts) do
      case Jason.decode!(body) do
        %{"id" => id} ->
          json(%{jsonrpc: "2.0", id: id, error: %{code: -32602, message: "unsupported"}})

        _notification ->
          {:ok, %Finch.Response{status: 202, headers: [], body: ""}}
      end
    end

    def request(%Finch.Request{body: body}, _opts) do
      case Jason.decode!(body) do
        %{"id" => id, "method" => "initialize"} ->
          json(%{jsonrpc: "2.0", id: id, result: %{serverInfo: %{name: "up"}}})

        %{"id" => id, "method" => "tools/list"} ->
          tool = %{name: "greet", description: "Say hello", inputSchema: %{type: "object"}}
          json(%{jsonrpc: "2.0", id: id, result: %{tools: [tool]}})

        _notification ->
          {:ok, %Finch.Response{status: 202, headers: [], body: ""}}
      end
    end

    defp json(msg) do
      {:ok,
       %Finch.Response{
         status: 200,
         headers: [{"content-type", "application/json"}],
         body: Jason.encode!(msg)
       }}
    end
  end

  setup do
    Application.put_env(:aaasp_ex, :http_client, Http)
    on_exit(fn -> Application.delete_env(:aaasp_ex, :http_client) end)
  end

  @up %{transport: "sse", url: "http://up.test/", prefix: "up_"}
  @answers_500 %{transport: "sse", url: "http://down.test/"}
  @refuses_init %{transport: "sse", url: "http://refuses.test/"}
  @missing_command %{command: "aaasp-ex-no-such-command"}
  @exits_at_once %{command: "true"}
  @stalls %{command: "sleep", args: ["5"]}

  for {name, spec} <- [
        {"a server that answers 500", @answers_500},
        {"a server that refuses initialize", @refuses_init},
        {"a command that does not exist", @missing_command},
        {"a server that exits at once", @exits_at_once},
        {"a server that never answers", @stalls}
      ] do
    test "#{name} is left out and the other servers still work" do
      assert {:ok, tools, cleanup} =
               ServerPool.connect_and_resolve([unquote(Macro.escape(spec)), @up], timeout: 500)

      assert [%ReqLLM.Tool{name: "up_greet"}] = tools
      assert :ok = cleanup.()
    end

    test "#{name} alone gives no tools and the caller lives on" do
      assert {:ok, [], cleanup} =
               ServerPool.connect_and_resolve([unquote(Macro.escape(spec))], timeout: 500)

      assert :ok = cleanup.()
    end
  end

  test "a client that started but could not be used is stopped" do
    before = clients()

    assert {:ok, [], _cleanup} = ServerPool.connect_and_resolve([@stalls], timeout: 300)

    assert clients() -- before == []
  end

  # A stdio MCP server with one tool; writes its OS pid to the file in argv[1].
  @writes_pid """
  import json, os, sys

  open(sys.argv[1], "w").write(str(os.getpid()))

  for line in sys.stdin:
      msg = json.loads(line)
      if msg.get("method") == "initialize":
          result = {"serverInfo": {"name": "pid"}}
      elif msg.get("method") == "tools/list":
          result = {"tools": [{"name": "noop", "inputSchema": {"type": "object"}}]}
      else:
          continue
      sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}) + "\\n")
      sys.stdout.flush()
  """

  test "a stdio server stops within a second when the process of the run is killed" do
    pid_file = Path.join(System.tmp_dir!(), "aaasp-ex-pool-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(pid_file) end)

    test = self()

    run =
      spawn(fn ->
        spec = %{command: "python3", args: ["-c", @writes_pid, pid_file]}
        {:ok, tools, _cleanup} = ServerPool.connect_and_resolve([spec], timeout: 5_000)
        send(test, {:connected, tools})
        Process.sleep(:infinity)
      end)

    assert_receive {:connected, [%ReqLLM.Tool{name: "noop"}]}, 5_000
    os_pid = File.read!(pid_file)
    assert os_alive?(os_pid)

    Process.exit(run, :kill)

    assert Enum.any?(1..20, fn _ ->
             Process.sleep(50)
             not os_alive?(os_pid)
           end)
  end

  defp os_alive?(os_pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true))

  defp clients do
    for pid <- Process.list(),
        {:dictionary, dict} <- [Process.info(pid, :dictionary)],
        dict[:"$initial_call"] == {AaaspEx.Mcp.Client, :init, 1},
        do: pid
  end
end
