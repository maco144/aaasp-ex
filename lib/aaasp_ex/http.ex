defmodule AaaspEx.Http do
  @moduledoc """
  The one way out for requests to a URL that an agent or its owner chose: `read_url`, `http_request` and remote MCP
  servers.

  By default a request goes to `Finch.request/3` on the configured pool, which connects to any address, also a private
  one. To check addresses or limit answers, send every request through a module of your own:

      config :aaasp_ex, :http_client, MyApp.Outbound

  It implements this behaviour. `:finch_pool` is then not used here. Redirects are never followed.
  """

  @doc "Sends the request. `opts` are options of `Finch.request/3`."
  @callback request(Finch.Request.t(), opts :: keyword()) :: {:ok, Finch.Response.t()} | {:error, Exception.t()}

  @spec request(Finch.Request.t(), keyword()) :: {:ok, Finch.Response.t()} | {:error, Exception.t()}
  def request(request, opts) do
    case Application.get_env(:aaasp_ex, :http_client) do
      nil -> Finch.request(request, Application.get_env(:aaasp_ex, :finch_pool, AaaspEx.Finch), opts)
      client -> client.request(request, opts)
    end
  end
end
