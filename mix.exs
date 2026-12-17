defmodule Heliostat.MixProject do
  use Mix.Project

  @source_url "https://github.com/diego-schurch/heliostat"

  # The project's settings, read by every mix task:
  #   project()[:version] #=> "0.1.0"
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
      source_url: @source_url,
      docs: docs()
    ]
  end

  # ExDoc: the README is the front page, and modules are grouped by role
  #   mix docs  # writes doc/index.html
  defp docs do
    [
      main: "readme",
      extras: ["README.md", "CHANGELOG.md"],
      source_url: @source_url,
      groups_for_modules: [
        Server: [Heliostat],
        Handlers: [Heliostat.Handler, Heliostat.Session],
        Transports: [Heliostat.Transport, Heliostat.Transports.UDP, Heliostat.Transports.DTLS]
      ]
    ]
  end

  # What Hex publishes, and where it links to:
  #   package()[:files] #=> ["lib", "mix.exs", "README.md", "CHANGELOG.md", "LICENSE"]
  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  # The OTP applications to start, plus :ssl in tests:
  #   application() #=> [extra_applications: [:logger, :ssl]]  # in MIX_ENV=test
  def application do
    [
      extra_applications: [:logger] ++ test_applications(Mix.env())
    ]
  end

  # The DTLS tests use OTP's :ssl as the client:
  #   test_applications(:test) #=> [:ssl]
  defp test_applications(:test), do: [:ssl]
  defp test_applications(_env), do: []

  # HeDTLS for the DTLS transport (optional), and ExDoc for `mix docs`:
  #   deps() #=> [{:he_dtls, "~> 0.1", optional: true}, {:ex_doc, ...}]
  defp deps do
    [
      # DTLS for Heliostat.Transports.DTLS; optional, so UDP-only users don't
      # pull it in
      {:he_dtls, "~> 0.1", optional: true},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false}
    ]
  end
end
