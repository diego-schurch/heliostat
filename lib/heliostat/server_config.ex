defmodule Heliostat.ServerConfig do
  @moduledoc false
  # The options of Heliostat.start_link/1, with defaults applied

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
            # Set by Heliostat.Server, not by users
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
    # Read at runtime, not compile time
    opts = Keyword.put_new_lazy(opts, :num_sockets, &System.schedulers_online/0)

    struct!(__MODULE__, opts)
  end

  @doc """
  Sockets to open: one for a Unix path or a `:connection` transport, else
  `num_sockets`.
  """
  @spec num_sockets(t()) :: pos_integer()
  def num_sockets(%__MODULE__{} = config) do
    if Heliostat.Transport.unix_path(config.transport_options) ||
         config.transport_module.mode() == :connection do
      1
    else
      config.num_sockets
    end
  end

  @doc """
  Listener processes to start: `num_acceptors` for a `:connection` transport, else a
  receiver per socket.
  """
  @spec num_listener_processes(t()) :: pos_integer()
  def num_listener_processes(%__MODULE__{} = config) do
    case config.transport_module.mode() do
      :connection -> config.num_acceptors
      mode when mode in [:datagram, :multiplexed] -> num_sockets(config)
    end
  end
end
