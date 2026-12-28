defmodule AaaspEx.Tools.Actions.HttpRequest do
  @moduledoc """
  Jido.Action — make an HTTP GET or POST request to an external API.

  Sends the request with `AaaspEx.Http`, which says how to configure it.
  """

  use Jido.Action,
    name: "http_request",
    description: "Make an HTTP GET or POST request to an external API",
    schema: [
      url: [type: :string, required: true, doc: "The URL to request"],
      method: [type: :string, required: false, doc: "HTTP method: GET or POST (default GET)"],
      body: [type: {:map, :any, :any}, required: false, doc: "JSON body for POST requests"],
      headers: [type: {:map, :any, :any}, required: false, doc: "Additional request headers"]
    ]

  require Logger

  @timeout_ms 30_000

  @impl true
  def run(%{url: url} = params, _context) do
    method = params |> Map.get(:method, "GET") |> String.upcase() |> parse_method()
    body = Map.get(params, :body)
    headers = build_headers(Map.get(params, :headers, %{}), body)
    encoded = if body, do: Jason.encode!(body), else: nil

    Logger.info("[AaaspEx.HttpRequest] #{method} #{AaaspEx.Http.loggable_url(url)}")

    case AaaspEx.Http.request(Finch.build(method, url, headers, encoded),
           receive_timeout: @timeout_ms
         ) do
      {:ok, %Finch.Response{status: status, body: resp_body}} when status in 200..299 ->
        parsed =
          case Jason.decode(resp_body) do
            {:ok, json} -> json
            _ -> resp_body
          end

        {:ok, %{status: status, body: parsed}}

      {:ok, %Finch.Response{status: status, body: resp_body}} ->
        {:error, "HTTP #{status}: #{String.slice(resp_body, 0, 500)}"}

      {:error, reason} ->
        {:error, "Request failed: #{inspect(reason)}"}
    end
  end

  @doc "Returns a ReqLLM.Tool with a live callback for use in ReAct loops."
  def to_tool(tool_context) do
    ReqLLM.Tool.new!(
      name: "http_request",
      description: "Make an HTTP GET or POST request to an external API",
      parameter_schema: %{
        "type" => "object",
        "properties" => %{
          "url" => %{"type" => "string", "description" => "The URL to request"},
          "method" => %{
            "type" => "string",
            "description" => "HTTP method: GET or POST (default GET)"
          },
          "body" => %{"type" => "object", "description" => "JSON body for POST requests"},
          "headers" => %{
            "type" => "object",
            "description" => "Additional request headers as key-value pairs"
          }
        },
        "required" => ["url"]
      },
      callback: AaaspEx.Tools.Callback.for_action(__MODULE__, tool_context)
    )
  end

  defp parse_method("POST"), do: :post
  defp parse_method(_), do: :get

  defp build_headers(extra, body) do
    base = [{"user-agent", "AaaspEx/1.0"}]
    ct = if body, do: [{"content-type", "application/json"}], else: []
    extra = Enum.map(extra, fn {k, v} -> {to_string(k), to_string(v)} end)
    base ++ ct ++ extra
  end
end
