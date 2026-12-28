defmodule AaaspEx.Http do
  @default_max_body_bytes 4_000_000

  @moduledoc """
  The one way out for requests to a URL that an agent or its owner chose: `read_url`, `http_request` and remote MCP
  servers.

  By default a request goes to `Finch.request/3` on the configured pool, which connects to any address, also a private
  one. To check addresses or limit answers, send every request through a module of your own:

      config :aaasp_ex, :http_client, MyApp.Outbound

  It implements this behaviour. `:finch_pool` is then not used here. Redirects are never followed.

  An answer whose body is longer than `:max_body_bytes` (default #{@default_max_body_bytes} bytes) is refused with
  `AaaspEx.Http.BodyTooLargeError`:

      config :aaasp_ex, :max_body_bytes, 1_000_000

  The default client stops reading at the limit. A client of your own gets its answer checked afterwards; to stop
  reading at the limit as well, send with `finch_request/3`.
  """

  defmodule BodyTooLargeError do
    @moduledoc "The body of the answer is longer than `:max_body_bytes`."
    defexception [:limit]

    @impl true
    def message(%{limit: limit}), do: "response body is larger than #{limit} bytes"
  end

  @doc "Sends the request. `opts` are options of `Finch.request/3`."
  @callback request(Finch.Request.t(), opts :: keyword()) ::
              {:ok, Finch.Response.t()} | {:error, Exception.t()}

  @spec request(Finch.Request.t(), keyword()) ::
          {:ok, Finch.Response.t()} | {:error, Exception.t()}
  def request(request, opts) do
    case Application.get_env(:aaasp_ex, :http_client) do
      nil ->
        finch_request(request, Application.get_env(:aaasp_ex, :finch_pool, AaaspEx.Finch), opts)

      client ->
        request |> client.request(opts) |> check_size(max_body_bytes())
    end
  end

  @doc """
  Like `Finch.request/3`, but stops reading and returns `{:error, %BodyTooLargeError{}}` once the body is longer than
  `:max_body_bytes`.
  """
  @spec finch_request(Finch.Request.t(), Finch.name(), keyword()) ::
          {:ok, Finch.Response.t()} | {:error, Exception.t()}
  def finch_request(request, pool, opts) do
    limit = max_body_bytes()
    empty = {%Finch.Response{body: [], headers: [], trailers: []}, 0}

    # The accumulator is {response, bytes of body read}.
    fun = fn
      {:status, status}, {response, size} ->
        {:cont, {%{response | status: status}, size}}

      {:headers, headers}, {response, size} ->
        {:cont, {%{response | headers: response.headers ++ headers}, size}}

      {:trailers, trailers}, {response, size} ->
        {:cont, {%{response | trailers: response.trailers ++ trailers}, size}}

      {:data, data}, {_response, size} when size + byte_size(data) > limit ->
        {:halt, :too_large}

      {:data, data}, {response, size} ->
        {:cont, {%{response | body: [response.body | data]}, size + byte_size(data)}}
    end

    case Finch.stream_while(request, pool, empty, fun, opts) do
      {:ok, :too_large} -> {:error, %BodyTooLargeError{limit: limit}}
      {:ok, {response, _size}} -> {:ok, %{response | body: IO.iodata_to_binary(response.body)}}
      {:error, error, _acc} -> {:error, error}
    end
  end

  defp check_size({:ok, %Finch.Response{body: body}}, limit) when byte_size(body) > limit,
    do: {:error, %BodyTooLargeError{limit: limit}}

  defp check_size(result, _limit), do: result

  # Any other value would compare as larger than every size and so turn the cap off.
  defp max_body_bytes do
    case Application.get_env(:aaasp_ex, :max_body_bytes, @default_max_body_bytes) do
      limit when is_integer(limit) and limit > 0 ->
        limit

      other ->
        raise ArgumentError, ":max_body_bytes must be a positive integer, got: #{inspect(other)}"
    end
  end

  @doc """
  The URL as it may appear in logs: scheme, host and port only. The path, query string, fragment and user info are
  left out, as they can carry keys.
  """
  @spec loggable_url(String.t()) :: String.t()
  def loggable_url(url) when is_binary(url) do
    # A fresh struct: one from URI.parse/1 keeps user info in :authority, which URI.to_string/1 uses when there is no host.
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    URI.to_string(%URI{scheme: scheme, host: host, port: port})
  end
end
