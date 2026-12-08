defmodule Heliostat.ServerConfig do
  @type t :: %__MODULE__{
          port: :inet.port_number(),
          handler_module: module(),
          handler_options: term(),
          session_timeout: timeout(),
          registry: atom() | nil,
          transport_module: Heliostat.transport_module(),
          transport_options: Heliostat.transport_options(),
          num_sockets: pos_integer(),
          num_acceptors: pos_integer(),
          recv_timeout: pos_integer(),
          handshake_timeout: timeout(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        }

  @enforce_keys [:handler_module]

  defstruct port: 4000,
            handler_module: nil,
            handler_options: [],
            session_timeout: 60_000,
            # Set by Heliostat.Server when it starts; not a user option
            registry: nil,
            transport_module: Heliostat.Transports.UDP,
            transport_options: [],
            num_sockets: nil,
            num_acceptors: 10,
            recv_timeout: 1_000,
            handshake_timeout: 15_000,
            genserver_options: [],
            supervisor_options: []

  @spec new(Heliostat.options()) :: t()
  def new(opts) do
    # One socket per scheduler by default; read at runtime, not at compile time
    opts = Keyword.put_new_lazy(opts, :num_sockets, &System.schedulers_online/0)

    struct!(__MODULE__, opts)
  end

  @doc """
  Returns how many sockets to open for the given config. Only one socket can be
  bound to a Unix socket path, and only one DTLS listen socket to a port.
  """
  @spec num_sockets(t()) :: pos_integer()
  def num_sockets(%__MODULE__{} = config) do
    if Heliostat.Transport.unix_path(config.transport_options) ||
         config.transport_module.connection_oriented?() do
      1
    else
      config.num_sockets
    end
  end

  @doc """
  Returns how many receivers to start. Datagram transports need exactly one per
  socket, since a socket allows only one `recv` at a time. Connection transports
  share their listen socket between `num_acceptors` receivers.
  """
  @spec num_receivers(t()) :: pos_integer()
  def num_receivers(%__MODULE__{} = config) do
    if config.transport_module.connection_oriented?() do
      config.num_acceptors
    else
      num_sockets(config)
    end
  end
end
