defmodule AaaspEx.Mcp.ToolBridgeTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias AaaspEx.Mcp.ToolBridge

  describe "to_tools/3" do
    test "converts MCP tool definitions to ReqLLM tools" do
      mcp_tools = [
        %{
          "name" => "dimensional_analysis",
          "description" => "Check dimensional consistency of an equation",
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "equation" => %{"type" => "string", "description" => "The equation to check"}
            },
            "required" => ["equation"]
          }
        },
        %{
          "name" => "verify_limits",
          "description" => "Verify limiting cases",
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "expression" => %{"type" => "string"}
            }
          }
        }
      ]

      tools = ToolBridge.to_tools(mcp_tools, self())

      assert length(tools) == 2

      assert [%ReqLLM.Tool{} = tool1, %ReqLLM.Tool{} = tool2] = tools
      assert tool1.name == "dimensional_analysis"
      assert tool1.description == "Check dimensional consistency of an equation"

      assert %{"input_schema" => %{"required" => ["equation"]}} =
               ReqLLM.Tool.to_schema(tool1, :anthropic)

      assert tool2.name == "verify_limits"
    end

    test "applies prefix to tool names" do
      mcp_tools = [
        %{
          "name" => "search",
          "description" => "Search something",
          "inputSchema" => %{"type" => "object", "properties" => %{}}
        }
      ]

      tools = ToolBridge.to_tools(mcp_tools, self(), prefix: "physics_")

      assert [tool] = tools
      assert tool.name == "physics_search"
    end

    test "handles tools with no inputSchema" do
      mcp_tools = [
        %{"name" => "no_args", "description" => "A tool with no parameters"}
      ]

      tools = ToolBridge.to_tools(mcp_tools, self())

      assert [tool] = tools
      assert tool.name == "no_args"
      assert tool.parameter_schema == %{"type" => "object", "properties" => %{}}
    end

    test "handles tools with no description" do
      mcp_tools = [
        %{
          "name" => "mystery",
          "inputSchema" => %{"type" => "object", "properties" => %{}}
        }
      ]

      tools = ToolBridge.to_tools(mcp_tools, self())

      assert [tool] = tools
      assert tool.description == "MCP tool: mystery"
    end

    test "leaves out a tool that ReqLLM refuses and keeps the others" do
      {tools, log} =
        with_log(fn ->
          ToolBridge.to_tools([%{"name" => "admin.list"}, %{"name" => "search"}], self())
        end)

      assert [%{name: "search"}] = tools
      assert log =~ "left out admin.list"
    end

    test "a server that is gone or does not answer is an error for the model, not an exit" do
      gone = spawn(fn -> :ok end)
      silent = start_supervised!({Agent, fn -> :ok end})
      :sys.suspend(silent)

      for pid <- [gone, silent] do
        [tool] = ToolBridge.to_tools([%{"name" => "search"}], pid, timeout: 20)
        assert {{:error, message}, _log} = with_log(fn -> ReqLLM.Tool.execute(tool, %{}) end)
        assert is_binary(message)
      end
    end
  end
end
