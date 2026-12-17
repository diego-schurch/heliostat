defmodule Heliostat.Transport do
  @moduledoc """
  The behaviour a transport implements, plus helpers shared by transports.

  Heliostat ships `Heliostat.Transports.UDP`, and `Heliostat.Transports.DTLS`
  when the optional `he_dtls` dependency is present.
  Every transport works the same way: the server's sockets receive every
  client's packets, receivers ask `c:route/3` which session each packet
  belongs to, and the session handles it.

  ## Session protocols

  A transport that runs a protocol inside each session, such as DTLS, also
  implements the optional session callbacks (`c:session_init/2` and the
  others). Packets then pass through them before the handler sees them:
  `c:session_recv/2` answers handshakes, decrypts data and asks for timers,
  and `c:session_send/2` encrypts what the handler sends. The handler's
  `c:Heliostat.Handler.handle_session/2` runs once the protocol reports
  `:established`. A transport without them, such as UDP, hands packets to the
  handler as they arrive.
  """

  @typedoc "A UDP or Unix datagram socket."
  @type socket() :: :inet.socket()

  @typedoc "Options for `c:open_socket/2`, and for `c:init/1` when it is implemented."
  @type socket_options() :: [:inet.inet_backend() | :gen_udp.open_option() | {atom(), term()}]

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

  @typedoc "What `c:init/1` returns for the whole server, passed to `c:route/3` and `c:session_init/2`."
  @type transport_state() :: term()

  @typedoc "A key naming a session, unique within one server."
  @type session_key() :: term()

  @typedoc """
  Returned by `c:route/3`:

  * `{:session, key}` - deliver to the session with this key, starting one if
    there is none
  * `{:existing, key}` - deliver to the session with this key; drop the packet
    if there is none
  * `{:reply, data}` - send `data` back to the sender, without a session
  * `:drop` - ignore the packet
  """
  @type route() ::
          {:session, session_key()} | {:existing, session_key()} | {:reply, iodata()} | :drop

  @typedoc "One session's protocol state, from `c:session_init/2`. Any term but `nil`."
  @type protocol() :: term()

  @typedoc """
  What a session protocol asks the session to do, in order:

  * `{:send, datagram}` - send a datagram to the client
  * `{:data, binary}` - application data for `c:Heliostat.Handler.handle_packet/3`
  * `:established` - the handshake is done; the handler's
    `c:Heliostat.Handler.handle_session/2` runs
  * `{:timer, ms}` - call `c:session_timer/1` after `ms`, replacing any
    earlier timer; `{:timer, :cancel}` cancels it
  * `{:closed, reason}` - the session ends, after any datagrams before it
    are sent. `:peer_closed` (the client closed it) and `:local_closed` (the
    protocol closed it) reach `c:Heliostat.Handler.handle_close/2`;
    `{:error, reason}` reaches `c:Heliostat.Handler.handle_error/3` as
    `{:handshake, reason}` before `:established` and `{:protocol, reason}`
    after, like an error from `c:session_recv/2`
  """
  @type action() ::
          {:send, iodata()}
          | {:data, binary()}
          | :established
          | {:timer, non_neg_integer() | :cancel}
          | {:closed, :peer_closed | :local_closed | {:error, term()}}

  @typedoc "Returned by `c:session_recv/2` and `c:session_timer/1`."
  @type on_session_event() :: {:ok, [action()], protocol()} | {:error, term()}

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

  @typedoc "A packet with its sender."
  @type on_recv() ::
          {:ok, {address(), :inet.port_number(), binary()}}
          | {:error, :closed | :timeout | :inet.posix()}

  # Sockets

  @doc "Options used unless the user overrides them."
  @callback default_options() :: socket_options()

  @doc "Options always applied, which `c:setopts/2` must not change."
  @callback require_options() :: socket_options()

  @doc "Opens a datagram socket on the port."
  @callback open_socket(:inet.port_number(), socket_options()) :: on_socket_open()

  @doc "Closes the socket."
  @callback close_socket(socket()) :: on_socket_close()

  @doc "Sends a datagram to the given peer."
  @callback send(socket(), socket_info(), iodata()) :: on_send()

  @doc "Receives one packet and its sender, waiting up to `timeout` ms."
  @callback recv(socket(), non_neg_integer(), timeout()) :: on_recv()

  @doc "Returns the socket's local address and port."
  @callback sockname(socket()) :: on_sockname()

  @doc "Reads socket options."
  @callback getopts(socket(), socket_get_options()) :: on_getopts()

  @doc "Sets socket options, rejecting changes to required ones."
  @callback setopts(socket(), socket_set_options()) :: on_setopts()

  @doc "Returns the socket's traffic counters."
  @callback getstat(socket()) :: socket_stats()

  @doc "Returns whether the transport is encrypted."
  @callback secure?() :: boolean()

  # Routing

  @doc """
  Prepares what the whole server shares, such as certificates, once at start.
  Its result reaches `c:route/3` and `c:session_init/2`. Optional: without it
  the state is `nil`.
  """
  @callback init(socket_options()) :: {:ok, transport_state()} | {:error, term()}

  @doc """
  Decides which session a packet from `peer` belongs to. Receivers call it for
  every packet, so it must be quick and must not keep state per packet.
  """
  @callback route(data :: binary(), peer :: socket_info(), transport_state()) :: route()

  # Session protocols, optional: implement all of them or none

  @doc "Starts the protocol for a new session with `peer`."
  @callback session_init(peer :: socket_info(), transport_state()) ::
              {:ok, [action()], protocol()} | {:error, term()}

  @doc "Handles a datagram from the client."
  @callback session_recv(data :: binary(), protocol()) :: on_session_event()

  @doc """
  Turns the handler's data into datagrams for the client. The protocol state
  may not change here, since `Heliostat.Session.send/2` has no way to keep a
  new one: keep mutable state in a resource, as native engines do.
  """
  @callback session_send(data :: iodata(), protocol()) :: {:ok, [iodata()]} | {:error, term()}

  @doc "Runs when the timer from a `{:timer, ms}` action fires."
  @callback session_timer(protocol()) :: on_session_event()

  @doc "Returns the datagrams that close the session, such as an alert, and frees it."
  @callback session_close(protocol()) :: [iodata()]

  @optional_callbacks init: 1,
                      session_init: 2,
                      session_recv: 2,
                      session_send: 2,
                      session_timer: 1,
                      session_close: 1

  @doc """
  Returns whether the transport runs a protocol in each session.

      iex> Heliostat.Transport.session_protocol?(Heliostat.Transports.UDP)
      false
  """
  @spec session_protocol?(module()) :: boolean()
  def session_protocol?(transport) do
    Code.ensure_loaded?(transport) and function_exported?(transport, :session_init, 2)
  end

  @doc """
  Runs the transport's `c:init/1`, or returns `{:ok, nil}` when it has none.

      iex> Heliostat.Transport.init_state(Heliostat.Transports.UDP, [])
      {:ok, nil}
  """
  @spec init_state(module(), socket_options()) :: {:ok, transport_state()} | {:error, term()}
  def init_state(transport, options) do
    if Code.ensure_loaded?(transport) and function_exported?(transport, :init, 1) do
      transport.init(options)
    else
      {:ok, nil}
    end
  end

  @doc """
  Builds the option list for `c:open_socket/2`: `:inet_backend` first, then the
  transport's defaults, the user's options and the required options. Later
  options win.

      iex> Heliostat.Transport.resolve_options(Heliostat.Transports.UDP, mode: :list)
      [reuseport: true, reuseport_lb: true, buffer: 65536, active: false, mode: :list, mode: :binary]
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

  @doc """
  Removes a Unix socket file. Other files at the path are left alone.

  ```elixir
  :ok = Heliostat.Transport.remove_socket_file("/tmp/app.sock")
  ```
  """
  @spec remove_socket_file(Path.t() | nil) :: :ok
  def remove_socket_file(nil), do: :ok

  def remove_socket_file(path) do
    # Best effort: a file that can't be removed is left as it is
    _ =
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

  # Unix sockets are addressed by path, so port sharing doesn't apply to them:
  #   IP   -> [reuseport: true, reuseport_lb: true, buffer: 65536, active: false]
  #   Unix -> [buffer: 65536, active: false]
  defp default_options(transport, user_options) do
    if unix_path(user_options) do
      Keyword.drop(transport.default_options(), [:reuseport, :reuseport_lb])
    else
      transport.default_options()
    end
  end

  # Whether one option changes a required one. With required [mode: :binary]:
  #   {:mode, :list} or :list -> true
  #   {:active, 10}           -> false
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
