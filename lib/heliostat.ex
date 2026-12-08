defmodule Heliostat do
  @type options :: [
          port: :inet.port_number(),
          handler_module: module(),
          handler_options: term(),
          session_timeout: timeout(),
          transport_module: transport_module(),
          transport_options: transport_options(),
          num_sockets: pos_integer(),
          num_acceptors: pos_integer(),
          recv_timeout: pos_integer(),
          handshake_timeout: timeout(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        ]

  @type transport_module :: Heliostat.Transports.UDP | Heliostat.Transports.DTLS

  @type transport_options() ::
          Heliostat.Transports.UDP.options() | Heliostat.Transports.DTLS.options()

  @spec child_spec(options()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, make_ref()},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor,
      restart: :permanent
    }
  end

  @spec start_link(options()) :: Supervisor.on_start()
  def start_link(opts) do
    opts
    |> Heliostat.ServerConfig.new()
    |> Heliostat.Server.start_link()
  end
end
