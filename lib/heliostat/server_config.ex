defmodule Heliostat.ServerConfig do
  @moduledoc false
  # The options of Heliostat.start_link/1, with defaults applied

  @type t :: %__MODULE__{
          port: :inet.port_number(),
          handler_module: module(),
          handler_options: term(),
          session_timeout: timeout(),
          session_registry: atom() | nil,
          transport_module: Heliostat.transport_module(),
          transport_options: Heliostat.transport_options(),
          transport_state: Heliostat.Transport.transport_state(),
          num_sockets: pos_integer(),
          max_new_sessions_per_ip: pos_integer() | :infinity,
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
            session_registry: nil,
            transport_module: Heliostat.Transports.UDP,
            transport_options: [],
            # Set by new/1 from the transport's init/1, not by users
            transport_state: nil,
            num_sockets: nil,
            max_new_sessions_per_ip: :infinity,
            recv_timeout: 1_000,
            handshake_timeout: 15_000,
            genserver_options: [],
            supervisor_options: []

  # Applies defaults and checks for unknown options:
  #   new(handler_module: Echo)  #=> %ServerConfig{port: 4000, num_sockets: 8, ...}
  #   new(handler_module: Echo, typo: 1) #=> raises KeyError
  @spec new(Heliostat.options()) :: t()
  def new(opts) do
    # Read at runtime, not compile time
    opts = Keyword.put_new_lazy(opts, :num_sockets, &System.schedulers_online/0)

    struct!(__MODULE__, opts)
  end

  # init_transport(config) #=> {:ok, %ServerConfig{transport_state: ...}} | {:error, reason}
  @doc "Runs the transport's `init/1` and keeps its state in the config."
  @spec init_transport(t()) :: {:ok, t()} | {:error, term()}
  def init_transport(%__MODULE__{} = config) do
    # Once per server: a restart reuses it, so a transport's certificates and secrets survive
    case Heliostat.Transport.init_state(config.transport_module, config.transport_options) do
      {:ok, state} -> {:ok, %{config | transport_state: state}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Sockets to open, and receivers to start: one for a Unix path, else `num_sockets`."
  @spec sockets_to_open(t()) :: pos_integer()
  def sockets_to_open(%__MODULE__{} = config) do
    # A Unix socket's path can be bound only once:
    #   transport_options: [ifaddr: {:local, "/tmp/app.sock"}] -> 1
    #   num_sockets: 8                                         -> 8
    if Heliostat.Transport.unix_path(config.transport_options) do
      1
    else
      config.num_sockets
    end
  end
end
