defmodule AaaspEx.Mcp.Transport.SseTest do
  use ExUnit.Case, async: false

  alias AaaspEx.Mcp.Transport.Sse

  defmodule Client do
    @behaviour AaaspEx.Http

    @impl true
    def request(_request, _opts) do
      body = ~s(event: message\ndata: {"id":1}\n\n: ping\n\ndata: {"id":2,\ndata: "ok":true}\n\n)
      {:ok, %Finch.Response{status: 200, headers: [{"content-type", "text/event-stream"}], body: body}}
    end
  end

  test "an answer sent as server-sent events reaches the owner" do
    Application.put_env(:aaasp_ex, :http_client, Client)
    on_exit(fn -> Application.delete_env(:aaasp_ex, :http_client) end)

    transport = start_supervised!({Sse, url: "http://tools.test/", owner: self()})

    assert :ok = Sse.send_message(transport, %{"id" => 1})
    assert_receive {:mcp_message, %{"id" => 1}}
    assert_receive {:mcp_message, %{"id" => 2, "ok" => true}}
  end
end
