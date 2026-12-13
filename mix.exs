defmodule Heliostat.MixProject do
  use Mix.Project

  @source_url "https://github.com/diego-schurch/heliostat"

  def project do
    [
      app: :heliostat,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "A datagram server for Elixir with pluggable transports, inspired by Thousand Island.",
      package: package(),
      source_url: @source_url
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md LICENSE)
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger] ++ test_applications(Mix.env())
    ]
  end

  # The DTLS tests use OTP's :ssl as the client:
  #   test_applications(:test) #=> [:ssl]
  defp test_applications(:test), do: [:ssl]
  defp test_applications(_env), do: []

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # DTLS for Heliostat.Transports.DTLS; optional, so UDP-only users don't
      # pull it in. A path while both are in development
      {:he_dtls, path: "../he_dtls", optional: true}
    ]
  end
end
