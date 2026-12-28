defmodule AaaspEx.Tools.ActionsTest do
  use ExUnit.Case, async: false

  alias AaaspEx.Tools.Registry

  defmodule Client do
    @behaviour AaaspEx.Http

    # Quotes the request, so the test sees what the tool sent.
    @impl true
    def request(%{path: "/latin-1"}, _opts),
      do: {:ok, %Finch.Response{status: 404, body: <<"caf", 0xE9>>}}

    def request(request, _opts) do
      sent = %{
        method: request.method,
        host: request.host,
        body: request.body && Jason.decode!(request.body)
      }

      {:ok, %Finch.Response{status: 200, body: Jason.encode!(sent)}}
    end
  end

  defmodule Search do
    def search(query), do: {:ok, [%{title: "About " <> query}]}
  end

  defmodule BrokenSearch do
    def search("throw"), do: throw(:broken)
    def search("exit"), do: exit(:broken)
    def search("other"), do: :broken
  end

  setup do
    previous = Application.fetch_env(:aaasp_ex, :http_client)
    Application.put_env(:aaasp_ex, :http_client, Client)

    on_exit(fn ->
      case previous do
        {:ok, previous} -> Application.put_env(:aaasp_ex, :http_client, previous)
        :error -> Application.delete_env(:aaasp_ex, :http_client)
      end
    end)
  end

  test "every built-in tool is built with a name and a schema the model can read" do
    for name <- Registry.builtin_names() do
      assert [%ReqLLM.Tool{name: ^name} = tool] = Registry.resolve_as_tools([name])

      assert %{
               "name" => ^name,
               "input_schema" => %{"properties" => properties, "required" => [required]}
             } =
               tool |> ReqLLM.Tool.to_schema(:anthropic) |> Jason.encode!() |> Jason.decode!()

      assert is_map_key(properties, required)
    end
  end

  test "search_web is called" do
    assert call("search_web", %{"query" => "elixir"}, %{search_provider: Search}) == [
             %{"title" => "About elixir"}
           ]

    assert %{"results" => []} = call("search_web", %{"query" => "elixir"})
  end

  test "read_url is called" do
    assert %{"content" => content} = call("read_url", %{"url" => "https://example.com/"})
    assert content =~ "example.com"

    assert %{"chars" => 5} =
             call("read_url", %{"url" => "https://example.com/", "max_chars" => 5})
  end

  test "http_request is called" do
    assert %{"status" => 200, "body" => %{"method" => "GET", "body" => nil}} =
             call("http_request", %{"url" => "https://example.com/"})

    post = %{
      "url" => "https://example.com/",
      "method" => "POST",
      "body" => %{"a" => 1},
      "headers" => %{"x-a" => "b"}
    }

    assert %{"body" => %{"method" => "POST", "body" => %{"a" => 1}}} = call("http_request", post)
  end

  test "a call that goes wrong comes back to the model as an error, and the run goes on" do
    for {name, arguments} <- [
          {"search_web", %{}},
          {"read_url", %{"url" => nil}},
          {"read_url", %{"url" => "no scheme"}},
          {"http_request", %{"url" => "https://example.com/", "headers" => %{"x-a" => %{}}}},
          {"http_request", %{"url" => "https://example.com/latin-1"}},
          {"search_web", %{"query" => "throw"}},
          {"search_web", %{"query" => "exit"}},
          {"search_web", %{"query" => "other"}}
        ] do
      tools = Registry.resolve_as_tools([name], %{search_provider: BrokenSearch})
      call = ReqLLM.ToolCall.new("call_1", name, Jason.encode!(arguments))

      %{messages: [%{content: [%{text: answer}]}]} =
        ReqLLM.Context.execute_and_append_tools(ReqLLM.Context.new([]), [call], tools)

      assert answer =~ "error"
    end
  end

  defp call(name, arguments, context \\ %{}) do
    [tool] = Registry.resolve_as_tools([name], context)
    assert {:ok, json} = ReqLLM.Tool.execute(tool, arguments)
    Jason.decode!(json)
  end
end
