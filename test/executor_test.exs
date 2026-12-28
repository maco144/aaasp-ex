defmodule AaaspEx.ExecutorTest do
  # The runs use the real ReqLLM client against a local socket that plays Anthropic.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AaaspEx.{AgentDef, Executor, RunContext}
  alias AaaspEx.Executor.{JidoDirect, JidoReAct}
  alias AaaspEx.Tools.Registry

  @ctx %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}

  defmodule Custom do
    @behaviour AaaspEx.Executor

    @impl true
    def execute(ctx, _agent_def, _api_key, opts),
      do: {:ok, "custom: " <> ctx.prompt, %{"opts" => opts}}
  end

  defmodule CustomTool do
    def to_tool(_context),
      do:
        ReqLLM.Tool.new!(
          name: "my_tool",
          description: "Mine",
          callback: fn _ -> {:ok, "mine"} end
        )
  end

  describe "default_model/1" do
    test "is the model of the README table for each provider in it" do
      rows =
        Regex.scan(~r/^\| `"([^"]+)"` \| `"([^"]+)"` \|$/m, File.read!("README.md"),
          capture: :all_but_first
        )

      assert length(rows) == 5

      for [provider, model] <- rows do
        assert Executor.default_model(provider) == model, "provider #{provider}"
      end
    end

    test "is gpt-4o-mini for a provider not in the table" do
      assert Executor.default_model("mistral") == "gpt-4o-mini"
    end

    test "fills in model_spec/1 when model_config has no model" do
      assert Executor.model_spec(%{}) == "anthropic:claude-haiku-4-5-20251001"
      assert Executor.model_spec(%{"provider" => "deepseek"}) == "deepseek:deepseek-chat"
      assert Executor.model_spec(%{"provider" => "groq", "model" => "m"}) == "groq:m"
    end
  end

  describe "build_messages/3" do
    test "puts the context messages between the system prompt and the prompt" do
      context = [
        %{"role" => "user", "content" => "earlier"},
        %{role: :assistant, content: "reply"},
        %{}
      ]

      assert Executor.build_messages("be brief", "hi", context_messages: context) == [
               %{role: "system", content: "be brief"},
               %{role: "user", content: "earlier"},
               %{role: "assistant", content: "reply"},
               %{role: "user", content: ""},
               %{role: "user", content: "hi"}
             ]
    end

    test "leaves out an empty system prompt" do
      assert Executor.build_messages("", "hi") == [%{role: "user", content: "hi"}]
      assert Executor.build_messages(nil, "hi") == [%{role: "user", content: "hi"}]
    end
  end

  describe "JidoDirect.execute/4" do
    test "returns the text and usage, and sends the default model and the context messages" do
      serve([message("end_turn", [%{type: "text", text: "Hel"}, %{type: "text", text: "lo"}])])
      agent_def = %AgentDef{executor: "jido_direct", system_prompt: "be brief"}

      opts = [
        context_messages: [
          %{"role" => "user", "content" => "earlier"},
          %{"role" => "assistant", "content" => "reply"}
        ]
      ]

      assert {{:ok, "Hello", %{"input_tokens" => 3, "output_tokens" => 2}}, _log} =
               with_log(fn -> JidoDirect.execute(@ctx, agent_def, "sk-test", opts) end)

      assert_received {:asked,
                       %{
                         "model" => "claude-haiku-4-5-20251001",
                         "system" => system,
                         "messages" => messages
                       }}

      assert inspect(system) =~ "be brief"

      assert Enum.map(messages, &{&1["role"], text(&1["content"])}) == [
               {"user", "earlier"},
               {"assistant", "reply"},
               {"user", "hi"}
             ]
    end
  end

  describe "JidoReAct.execute/4" do
    test "stops with an error after max_iterations calls" do
      tool_use =
        message("tool_use", [
          %{type: "tool_use", id: "call_0", name: "search_web", input: %{"query" => "x"}}
        ])

      serve([tool_use, tool_use, tool_use])

      agent_def = %AgentDef{
        executor: "jido_react",
        tools: ["search_web"],
        model_config: %{"max_iterations" => 2}
      }

      assert {{:error, :max_iterations_exceeded, %{"input_tokens" => 6, "output_tokens" => 4}},
              _log} =
               with_log(fn -> JidoReAct.execute(@ctx, agent_def, "sk-test") end)

      assert_received {:asked, %{"model" => "claude-haiku-4-5-20251001"}}
      assert_received {:asked, _}
      refute_received {:asked, _}
    end
  end

  describe "custom executors from config" do
    setup do
      put_env(:executors, %{"custom" => Custom, "jido_direct" => Custom})
    end

    test "dispatch runs them, also in place of a built-in" do
      assert Executor.dispatch(@ctx, %AgentDef{executor: "custom"}, nil, a: 1) ==
               {:ok, "custom: hi", %{"opts" => [a: 1]}}

      assert {:ok, "custom: hi", _} =
               Executor.dispatch(@ctx, %AgentDef{executor: "jido_direct"}, nil)
    end

    test "stream_dispatch publishes the whole result of one without stream_execute/5" do
      test = self()

      assert {:ok, "custom: hi", _} =
               Executor.stream_dispatch(
                 @ctx,
                 %AgentDef{executor: "custom"},
                 nil,
                 &send(test, {:chunk, &1})
               )

      assert_received {:chunk, "custom: hi"}
      refute_received {:chunk, _}
    end
  end

  describe "custom tools from config" do
    setup do
      put_env(:tools, %{"my_tool" => CustomTool, "search_web" => CustomTool})
    end

    test "are resolved, also in place of a built-in, and unknown names are dropped" do
      assert Registry.resolve(["my_tool", "search_web", "read_url", "nope"]) ==
               [CustomTool, CustomTool, AaaspEx.Tools.Actions.ReadUrl]

      assert [%ReqLLM.Tool{name: "my_tool"}] = Registry.resolve_as_tools(["my_tool"])
      assert "my_tool" in Registry.all_names()
      refute "my_tool" in Registry.builtin_names()
    end
  end

  defp text(content) when is_binary(content), do: content
  defp text(parts), do: Enum.map_join(parts, "", & &1["text"])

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

  # Gives one answer per connection, and sends the test what was asked.
  defp serve(answers) do
    test = self()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)

    start_supervised!(
      {Task,
       fn ->
         for answer <- answers do
           {:ok, socket} = :gen_tcp.accept(listener)
           send(test, {:asked, socket |> read("") |> Jason.decode!()})

           :ok =
             :gen_tcp.send(
               socket,
               "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close\r\ncontent-length: #{byte_size(answer)}\r\n\r\n#{answer}"
             )

           :gen_tcp.close(socket)
         end
       end}
    )

    put_env(:anthropic, [base_url: "http://127.0.0.1:#{port}"], :req_llm)
  end

  defp read(socket, request) do
    with [head, body] <- String.split(request, "\r\n\r\n", parts: 2),
         [_, length] <- Regex.run(~r/content-length: (\d+)/i, head),
         true <- byte_size(body) == String.to_integer(length) do
      body
    else
      _ ->
        {:ok, more} = :gen_tcp.recv(socket, 0, 5_000)
        read(socket, request <> more)
    end
  end

  defp put_env(key, value, app \\ :aaasp_ex) do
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
