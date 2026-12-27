defmodule AaaspEx.Executor.JidoReActToolsTest do
  # A whole run: a local socket plays Anthropic, and the HTTP client plays the web and an MCP server.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AaaspEx.{AgentDef, RunContext}
  alias AaaspEx.Executor.JidoReAct

  defmodule Client do
    @behaviour AaaspEx.Http

    @impl true
    def request(%{host: "tools.test"} = request, _opts) do
      message = Jason.decode!(request.body)

      answer =
        case message["method"] do
          "initialize" -> %{"serverInfo" => %{"name" => "stand-in"}}
          "tools/list" -> %{"tools" => [%{"name" => "greet", "inputSchema" => schema()}]}
          "tools/call" -> greet(message["params"])
          "notifications/initialized" -> nil
        end

      body =
        if answer,
          do: Jason.encode!(%{jsonrpc: "2.0", id: message["id"], result: answer}),
          else: ""

      {:ok,
       %Finch.Response{status: 200, headers: [{"content-type", "application/json"}], body: body}}
    end

    def request(_request, _opts), do: {:ok, %Finch.Response{status: 200, body: "a page"}}

    defp schema,
      do: %{
        "type" => "object",
        "properties" => %{"name" => %{"type" => "string"}},
        "required" => ["name"]
      }

    defp greet(%{"name" => "greet", "arguments" => %{"name" => name}}),
      do: text("Hello, #{name}!")

    defp greet(_), do: Map.put(text("name is missing"), "isError", true)

    defp text(text), do: %{"content" => [%{"type" => "text", "text" => text}]}
  end

  setup do
    put_env(:aaasp_ex, :http_client, Client)
  end

  test "a tool of an MCP server is offered to the model and called" do
    assert {offered, [answer]} = run([{"remote_greet", %{"name" => "Ada"}}])

    assert %{"input_schema" => %{"required" => ["name"]}} =
             Enum.find(offered, &(&1["name"] == "remote_greet"))

    assert answer =~ "Hello, Ada!"
  end

  test "an error of an MCP server goes back to the model" do
    assert {_offered, [answer]} = run([{"remote_greet", %{}}])
    assert answer =~ "name is missing"
  end

  test "the built-in tools work in the same run" do
    calls = [
      {"search_web", %{"query" => "elixir"}},
      {"read_url", %{"url" => "https://example.com/"}},
      {"http_request", %{"url" => "https://example.com/"}}
    ]

    assert {offered, [search, page, response]} = run(calls)

    assert Enum.sort(Enum.map(offered, & &1["name"])) == [
             "http_request",
             "read_url",
             "remote_greet",
             "search_web"
           ]

    assert search =~ "results"
    assert page =~ "a page"
    assert response =~ "a page"
  end

  # A custom tool whose callback exits, which ReqLLM lets end the run.
  defmodule Exits do
    def to_tool(_context) do
      ReqLLM.Tool.new!(
        name: "exits",
        description: "Exits",
        parameter_schema: %{"type" => "object"},
        callback: fn _ -> exit(:boom) end
      )
    end
  end

  test "the MCP servers are disconnected when the loop ends with an exit" do
    put_env(:aaasp_ex, :tools, %{"exits" => Exits})

    put_env(:req_llm, :anthropic,
      base_url:
        "http://127.0.0.1:#{serve([message("tool_use", [%{type: "tool_use", id: "call_0", name: "exits", input: %{}}])])}"
    )

    agent_def = %AgentDef{
      executor: "jido_react",
      tools: ["exits"],
      mcp_servers: [%{"transport" => "sse", "url" => "http://tools.test/", "prefix" => "remote_"}]
    }

    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}
    before = mcp_clients()

    capture_log(fn ->
      assert catch_exit(JidoReAct.execute(ctx, agent_def, "sk-test")) == :boom
    end)

    assert mcp_clients() -- before == []
  end

  test "a run that reaches max_iterations returns the usage of its calls" do
    use_tool =
      message("tool_use", [
        %{type: "tool_use", id: "call_0", name: "search_web", input: %{"query" => "elixir"}}
      ])

    put_env(:req_llm, :anthropic, base_url: "http://127.0.0.1:#{serve([use_tool, use_tool])}")

    agent_def = %AgentDef{
      executor: "jido_react",
      tools: ["search_web"],
      model_config: %{"max_iterations" => 2}
    }

    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}

    assert {{:error, :max_iterations_exceeded, %{"input_tokens" => 6, "output_tokens" => 4}},
            _log} =
             with_log(fn -> JidoReAct.execute(ctx, agent_def, "sk-test") end)
  end

  test "a run whose LLM call fails returns the usage of the calls before it" do
    use_tool =
      message("tool_use", [
        %{type: "tool_use", id: "call_0", name: "search_web", input: %{"query" => "elixir"}}
      ])

    failure =
      {500, Jason.encode!(%{type: "error", error: %{type: "api_error", message: "overloaded"}})}

    put_env(:req_llm, :anthropic, base_url: "http://127.0.0.1:#{serve([use_tool, failure])}")

    agent_def = %AgentDef{executor: "jido_react", tools: ["search_web"]}
    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}

    assert {{:error, _reason, %{"input_tokens" => 3, "output_tokens" => 2}}, _log} =
             with_log(fn -> JidoReAct.execute(ctx, agent_def, "sk-test") end)
  end

  defp mcp_clients do
    for pid <- Process.list(),
        {:dictionary, dict} <- [Process.info(pid, :dictionary)],
        dict[:"$initial_call"] == {AaaspEx.Mcp.Client, :init, 1},
        do: pid
  end

  # The model makes `calls`, then says "done". Returns the tools it was offered and the answers it got.
  defp run(calls) do
    uses =
      for {{name, input}, i} <- Enum.with_index(calls),
          do: %{type: "tool_use", id: "call_#{i}", name: name, input: input}

    put_env(:req_llm, :anthropic,
      base_url:
        "http://127.0.0.1:#{serve([message("tool_use", uses), message("end_turn", [%{type: "text", text: "done"}])])}"
    )

    agent_def = %AgentDef{
      executor: "jido_react",
      tools: ["search_web", "read_url", "http_request"],
      mcp_servers: [%{"transport" => "sse", "url" => "http://tools.test/", "prefix" => "remote_"}]
    }

    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}

    assert {{:ok, "done", %{"input_tokens" => 6}}, _log} =
             with_log(fn -> JidoReAct.execute(ctx, agent_def, "sk-test") end)

    assert_received {:asked, %{"tools" => offered}}
    assert_received {:asked, %{"messages" => messages}}

    answers =
      for %{"content" => parts} when is_list(parts) <- messages,
          %{"type" => "tool_result"} = part <- parts,
          do: inspect(part["content"])

    {offered, answers}
  end

  defp message(stop_reason, content) do
    Jason.encode!(%{
      id: "msg_1",
      type: "message",
      role: "assistant",
      model: "claude-haiku-4-5-20251001",
      content: content,
      stop_reason: stop_reason,
      usage: %{input_tokens: 3, output_tokens: 2}
    })
  end

  # Gives one answer per connection, and sends the test what was asked. An answer is a body or `{status, body}`.
  defp serve(answers) do
    test = self()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)

    start_supervised!(
      {Task,
       fn ->
         for answer <- answers do
           {status, answer} = if is_tuple(answer), do: answer, else: {200, answer}
           {:ok, socket} = :gen_tcp.accept(listener)
           send(test, {:asked, socket |> read("") |> Jason.decode!()})

           :ok =
             :gen_tcp.send(
               socket,
               "HTTP/1.1 #{status} X\r\ncontent-type: application/json\r\nconnection: close\r\ncontent-length: #{byte_size(answer)}\r\n\r\n#{answer}"
             )

           :gen_tcp.close(socket)
         end
       end}
    )

    port
  end

  defp read(socket, request) do
    with [head, body] <- String.split(request, "\r\n\r\n", parts: 2),
         [_, length] = Regex.run(~r/content-length: (\d+)/i, head),
         true <- byte_size(body) == String.to_integer(length) do
      body
    else
      _ ->
        {:ok, more} = :gen_tcp.recv(socket, 0, 5_000)
        read(socket, request <> more)
    end
  end

  defp put_env(app, key, value) do
    previous = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case previous do
        {:ok, previous} -> Application.put_env(app, key, previous)
        :error -> Application.delete_env(app, key)
      end
    end)
  end
end
