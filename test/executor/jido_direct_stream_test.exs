defmodule AaaspEx.Executor.JidoDirectStreamTest do
  # Runs the real ReqLLM client against a local socket that plays Anthropic.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AaaspEx.{AgentDef, RunContext}
  alias AaaspEx.Executor.JidoDirect

  @hello ~s(data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}\n\n)
  @world ~s(data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}\n\n)
  @finish ~s(data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"input_tokens":3,"output_tokens":2}}\n\n) <>
            ~s(data: {"type":"message_stop"}\n\n)

  test "a stream that works returns its text and usage" do
    assert {:ok, "Hello", %{"input_tokens" => 3, "output_tokens" => 2}} =
             stream([ok_headers(), chunk(@hello), chunk(@world), chunk(@finish), "0\r\n\r\n"])

    assert published() == ["Hel", "lo"]
  end

  test "a 401 is an error" do
    body =
      ~s({"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}})

    assert {:error, %{status: 401, reason: "invalid x-api-key"}} = stream([refusal(body)])
    assert published() == []
  end

  test "a 401 without a body is an error" do
    assert {:error, %{status: 401}} = stream([refusal("")])
    assert published() == []
  end

  test "a stream that breaks off is an error, after the tokens that came" do
    assert {:error, %{reason: :closed}} = stream([ok_headers(), chunk(@hello), chunk(@world)])
    assert published() == ["Hel", "lo"]
  end

  test "an error inside a stream is an error" do
    error =
      ~s(data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}\n\n)

    assert {:error, %{reason: "Overloaded"}} =
             stream([ok_headers(), chunk(@hello), chunk(error), "0\r\n\r\n"])
  end

  # The provider says to wait an hour. The run must not.
  @tag timeout: 5_000
  test "a 429 comes back at once, with every executor" do
    refusal = "HTTP/1.1 429 Too Many Requests\r\nretry-after: 3600\r\ncontent-length: 0\r\n\r\n"

    assert {:error, %{status: 429}} = stream([refusal])
    assert {:error, %{status: 429}} = run(JidoDirect, :execute, [refusal], [])

    assert {:error, %{status: 429}, nil} =
             run(AaaspEx.Executor.JidoReAct, :execute, [refusal], [])
  end

  defp stream(parts) do
    test = self()
    run(JidoDirect, :stream_execute, parts, [&send(test, {:token, &1})])
  end

  defp run(executor, function, parts, args) do
    previous = Application.get_env(:req_llm, :anthropic)
    Application.put_env(:req_llm, :anthropic, base_url: "http://127.0.0.1:#{serve(parts)}")

    on_exit(fn ->
      if previous,
        do: Application.put_env(:req_llm, :anthropic, previous),
        else: Application.delete_env(:req_llm, :anthropic)
    end)

    ctx = %RunContext{id: "run-1", prompt: "hi", tenant_id: "t-1"}
    agent_def = %AgentDef{executor: "jido_direct"}

    {result, _log} =
      with_log(fn -> apply(executor, function, [ctx, agent_def, "sk-test" | args]) end)

    result
  end

  # Answers one request with `parts`, then closes the connection.
  defp serve(parts) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)

    start_supervised!(
      {Task,
       fn ->
         {:ok, socket} = :gen_tcp.accept(listener)
         {:ok, _request} = :gen_tcp.recv(socket, 0)
         Enum.each(parts, &(:ok = :gen_tcp.send(socket, &1)))
         :gen_tcp.close(socket)
       end},
      id: port
    )

    port
  end

  defp ok_headers,
    do: "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n"

  defp refusal(body),
    do:
      "HTTP/1.1 401 Unauthorized\r\ncontent-type: application/json\r\ncontent-length: #{byte_size(body)}\r\n\r\n#{body}"

  defp chunk(data), do: "#{Integer.to_string(byte_size(data), 16)}\r\n#{data}\r\n"

  defp published do
    receive do
      {:token, token} -> [token | published()]
    after
      0 -> []
    end
  end
end
