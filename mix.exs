defmodule Whittle.MixProject do
  use Mix.Project

  def project do
    [
      app: :whittle,
      # CI sets it for each release from main; built here, it is 0.1.0.
      version: System.get_env("WHITTLE_BUILD_VERSION", "0.1.0"),
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: [
        {:bandit, "~> 1.5"},
        {:req, "~> 0.7"},
        {:exqlite, "~> 0.44"},
        {:breeze, "~> 0.6"},
        {:mdex, "~> 0.16.1"},
        {:mdex_native, "~> 0.5"}
      ],
      releases: [whittle: [include_executables_for: [:unix]]],
      # The models the tests use, a copy of some of whittle-models, have .exs labs that aren't tests.
      test_ignore_filters: [&String.starts_with?(&1, "test/fixtures/")]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
