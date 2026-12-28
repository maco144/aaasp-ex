defmodule AaaspEx.Tools.Callback do
  @moduledoc """
  What a `ReqLLM.Tool` calls when the model uses a tool.

  In ReqLLM an exit, a throw or an error that JSON cannot hold ends the whole run. So
  whatever goes wrong comes back as a string that the model can read and act on.
  """

  @type result :: {:ok, String.t()} | {:error, String.t()}

  @doc """
  The callback that runs a `Jido.Action`. The model writes the arguments, and ReqLLM
  does not check them against a JSON Schema, so they are checked against the action's own.
  """
  @spec for_action(module(), map()) :: (map() -> result())
  def for_action(action, context) do
    fn arguments ->
      safely(fn ->
        with {:ok, params} <- arguments |> known(action.schema()) |> action.validate_params(),
             {:ok, result} <- action.run(params, context) do
          {:ok, Jason.encode!(result)}
        end
      end)
    end
  end

  @doc "Runs `fun`. Anything but `{:ok, result}` comes back as `{:error, string}`."
  @spec safely((-> term())) :: result()
  def safely(fun) do
    case fun.() do
      {:ok, result} -> {:ok, result}
      {:error, reason} -> {:error, message(reason)}
      other -> {:error, "unexpected result: #{inspect(other)}"}
    end
  rescue
    error -> {:error, message(error)}
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason)}
  end

  # A null counts as left out.
  defp known(arguments, schema) do
    for {key, _} <- schema,
        {:ok, value} when value != nil <- [Map.fetch(arguments, Atom.to_string(key))],
        into: %{},
        do: {key, value}
  end

  # An error can quote a page that is not UTF-8.
  defp message(reason) when is_binary(reason), do: String.replace_invalid(reason)
  defp message(reason) when is_exception(reason), do: reason |> Exception.message() |> message()
  defp message(reason), do: inspect(reason)
end
