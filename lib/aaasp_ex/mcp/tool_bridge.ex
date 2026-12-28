defmodule AaaspEx.Mcp.ToolBridge do
  @moduledoc """
  Converts MCP tool definitions into `ReqLLM.Tool` structs.

  The callback of each tool invokes it on the MCP server via
  `AaaspEx.Mcp.Client.call_tool/4`.

  ## Example

      {:ok, client} = AaaspEx.Mcp.Client.start_link(command: "npx", args: ["-y", "my-server"])
      {:ok, mcp_tools} = AaaspEx.Mcp.Client.list_tools(client)
      tools = AaaspEx.Mcp.ToolBridge.to_tools(mcp_tools, client)
      # tools is a list of ReqLLM.Tool structs: pass them to ReqLLM.generate_text/3
  """

  alias AaaspEx.Mcp.Client
  alias AaaspEx.Tools.Callback

  require Logger

  @doc """
  Convert a list of MCP tool definitions to `ReqLLM.Tool` structs.

  Tool names are optionally prefixed to avoid collisions with built-in tools.
  A tool that ReqLLM refuses, for example for a dot in its name, is left out with a
  warning, so the other tools still work.

  ## Options

    * `:prefix` — string prefix for tool names (e.g., `"physics_"`)
    * `:timeout` — timeout for tool calls in ms (default: 60_000)
  """
  @spec to_tools([map()], pid(), keyword()) :: [ReqLLM.Tool.t()]
  def to_tools(mcp_tools, client_pid, opts \\ []) do
    prefix = Keyword.get(opts, :prefix, "")
    timeout = Keyword.get(opts, :timeout, 60_000)

    Enum.flat_map(mcp_tools, fn %{"name" => mcp_name} = tool ->
      case ReqLLM.Tool.new(
             name: prefix <> mcp_name,
             description: tool["description"] || "MCP tool: #{mcp_name}",
             parameter_schema: tool["inputSchema"] || %{"type" => "object", "properties" => %{}},
             callback: &call(client_pid, mcp_name, &1, timeout)
           ) do
        {:ok, tool} ->
          [tool]

        {:error, reason} ->
          Logger.warning("[MCP.ToolBridge] left out #{mcp_name}: #{Exception.message(reason)}")
          []
      end
    end)
  end

  defp call(client_pid, name, arguments, timeout) do
    Logger.debug("[MCP.ToolBridge] calling #{name} with #{inspect(arguments)}")

    with {:error, reason} <-
           Callback.safely(fn -> Client.call_tool(client_pid, name, arguments, timeout) end) do
      Logger.warning("[MCP.ToolBridge] #{name} failed: #{reason}")
      {:error, reason}
    end
  end
end
