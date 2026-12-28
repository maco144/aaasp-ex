defmodule AaaspEx.Executor.NoResendAfterTimeout do
  @moduledoc false
  # The Req adapter of the model calls that do not stream. ReqLLM resends a call
  # up to 3 times when the connection breaks, and reports only the last answer.
  # After a timeout the provider may still be working on the first call, and charge
  # for it, so that call is not resent. After a closed or refused connection it is.

  @doc "Options for `ReqLLM.generate_text/3` that put this adapter in place."
  @spec req_opts() :: keyword()
  def req_opts, do: [req_http_options: [adapter: __MODULE__]]

  @doc false
  @spec run(Req.Request.t()) :: {Req.Request.t(), Req.Response.t() | Exception.t()}
  def run(request) do
    case Req.Finch.run(request) do
      {request, %Req.TransportError{reason: :timeout} = error} ->
        {Req.Request.merge_options(request, retry: false), error}

      result ->
        result
    end
  end
end
