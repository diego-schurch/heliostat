# Only when the optional he_dtls dependency is there
if Code.ensure_loaded?(HeDTLS) do
  defmodule Heliostat.Transports.DTLS do
    @moduledoc """
    An encrypted transport: DTLS 1.2 over the server's UDP sockets, with
    [he_dtls](https://hex.pm/packages/he_dtls) (pure Elixir) in each session.

    Like UDP, every socket on the port receives packets and each client is a
    session keyed by its address, so DTLS scales across `:num_sockets`
    sockets. The handshake runs inside the session;
    `c:Heliostat.Handler.handle_session/2` runs once it completes, and
    handlers see and send plain data.

    `he_dtls` is an optional dependency:

    ```elixir
    {:he_dtls, "~> 0.1"}
    ```

    ```elixir
    Heliostat.start_link(
      handler_module: Echo,
      transport_module: Heliostat.Transports.DTLS,
      transport_options: [dtls: [certfile: "cert.pem", keyfile: "key.pem"]]
    )
    ```

    ## Options

    The `:dtls` key of `:transport_options` holds the DTLS options, which are
    `HeDTLS.Config`'s: the certificate and key (`:certfile` and `:keyfile`,
    or `:cert` and `:key`), cipher suites, groups, `:max_datagram_size`,
    the retransmission timer, `:cookie_secret`, and client certificates
    (`:verify` with `:cacerts` or `:cacertfile`). They are read and checked
    once, when the server starts: a bad option makes `Heliostat.start_link/1`
    fail with `{:dtls, message}`. The other transport options go to the UDP
    sockets.

    ## How clients are let in

    A client's first ClientHello gets a HelloVerifyRequest with a cookie,
    straight from the receiver: no session starts, and nothing is kept. Only
    a ClientHello that returns a valid cookie starts a session, so a spoofed
    address can't start one, and can't make the server send its
    certificate. That is when `:max_new_sessions_per_ip` and
    `Heliostat.suspend/1` apply. Servers that share a port, or sit behind one
    load balancer, must share the `:cookie_secret`.

    A handshake that doesn't finish within `:handshake_timeout` ends the
    session with `{:handshake, :timeout}`. A handshake that fails ends it with
    `{:handshake, reason}` (after an alert to the client), where `reason` is
    `{:alert, description}` for an alert we sent and `{:peer_alert,
    description}` for one the client sent; after the handshake these are
    `{:protocol, reason}`. A close_notify from the client reaches
    `c:Heliostat.Handler.handle_close/2`, and every session that ends sends
    the client a close_notify.

    A client that starts over from the same address and port (after a
    reboot, or behind a NAT that reuses the port) ends its old session
    through `c:Heliostat.Handler.handle_close/2` once its new ClientHello
    returns a valid cookie (RFC 6347, section 4.2.8). That ClientHello is
    dropped with the old session; the client's resend, about a second
    later, starts the new one.
    """

    alias Heliostat.Session
    alias Heliostat.Transport
    alias Heliostat.Transports.UDP

    @behaviour Transport

    @typedoc "Options for `init/1` and `open_socket/2`: `:dtls` plus `:gen_udp` options."
    @type options() :: [{:dtls, keyword()} | :inet.inet_backend() | :gen_udp.open_option()]

    # Server setup

    @doc """
    Builds the `HeDTLS.Config` from the `:dtls` options, once per server.
    Returns `{:error, {:dtls, message}}` when an option is wrong.

    ## Examples

        iex> Heliostat.Transports.DTLS.init([])
        {:error, {:dtls, ":cert or :certfile is required"}}

    """
    @impl Transport
    @spec init(options()) :: {:ok, HeDTLS.Config.t()} | {:error, {:dtls, String.t()}}
    def init(options) do
      {:ok, HeDTLS.Config.new!(Keyword.get(options, :dtls, []))}
    rescue
      error in ArgumentError -> {:error, {:dtls, Exception.message(error)}}
    end

    @doc """
    Decides where a packet goes, with `HeDTLS.check_hello/3`:

      * a ClientHello with a valid cookie starts the client's session, or
        reaches it (a resent ClientHello): `{:session, peer}`
      * a ClientHello without one gets a HelloVerifyRequest: `{:reply, hvr}`
      * anything else goes to an existing session, which ignores what isn't
        its own: `{:existing, peer}`. Telling it apart reads two bytes.
      * a ClientHello cut short or broken: `:drop`

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> Heliostat.Transports.DTLS.route("not a ClientHello", {{127, 0, 0, 1}, 5000}, config)
        {:existing, {{127, 0, 0, 1}, 5000}}

    """
    @impl Transport
    @spec route(binary(), Transport.socket_info(), HeDTLS.Config.t()) :: Transport.route()
    def route(data, peer, config) do
      case HeDTLS.check_hello(data, peer, config) do
        :new -> {:session, peer}
        {:reply, hello_verify_request} -> {:reply, hello_verify_request}
        :not_hello -> {:existing, peer}
        :drop -> :drop
      end
    end

    # Sessions

    @doc """
    Starts a server connection for the client. The ClientHello that started
    the session comes next, through `session_recv/2`.

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> {:ok, [], conn} = Heliostat.Transports.DTLS.session_init({{127, 0, 0, 1}, 5000}, config)
        iex> HeDTLS.info(conn).state
        :wait_client_hello

    """
    @impl Transport
    @spec session_init(Transport.socket_info(), HeDTLS.Config.t()) ::
            {:ok, [], HeDTLS.Connection.t()}
    def session_init(peer, config), do: {:ok, [], HeDTLS.new_server(config, peer)}

    @doc """
    Gives a datagram to the connection and returns its actions.

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> {:ok, [], conn} = Heliostat.Transports.DTLS.session_init({{127, 0, 0, 1}, 5000}, config)
        iex> {:ok, actions, _conn} = Heliostat.Transports.DTLS.session_recv("junk", conn)
        iex> actions
        []

    """
    @impl Transport
    @spec session_recv(binary(), HeDTLS.Connection.t()) :: Transport.on_session_event()
    def session_recv(data, conn) do
      {conn, actions} = HeDTLS.handle_datagram(conn, data)
      {:ok, actions(actions), conn}
    end

    @doc """
    Runs the retransmission timer: resends the last flight.

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> {:ok, [], conn} = Heliostat.Transports.DTLS.session_init({{127, 0, 0, 1}, 5000}, config)
        iex> {:ok, actions, _conn} = Heliostat.Transports.DTLS.session_timer(conn)
        iex> actions
        []

    """
    @impl Transport
    @spec session_timer(HeDTLS.Connection.t()) :: Transport.on_session_event()
    def session_timer(conn) do
      {conn, actions} = HeDTLS.handle_timeout(conn)
      {:ok, actions(actions), conn}
    end

    @doc """
    Encrypts the handler's data: one record in one datagram, up to 16384
    bytes. The connection doesn't change (its record counter is shared).

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> {:ok, [], conn} = Heliostat.Transports.DTLS.session_init({{127, 0, 0, 1}, 5000}, config)
        iex> Heliostat.Transports.DTLS.session_send("too early", conn)
        {:error, :not_established}

    """
    @impl Transport
    @spec session_send(iodata(), HeDTLS.Connection.t()) :: {:ok, [iodata()]} | {:error, term()}
    def session_send(data, conn), do: HeDTLS.send(conn, data)

    @doc """
    Returns the datagrams that close the session: a close_notify, unless the
    connection is closed already (after an alert, for instance).

    ## Examples

        iex> key = :public_key.generate_key({:namedCurve, :secp256r1})
        iex> cert = :public_key.pkix_test_root_cert(~c"Test", key: key)[:cert]
        iex> config = HeDTLS.Config.new!(cert: cert, key: key)
        iex> {:ok, [], conn} = Heliostat.Transports.DTLS.session_init({{127, 0, 0, 1}, 5000}, config)
        iex> # An alert record (type 21) of level warning (1), close_notify (0)
        iex> Heliostat.Transports.DTLS.session_close(conn)
        [<<21, 254, 253, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0>>]

    """
    @impl Transport
    @spec session_close(HeDTLS.Connection.t()) :: [iodata()]
    def session_close(conn) do
      {_conn, actions} = HeDTLS.close(conn)
      for {:send, datagram} <- actions, do: datagram
    end

    @doc """
    What the session's handshake negotiated, as `HeDTLS.info/1` gives it:
    the version, cipher suite, group, client certificate (DER, or `nil`) and
    state. For use in a handler.

    ```elixir
    def handle_session(session, state) do
      %{client_certificate: cert} = Heliostat.Transports.DTLS.info(session)
      {:continue, Map.put(state, :client, cert)}
    end
    ```
    """
    @spec info(Session.t()) :: map()
    def info(%Session{protocol: conn}), do: HeDTLS.info(conn)

    # he_dtls's actions are Heliostat's, except how a connection ends:
    #   {:closed, :normal}         -> {:closed, :local_closed}  (we closed it)
    #   {:closed, :peer_closed}    -> {:closed, :peer_closed}   (a close_notify)
    #   {:closed, :peer_restarted} -> {:closed, :peer_closed}   (the client started over)
    #   {:closed, {:alert, :unknown_ca}} -> {:closed, {:error, {:alert, :unknown_ca}}}
    defp actions(actions) do
      Enum.map(actions, fn
        {:closed, :normal} ->
          {:closed, :local_closed}

        {:closed, reason} when reason in [:peer_closed, :peer_restarted] ->
          {:closed, :peer_closed}

        {:closed, reason} ->
          {:closed, {:error, reason}}

        action ->
          action
      end)
    end

    # Sockets: UDP's, without the :dtls options

    # Opens a UDP socket; the :dtls options are init/1's:
    #   open_socket(4000, dtls: [...], recbuf: 65_536) #=> {:ok, socket}
    @impl Transport
    @spec open_socket(:inet.port_number(), options()) :: Transport.on_socket_open()
    def open_socket(port, options), do: UDP.open_socket(port, Keyword.delete(options, :dtls))

    @impl Transport
    defdelegate default_options(), to: UDP
    @impl Transport
    defdelegate require_options(), to: UDP
    @impl Transport
    defdelegate close_socket(socket), to: UDP
    @impl Transport
    defdelegate send(socket, peer, data), to: UDP
    @impl Transport
    defdelegate recv(socket, length, timeout), to: UDP
    @impl Transport
    defdelegate sockname(socket), to: UDP
    @impl Transport
    defdelegate getopts(socket, options), to: UDP
    @impl Transport
    defdelegate setopts(socket, options), to: UDP
    @impl Transport
    defdelegate getstat(socket), to: UDP

    @impl Transport
    @spec secure?() :: true
    def secure?, do: true
  end
end
