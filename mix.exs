defmodule AaaspEx.MixProject do
  use Mix.Project

  @version "0.2.4"
  @source_url "https://github.com/maco144/aaasp-ex"

  def project do
    [
      app: :aaasp_ex,
      version: @version,
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "Open-source Elixir agent execution engine powering AAASP.",
      package: package(),
      docs: [
        main: "AaaspEx",
        source_url: @source_url
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:jido, "~> 2.4"},
      {:req_llm, "~> 1.33"},
      {:server_sent_events, "~> 1.1"},
      {:finch, "~> 0.19"},
      {:jason, "~> 1.4"},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["LicenseRef-Rising-Sun-1.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end
end
