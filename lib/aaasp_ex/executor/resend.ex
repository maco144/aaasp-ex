defmodule AaaspEx.Executor.Resend do
  @moduledoc false
  # When a model call that does not stream is sent again. ReqLLM resends a call up
  # to 3 times and reports only the last answer.
  #
  # - An HTTP error comes back at once. ReqLLM would wait as long as the provider's
  #   Retry-After says, even hours.
  # - After a timeout the provider may still be working on the first call, and
  #   charge for it, so that call is not resent. After a closed or refused
  #   connection it still is. This adapter wraps the one Req would use.

  @doc "Options for `ReqLLM.generate_text/3`."
  @spec req_opts() :: keyword()
  def req_opts, do: [retry_statuses: [], req_http_options: [adapter: __MODULE__]]

  @doc false
  @spec run(Req.Request.t()) :: {Req.Request.t(), Req.Response.t() | Exception.t()}
  def run(request) do
    case run_default(Req.new().adapter, request) do
      {request, %Req.TransportError{reason: :timeout} = error} ->
        {Req.Request.merge_options(request, retry: false), error}

      result ->
        result
    end
  end

  defp run_default(adapter, request) when is_function(adapter, 1), do: adapter.(request)
  defp run_default(adapter, request), do: adapter.run(request)
end
