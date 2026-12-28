defmodule AaaspEx.Tools.Actions.ReadUrl do
  @moduledoc """
  Jido.Action — fetch and return the text content of a URL.

  Sends the request with `AaaspEx.Http`, which says how to configure it.
  """

  use Jido.Action,
    name: "read_url",
    description: "Fetch the text content of a web page or URL",
    schema: [
      url: [type: :string, required: true, doc: "The URL to fetch"],
      max_chars: [
        type: :integer,
        required: false,
        doc: "Maximum characters to return (default 4000)"
      ]
    ]

  require Logger

  @default_max_chars 4_000
  @request_timeout_ms 15_000

  @impl true
  def run(%{url: url} = params, _context) do
    max_chars = Map.get(params, :max_chars, @default_max_chars)
    Logger.info("[AaaspEx.ReadUrl] fetching #{AaaspEx.Http.loggable_url(url)}")

    headers = [
      {"user-agent", "Mozilla/5.0 (compatible; AaaspEx/1.0)"},
      {"accept", "text/html,text/plain,application/json"}
    ]

    request = Finch.build(:get, url, headers)

    case AaaspEx.Http.request(request, receive_timeout: @request_timeout_ms) do
      {:ok, %Finch.Response{status: status, body: body}} when status in 200..299 ->
        text = extract_text(body, max_chars)
        {:ok, %{url: url, content: text, chars: String.length(text)}}

      {:ok, %Finch.Response{status: status}} ->
        {:error, "HTTP #{status} for #{url}"}

      {:error, reason} ->
        {:error, "Request failed: #{inspect(reason)}"}
    end
  end

  @doc "Returns a ReqLLM.Tool with a live callback for use in ReAct loops."
  def to_tool(tool_context) do
    ReqLLM.Tool.new!(
      name: "read_url",
      description: "Fetch the text content of a web page or URL",
      parameter_schema: %{
        "type" => "object",
        "properties" => %{
          "url" => %{"type" => "string", "description" => "The URL to fetch"},
          "max_chars" => %{
            "type" => "integer",
            "description" => "Maximum characters to return (default 4000)"
          }
        },
        "required" => ["url"]
      },
      callback: AaaspEx.Tools.Callback.for_action(__MODULE__, tool_context)
    )
  end

  # A script or style that is never closed runs to the end, as in a browser. Without `\z` every unclosed opening
  # would scan the rest of the body again.
  defp extract_text(body, max_chars) do
    body
    |> String.replace(~r/<script[^>]*>.*?(?:<\/script>|\z)/si, " ")
    |> String.replace(~r/<style[^>]*>.*?(?:<\/style>|\z)/si, " ")
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, max_chars)
  end
end
