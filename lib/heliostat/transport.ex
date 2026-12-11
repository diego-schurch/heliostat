defmodule Heliostat.Transport do
  @moduledoc """
  The behaviour a transport implements, plus helpers shared by transports.

  Heliostat ships `Heliostat.Transports.UDP` and `Heliostat.Transports.DTLS`.
  Callbacks that only apply to one mode pass the socket through, return an
  error or drop the packet in the others.

  ## Modes

  `c:mode/0` says how clients reach their sessions:

  * `:datagram` - one socket receives every client's packets, and receivers
    send each packet to the session `c:route/2` names (UDP)
  * `:connection` - `c:accept/1` gives each client its own socket, which its
    session owns (DTLS)
  * `:multiplexed` - like `:datagram` at the socket, but each session runs a
    connection protocol over its packets, as QUIC does. Sessions share the
    server's socket
  """

  @typedoc "A UDP, Unix or DTLS socket."
  @type socket() :: :inet.socket() | :ssl.sslsocket()

  @typedoc "Options for `c:open_socket/2`."
  @type socket_options() ::
          [:inet.inet_backend() | :gen_udp.open_option()] | [:ssl.tls_server_option()]

  @typedoc "An IP address, or `{:local, path}` for Unix sockets."
  @type address() :: :inet.ip_address() | :inet.local_address()

  @typedoc "An address and port. Unix sockets use port `0`."
  @type socket_info() :: {address(), :inet.port_number()}

  @typedoc "Traffic counters, as returned by `c:getstat/1`."
  @type socket_stats() :: {:ok, [{:inet.stat_option(), integer()}]} | {:error, :inet.posix()}

  @typedoc "Option names for `c:getopts/2`."
  @type socket_get_options() :: [:inet.socket_getopt()]

  @typedoc "Options for `c:setopts/2`."
  @type socket_set_options() :: [:inet.socket_setopt()]

  @typedoc "Which direction `c:shutdown/2` closes."
  @type shutdown_how() :: :read | :write | :read_write

  @typedoc "How clients reach their sessions, described in the module docs."
  @type mode() :: :datagram | :connection | :multiplexed

  @typedoc "A key naming a session, unique within one server."
  @type session_key() :: term()

  @typedoc """
  Returned by `c:route/2`:

  * `{:session, key}` - deliver to the session with this key, starting one if
    there is none
  * `{:existing, key}` - deliver to the session with this key; drop the packet
    if there is none
  * `{:reply, data}` - send `data` back to the sender, without a session
  * `:drop` - ignore the packet
  """
  @type route() ::
          {:session, session_key()} | {:existing, session_key()} | {:reply, iodata()} | :drop

  @typedoc "Returned by `c:open_socket/2`."
  @type on_socket_open() :: {:ok, socket()} | {:error, term()}

  @typedoc "Returned by `c:close_socket/1`."
  @type on_socket_close() :: :ok | {:error, any()}

  @typedoc "Returned by `c:sockname/1`."
  @type on_sockname() :: {:ok, socket_info()} | {:error, :inet.posix()}

  @typedoc "Returned by `c:getopts/2`."
  @type on_getopts() :: {:ok, [:inet.socket_optval()]} | {:error, :inet.posix()}

  @typedoc "Returned by `c:setopts/2`."
  @type on_setopts() :: :ok | {:error, :inet.posix()}

  @typedoc "Returned by `c:send/3`."
  @type on_send() :: :ok | {:error, term()}

  @typedoc "UDP returns the sender with the data; a DTLS socket has one client."
  @type on_recv() ::
          {:ok, {address(), :inet.port_number(), binary()}}
          | {:ok, binary()}
          | {:error, :closed | :timeout | :inet.posix()}

  @typedoc "Returned by `c:accept/1`."
  @type on_accept() :: {:ok, socket()} | {:error, :closed | :timeout | :ssl.error_alert()}

  @typedoc "Returned by `c:handshake/1`."
  @type on_handshake() :: {:ok, socket()} | {:error, :closed | :timeout | :ssl.error_alert()}

  @typedoc "Returned by `c:controlling_process/2`."
  @type on_controlling_process() ::
          :ok | {:error, :closed | :not_owner | :badarg | :inet.posix()}

  @typedoc "Returned by `c:shutdown/2`."
  @type on_shutdown() :: :ok | {:error, :inet.posix()}

  @typedoc "Returned by `c:peername/1`."
  @type on_peername() :: {:ok, socket_info()} | {:error, :inet.posix()}

  @typedoc "Returned by `c:peercert/1`."
  @type on_peercert() :: {:ok, :public_key.der_encoded()} | {:error, reason :: any()}

  @typedoc "Returned by `c:connection_information/1`."
  @type on_connection_information() ::
          {:ok, :ssl.connection_info()} | {:error, reason :: any()}

  @doc "Options used unless the user overrides them."
  @callback default_options() :: socket_options()

  @doc "Options always applied, which `c:setopts/2` must not change."
  @callback require_options() :: socket_options()

  @doc "Opens a socket on the port: a datagram socket, or a DTLS listen socket."
  @callback open_socket(:inet.port_number(), socket_options()) :: on_socket_open()

  @doc "Closes the socket."
  @callback close_socket(socket()) :: on_socket_close()

  @doc "Sends data to the given peer. DTLS ignores the peer."
  @callback send(socket(), socket_info(), iodata()) :: on_send()

  @doc "Receives one packet, waiting up to `timeout` ms."
  @callback recv(socket(), non_neg_integer(), timeout()) :: on_recv()

  @doc "Returns the socket's local address and port."
  @callback sockname(socket()) :: on_sockname()

  @doc "Reads socket options."
  @callback getopts(socket(), socket_get_options()) :: on_getopts()

  @doc "Sets socket options, rejecting changes to required ones."
  @callback setopts(socket(), socket_set_options()) :: on_setopts()

  @doc "Returns the socket's traffic counters."
  @callback getstat(socket()) :: socket_stats()

  @doc "Makes `pid` the socket's owner."
  @callback controlling_process(socket(), pid()) :: on_controlling_process()

  @doc "Returns whether the transport is encrypted."
  @callback secure?() :: boolean()

  @doc "Returns how clients reach their sessions. See the module docs."
  @callback mode() :: mode()

  @doc """
  Decides which session a packet from `peer` belongs to. Receivers call it for
  every packet in the `:datagram` and `:multiplexed` modes; `:connection` transports
  route by socket and are never asked.
  """
  @callback route(data :: binary(), peer :: socket_info()) :: route()

  @doc "Waits for a new client on a listen socket."
  @callback accept(socket()) :: on_accept()

  @doc "Completes the handshake on a new client's socket."
  @callback handshake(socket()) :: on_handshake()

  @doc "Like `c:handshake/1`, waiting up to `timeout` ms."
  @callback handshake(socket(), timeout()) :: on_handshake()

  @doc "Closes one direction of the connection."
  @callback shutdown(socket(), shutdown_how()) :: on_shutdown()

  @doc "Returns the connected client's address and port."
  @callback peername(socket()) :: on_peername()

  @doc "Returns the client's certificate."
  @callback peercert(socket()) :: on_peercert()

  @doc "Returns details of the secure connection."
  @callback connection_information(socket()) :: on_connection_information()

  @doc """
  Builds the option list for `c:open_socket/2`: `:inet_backend` first, then the
  transport's defaults, the user's options and the required options. Later
  options win.

      iex> Heliostat.Transport.resolve_options(Heliostat.Transports.DTLS, mode: :list)
      [active: false, mode: :list, protocol: :dtls, mode: :binary]
  """
  @spec resolve_options(module(), socket_options()) :: socket_options()
  def resolve_options(transport, user_options) do
    # :inet_backend must be the first option
    {backend, user_options} = Enum.split_with(user_options, &match?({:inet_backend, _}, &1))

    backend ++
      default_options(transport, user_options) ++ user_options ++ transport.require_options()
  end

  @doc """
  Returns the Unix socket path in the options, or `nil` for IP sockets.

      iex> Heliostat.Transport.unix_path(ifaddr: {:local, "/tmp/a.sock"})
      "/tmp/a.sock"

      iex> Heliostat.Transport.unix_path(recbuf: 65_536)
      nil
  """
  @spec unix_path(socket_options()) :: Path.t() | nil
  def unix_path(options) do
    Enum.find_value(options, fn
      {key, {:local, path}} when key in [:ifaddr, :ip] -> path
      _ -> nil
    end)
  end

  @doc "Removes a Unix socket file. Other files at the path are left alone."
  @spec remove_socket_file(Path.t() | nil) :: :ok
  def remove_socket_file(nil), do: :ok

  def remove_socket_file(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :other}} -> File.rm(path)
      _ -> :ok
    end

    :ok
  end

  @doc """
  Returns whether the options would change a required option.

      iex> Heliostat.Transport.overrides_required?([mode: :list], mode: :binary)
      true

      iex> Heliostat.Transport.overrides_required?([active: 10], mode: :binary)
      false
  """
  @spec overrides_required?(socket_set_options(), socket_options()) :: boolean()
  def overrides_required?(options, required) do
    Enum.any?(options, &overrides?(&1, required))
  end

  # Unix sockets are addressed by path, so port sharing doesn't apply to them
  defp default_options(transport, user_options) do
    if unix_path(user_options) do
      Keyword.drop(transport.default_options(), [:reuseport, :reuseport_lb])
    else
      transport.default_options()
    end
  end

  # `:list` and `:binary` are bare atoms for the `mode` option
  defp overrides?(:list, required), do: overrides?({:mode, :list}, required)
  defp overrides?(:binary, required), do: overrides?({:mode, :binary}, required)

  defp overrides?({key, value}, required) do
    case Keyword.fetch(required, key) do
      {:ok, required_value} -> value != required_value
      :error -> false
    end
  end

  defp overrides?(_option, _required), do: false
end
