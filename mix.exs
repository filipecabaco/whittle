defmodule Whittle.MixProject do
  use Mix.Project

  def project do
    [
      app: :whittle,
      # CI sets it for each release from main; built here, it is 0.1.0.
      version: System.get_env("WHITTLE_BUILD_VERSION", "0.1.0"),
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: [{:bandit, "~> 1.5"}, {:req, "~> 0.7"}, {:exqlite, "~> 0.44"}],
      releases: [whittle: [include_executables_for: [:unix]]]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
