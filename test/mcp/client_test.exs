defmodule AaaspEx.Mcp.ClientTest do
  use ExUnit.Case, async: true

  alias AaaspEx.Mcp.Client

  @fake_server """
  import sys, json

  def send(msg):
      sys.stdout.write(json.dumps(msg) + "\\n")
      sys.stdout.flush()

  for line in sys.stdin:
      msg = json.loads(line.strip())
      if msg.get("method") == "initialize":
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {
              "protocolVersion": "2024-11-05",
              "serverInfo": {"name": "test-server", "version": "0.1.0"},
              "capabilities": {"tools": {}}
          }})
      elif msg.get("method") == "notifications/initialized":
          pass
      elif msg.get("method") == "tools/list":
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {
              "tools": [
                  {"name": "greet", "description": "Say hello",
                   "inputSchema": {"type": "object",
                                   "properties": {"name": {"type": "string"}},
                                   "required": ["name"]}}
              ]
          }})
      elif msg.get("method") == "tools/call":
          name = msg["params"].get("arguments", {}).get("name", "world")
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {
              "content": [{"type": "text", "text": "Hello, " + name + "!"}]
          }})
  """

  @refuses_init """
  import sys, json

  for line in sys.stdin:
      msg = json.loads(line.strip())
      if "id" in msg:
          sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": msg["id"],
              "error": {"code": -32602, "message": "unsupported protocol version"}}) + "\\n")
          sys.stdout.flush()
  """

  # Answers initialize after 300 ms; writes the file in argv[1] on a tools/call.
  @slow_init """
  import sys, json, time

  def send(msg):
      sys.stdout.write(json.dumps(msg) + "\\n")
      sys.stdout.flush()

  for line in sys.stdin:
      msg = json.loads(line.strip())
      if msg.get("method") == "initialize":
          time.sleep(0.3)
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {"serverInfo": {"name": "slow"}}})
      elif msg.get("method") == "tools/list":
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {"tools": []}})
      elif msg.get("method") == "tools/call":
          open(sys.argv[1], "w").close()
          send({"jsonrpc": "2.0", "id": msg["id"], "result": {"content": []}})
  """

  describe "start_link/1" do
    test "connects to a stdio MCP server and can list/call tools" do
      {:ok, client} =
        Client.start_link(
          command: "python3",
          args: ["-c", @fake_server]
        )

      # List tools
      assert {:ok, tools} = Client.list_tools(client)
      assert [%{"name" => "greet", "description" => "Say hello"}] = tools

      # Call a tool
      assert {:ok, "Hello, Claude!"} = Client.call_tool(client, "greet", %{"name" => "Claude"})

      # Clean disconnect
      Client.disconnect(client)
    end

    test "handles multiple sequential tool calls" do
      {:ok, client} =
        Client.start_link(
          command: "python3",
          args: ["-c", @fake_server]
        )

      assert {:ok, "Hello, Alice!"} = Client.call_tool(client, "greet", %{"name" => "Alice"})
      assert {:ok, "Hello, Bob!"} = Client.call_tool(client, "greet", %{"name" => "Bob"})

      Client.disconnect(client)
    end
  end

  describe "initialize" do
    test "a call made before the server answers initialize waits for it" do
      {:ok, client} = Client.start_link(command: "python3", args: ["-c", @fake_server])

      assert {:ok, [%{"name" => "greet"}]} = Client.list_tools(client)

      Client.disconnect(client)
    end

    test "calls fail with the error when the server refuses initialize" do
      {:ok, client} = Client.start_link(command: "python3", args: ["-c", @refuses_init])

      assert {:error, {:initialize_failed, %{"code" => -32602}}} = Client.list_tools(client)

      assert {:error, {:initialize_failed, %{"code" => -32602}}} =
               Client.call_tool(client, "greet", %{"name" => "Claude"})

      Client.disconnect(client)
    end

    @tag :tmp_dir
    test "a call whose caller timed out before initialize is not sent", %{tmp_dir: dir} do
      called = Path.join(dir, "called")
      {:ok, client} = Client.start_link(command: "python3", args: ["-c", @slow_init, called])

      assert {:timeout, _} = catch_exit(Client.call_tool(client, "greet", %{}, 50))
      assert {:ok, []} = Client.list_tools(client)
      refute File.exists?(called)

      Client.disconnect(client)
    end
  end
end
