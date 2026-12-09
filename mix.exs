defmodule Heliostat.MixProject do
  use Mix.Project

  def project do
    [
      app: :heliostat,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "A datagram server for Elixir with pluggable transports, inspired by Thousand Island.",
      package: package()
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      # TODO: add the repository URL once it's published, e.g.
      # links: %{"GitHub" => "https://github.com/<user>/heliostat"}
      links: %{},
      files: ~w(lib mix.exs README.md LICENSE)
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :ssl]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # {:dep_from_hexpm, "~> 0.3.0"},
      # {:dep_from_git, git: "https://github.com/elixir-lang/my_dep.git", tag: "0.1.0"}
    ]
  end
end
