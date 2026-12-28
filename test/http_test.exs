defmodule AaaspEx.HttpTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AaaspEx.Mcp.Transport.Sse
  alias AaaspEx.Tools.Actions.{HttpRequest, ReadUrl}

  defmodule Guard do
    @behaviour AaaspEx.Http

    @names %{"public.test" => {93, 184, 216, 34}, "private.test" => {10, 0, 0, 5}}

    # Refuses loopback and 10.0.0.0/8, typed in or behind a name. Plays the public name with the server of the test.
    @impl true
    def request(request, opts) do
      {:ok, ip} =
        with :error <- Map.fetch(@names, request.host),
             do: :inet.parse_address(to_charlist(request.host))

      if ip == {0, 0, 0, 0, 0, 0, 0, 1} or elem(ip, 0) in [10, 127],
        do: {:error, %Mint.TransportError{reason: :address_not_allowed}},
        else: Finch.request(%{request | host: "127.0.0.1"}, AaaspEx.HttpTest.Finch, opts)
    end
  end

  setup do
    start_supervised!({Finch, name: __MODULE__.Finch})
    configure(:finch_pool, __MODULE__.Finch)
  end

  test "without a client of your own, requests go to the Finch pool" do
    port = serve("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}")
    for result <- request_all("http://127.0.0.1:#{port}/"), do: assert(succeeded?(result))
    assert connections() == 3
  end

  describe "with a client of your own" do
    setup do: configure(:http_client, Guard)

    test "a request it allows is answered" do
      port = serve("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}")
      for result <- request_all("http://public.test:#{port}/"), do: assert(succeeded?(result))
      assert connections() == 3
    end

    test "a typed-in private address, or a name that leads to one, is refused without connecting" do
      port = serve("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}")

      for host <- ["127.0.0.1", "10.0.0.5", "[::1]", "private.test"],
          result <- request_all("http://#{host}:#{port}/") do
        assert {:error, reason} = result
        assert inspect(reason) =~ "address_not_allowed"
      end

      assert connections() == 0
    end

    test "a redirect to a private address is not followed" do
      target = serve("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}", :target)

      port =
        serve(
          "HTTP/1.1 302 Found\r\nlocation: http://127.0.0.1:#{target}/\r\ncontent-length: 0\r\n\r\n"
        )

      for result <- request_all("http://public.test:#{port}/") do
        assert {:error, reason} = result
        assert inspect(reason) =~ "302"
      end

      assert connections() == 3
      assert connections(:target) == 0
    end
  end

  describe "an answer longer than :max_body_bytes" do
    setup do: configure(:max_body_bytes, 100)

    test "is refused, and the default client stops reading it" do
      port = serve("HTTP/1.1 200 OK\r\ncontent-length: 101\r\n\r\n" <> String.duplicate("x", 101))
      for result <- request_all("http://127.0.0.1:#{port}/"), do: assert_too_large(result)

      # Sent in chunks with no length given, it is still cut off.
      chunks = String.duplicate("a\r\n" <> String.duplicate("x", 10) <> "\r\n", 50)

      port =
        serve(
          "HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\n\r\n" <> chunks <> "0\r\n\r\n",
          :chunked
        )

      for result <- request_all("http://127.0.0.1:#{port}/"), do: assert_too_large(result)
    end

    test "is refused from a client of your own" do
      configure(:http_client, Guard)
      port = serve("HTTP/1.1 200 OK\r\ncontent-length: 101\r\n\r\n" <> String.duplicate("x", 101))
      for result <- request_all("http://public.test:#{port}/"), do: assert_too_large(result)
    end

    test "needs a limit that is a positive integer" do
      configure(:max_body_bytes, "100")
      request = Finch.build(:get, "http://127.0.0.1:1/")

      assert_raise ArgumentError, ~r/positive integer/, fn ->
        AaaspEx.Http.request(request, [])
      end
    end

    test "of exactly the limit is answered" do
      port =
        serve(
          "HTTP/1.1 200 OK\r\ncontent-length: 100\r\n\r\n" <> String.duplicate(" ", 98) <> "{}"
        )

      for result <- request_all("http://127.0.0.1:#{port}/"), do: assert(succeeded?(result))
    end
  end

  test "read_url drops scripts that are never closed, in linear time" do
    page = "<p>kept</p>" <> String.duplicate("<script>x", 50_000)
    port = serve("HTTP/1.1 200 OK\r\ncontent-length: #{byte_size(page)}\r\n\r\n" <> page)
    task = Task.async(fn -> ReadUrl.run(%{url: "http://127.0.0.1:#{port}/"}, %{}) end)
    assert {:ok, %{content: "kept"}} = Task.await(task, 5_000)
  end

  test "read_url and http_request log the URL's host only" do
    port = serve("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}")
    url = "http://127.0.0.1:#{port}/path-secret?api_key=query-secret#frag"

    log =
      capture_log(fn ->
        assert {:ok, _} = ReadUrl.run(%{url: url}, %{})
        assert {:ok, _} = HttpRequest.run(%{url: url}, %{})
      end)

    assert log =~ "fetching http://127.0.0.1:#{port}\n"
    assert log =~ "get http://127.0.0.1:#{port}\n"
    refute log =~ "path-secret"
    refute log =~ "query-secret"
    refute log =~ "frag"
  end

  test "a URL for logs keeps scheme, host and port only" do
    assert AaaspEx.Http.loggable_url("https://user:pw@api.test:8443/v1/key/x?token=t#f") ==
             "https://api.test:8443"

    assert AaaspEx.Http.loggable_url("https://api.test/") == "https://api.test"
    assert AaaspEx.Http.loggable_url("http://user-secret@/x") == "http:"
  end

  # read_url, http_request and a remote MCP server
  defp request_all(url) do
    {:ok, transport} = Sse.start_link(url: url, owner: self())

    {results, _log} =
      with_log(fn ->
        [
          ReadUrl.run(%{url: url}, %{}),
          HttpRequest.run(%{url: url, method: "POST", body: %{}}, %{}),
          Sse.send_message(transport, %{jsonrpc: "2.0", id: 1, method: "initialize"})
        ]
      end)

    results
  end

  defp assert_too_large(result) do
    assert {:error, reason} = result
    assert inspect(reason) =~ "BodyTooLargeError{limit: 100}"
  end

  defp succeeded?(result), do: result == :ok or match?({:ok, _}, result)

  defp configure(key, value) do
    previous = Application.fetch_env(:aaasp_ex, key)
    Application.put_env(:aaasp_ex, key, value)

    on_exit(fn ->
      case previous do
        {:ok, previous} -> Application.put_env(:aaasp_ex, key, previous)
        :error -> Application.delete_env(:aaasp_ex, key)
      end
    end)
  end

  # Gives every connection the same answer, closes it, and reports it to the test as `name`.
  defp serve(answer, name \\ :server) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    test = self()

    # Without this header the client may use the connection again before it notices that it is closed.
    answer = String.replace(answer, "\r\n\r\n", "\r\nconnection: close\r\n\r\n", global: false)
    start_supervised!({Task, fn -> accept(listener, answer, test, name) end}, id: name)
    port
  end

  defp accept(listener, answer, test, name) do
    with {:ok, socket} <- :gen_tcp.accept(listener) do
      send(test, {:connected, name})
      {:ok, _request} = :gen_tcp.recv(socket, 0)
      :ok = :gen_tcp.send(socket, answer)
      :gen_tcp.close(socket)
      accept(listener, answer, test, name)
    end
  end

  defp connections(name \\ :server, count \\ 0) do
    receive do
      {:connected, ^name} -> connections(name, count + 1)
    after
      0 -> count
    end
  end
end
