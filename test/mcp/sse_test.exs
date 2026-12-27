defmodule AaaspEx.Mcp.Transport.SseTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AaaspEx.Mcp.Transport.Sse

  defmodule Client do
    @behaviour AaaspEx.Http

    @impl true
    def request(_request, _opts) do
      body = ~s(event: message\ndata: {"id":1}\n\n: ping\n\ndata: {"id":2,\ndata: "ok":true}\n\n)

      {:ok,
       %Finch.Response{status: 200, headers: [{"content-type", "text/event-stream"}], body: body}}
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

  defmodule Crash do
    @behaviour AaaspEx.Http

    @impl true
    def request(_request, _opts), do: raise("boom")
  end

  test "a crash report leaves out header values and the URL's query string" do
    Application.put_env(:aaasp_ex, :http_client, Crash)
    on_exit(fn -> Application.delete_env(:aaasp_ex, :http_client) end)

    log =
      capture_log(fn ->
        {:ok, transport} =
          GenServer.start(Sse,
            url: "http://tools.test/path-secret?key=url-secret",
            owner: self(),
            headers: [{"authorization", "Bearer header-secret"}]
          )

        ref = Process.monitor(transport)
        catch_exit(Sse.send_message(transport, %{"id" => 1}))
        assert_receive {:DOWN, ^ref, :process, _, _}
        # The crash report is logged by the dying process; let the logger catch up.
        Logger.flush()
      end)

    assert log =~ "boom"
    assert log =~ "authorization"
    refute log =~ "header-secret"
    refute log =~ "path-secret"
    refute log =~ "url-secret"
  end

  defmodule ErrorPage do
    @behaviour AaaspEx.Http

    @impl true
    def request(_request, _opts) do
      {:ok, %Finch.Response{status: 401, headers: [], body: "denied for page-secret"}}
    end
  end

  test "an HTTP error is returned and logged by its status only" do
    Application.put_env(:aaasp_ex, :http_client, ErrorPage)
    on_exit(fn -> Application.delete_env(:aaasp_ex, :http_client) end)

    transport = start_supervised!({Sse, url: "http://tools.test/", owner: self()})

    log =
      capture_log(fn ->
        assert {:error, {:http_error, 401}} = Sse.send_message(transport, %{"id" => 1})
      end)

    assert log =~ "HTTP 401"
    refute log =~ "page-secret"
  end
end
