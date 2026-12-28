defmodule AaaspEx.Executor.ResendTest do
  # A local socket plays Anthropic: it stays silent, closes the connection, or answers.
  use ExUnit.Case, async: false

  # The stream process of ReqLLM logs the timeout after the run returned.
  @moduletag :capture_log

  import ExUnit.CaptureLog

  alias AaaspEx.{AgentDef, RunContext}
  alias AaaspEx.Executor.{JidoDirect, JidoReAct}

  @answer Jason.encode!(%{
            id: "msg_1",
            type: "message",
            role: "assistant",
            model: "claude-haiku-4-5-20251001",
            content: [%{type: "text", text: "Hello"}],
            stop_reason: "end_turn",
            usage: %{input_tokens: 3, output_tokens: 2}
          })

  setup do
    # The silent socket times out after 200 ms, not after the default 2 minutes.
    put_env(:req_llm, :receive_timeout, 200)
  end

  # The provider may be working on the first call and charge for it.
  test "a call that timed out is not sent again" do
    assert {:error, %{cause: %Req.TransportError{reason: :timeout}}} =
             run(JidoDirect, [:silent, @answer])

    assert asked() == 1

    assert {:error, %{cause: %Req.TransportError{reason: :timeout}}, nil} =
             run(JidoReAct, [:silent, @answer])

    assert asked() == 1
  end

  test "a call whose connection closed is sent again" do
    assert {:ok, "Hello", %{"input_tokens" => 3}} = run(JidoDirect, [:close, @answer])
    assert asked() == 2

    assert {:ok, "Hello", %{"input_tokens" => 3}} = run(JidoReAct, [:close, @answer])
    assert asked() == 2
  end

  test "a stream fails at the first timeout" do
    assert {:error, _reason} =
             run(JidoDirect, :stream_execute, [:silent, @answer], [fn _ -> :ok end])

    assert asked() == 1
  end

  defp run(executor, function \\ :execute, answers, args \\ []) do
    put_env(:req_llm, :anthropic, base_url: "http://127.0.0.1:#{serve(answers)}")
    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}
    agent_def = %AgentDef{executor: "jido_direct"}

    {result, _log} =
      with_log(fn -> apply(executor, function, [ctx, agent_def, "sk-test" | args]) end)

    result
  end

  # Takes one connection per answer and tells the test of each request.
  defp serve(answers) do
    test = self()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)

    start_supervised!(
      {Task,
       fn ->
         for answer <- answers do
           {:ok, socket} = :gen_tcp.accept(listener)
           {:ok, _request} = :gen_tcp.recv(socket, 0)
           send(test, :asked)
           reply(socket, answer)
         end

         Process.sleep(:infinity)
       end},
      id: port
    )

    port
  end

  defp reply(_socket, :silent), do: :ok
  defp reply(socket, :close), do: :gen_tcp.close(socket)

  defp reply(socket, body) do
    :ok =
      :gen_tcp.send(
        socket,
        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\nconnection: close\r\ncontent-length: #{byte_size(body)}\r\n\r\n#{body}"
      )

    :gen_tcp.close(socket)
  end

  # How many requests came in. A resend after a timeout would come at once.
  defp asked(count \\ 0) do
    receive do
      :asked -> asked(count + 1)
    after
      300 -> count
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
