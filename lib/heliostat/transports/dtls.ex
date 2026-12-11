defmodule Heliostat.Transports.DTLS do
  @moduledoc """
  An encrypted transport: DTLS 1.2 over the server's UDP sockets, using
  [ExDTLS](https://hex.pm/packages/ex_dtls) (OpenSSL) in each session.

  Like UDP, every socket on the port receives packets and each client is a
  session keyed by its address, so DTLS scales across `:num_sockets` sockets.
  The handshake runs inside the session; `c:Heliostat.Handler.handle_session/2`
  runs once it completes, and handlers see and send plain data.

  `ex_dtls` is an optional dependency, and needs OpenSSL to build:

  ```elixir
  {:ex_dtls, "~> 0.18"}
  ```

  ```elixir
  Heliostat.start_link(
    handler_module: Echo,
    transport_module: Heliostat.Transports.DTLS,
    transport_options: [certfile: "cert.pem", keyfile: "key.pem"]
  )
  ```

  ## Options

  These are taken out of `:transport_options`; the rest go to the UDP socket.

  * `:certfile` and `:keyfile` - PEM files with the server's certificate and
    private key, or `:cert` (DER) and `:key` (`{type, der}`, as `:public_key`
    decodes it)
  * `:verify` - `:verify_none` (default) or `:verify_peer`. With `:verify_peer`
    the client must send a certificate that is listed in `:cacertfile` (PEM)
    or `:cacerts` (DER list), or issued directly by one listed there. It is
    checked once the handshake ends; failing ends the session with
    `{:handshake, {:bad_cert, reason}}`, and no certificate with
    `{:handshake, :handshake_error}`.

    OpenSSL inside ExDTLS has no CA store and only lets self-signed client
    certificates through, as WebRTC uses them. So in practice each client has
    a self-signed certificate and you list (pin) the ones you accept.

  ## Limits

  * There is no DTLS cookie exchange: ExDTLS doesn't enable OpenSSL's. A spoofed
    ClientHello starts a session and gets the server's certificate in reply.
    Set `:max_new_sessions_per_ip` to cap how much any one address can cause,
    and keep `:handshake_timeout` short.
  * ExDTLS reads one record per datagram, into a 1500-byte buffer: keep each
    datagram's payload under the path MTU (about 1200 bytes is safe).
  """

  alias Heliostat.Transport
  alias Heliostat.Transports.UDP

  @behaviour Transport

  # ExDTLS is an optional dependency, checked at runtime by init/1
  @compile {:no_warn_undefined, ExDTLS}

  @dtls_options [:certfile, :keyfile, :cert, :key, :verify, :cacertfile, :cacerts]

  @typedoc "Options for `init/1`: the DTLS options above plus `:gen_udp` options."
  @type options() :: [
          {:certfile, Path.t()}
          | {:keyfile, Path.t()}
          | {:cert, :public_key.der_encoded()}
          | {:key, {atom(), :public_key.der_encoded()}}
          | {:verify, :verify_none | :verify_peer}
          | {:cacertfile, Path.t()}
          | {:cacerts, [:public_key.der_encoded()]}
          | :inet.inet_backend()
          | :gen_udp.open_option()
        ]

  @typedoc "What every session of a server shares."
  @type state() :: %{
          cert: :public_key.der_encoded(),
          key: :public_key.der_encoded(),
          verify: :verify_none | :verify_peer,
          cacerts: [:public_key.der_encoded()]
        }

  # Server setup

  @impl Transport
  @spec init(options()) :: {:ok, state()} | {:error, term()}
  def init(options) do
    with :ok <- ensure_ex_dtls(),
         {:ok, cert} <- read_cert(options),
         {:ok, key} <- read_key(options),
         {:ok, verify, cacerts} <- read_verify(options) do
      {:ok, %{cert: cert, key: key, verify: verify, cacerts: cacerts}}
    end
  end

  # Only a ClientHello (a handshake record in epoch 0, message type 1) may start
  # a session; anything else needs one already
  @impl Transport
  @spec route(binary(), Transport.socket_info(), state()) :: Transport.route()
  def route(<<22, 254, _minor, 0::16, _seq::48, _length::16, 1, _rest::binary>>, peer, _state),
    do: {:session, peer}

  def route(_data, peer, _state), do: {:existing, peer}

  # Sessions

  @impl Transport
  @spec session_init(Transport.socket_info(), state()) ::
          {:ok, [Transport.action()], {reference(), state()}} | {:error, term()}
  def session_init(_peer, state) do
    dtls =
      ExDTLS.init(
        mode: :server,
        dtls_srtp: false,
        cert: state.cert,
        pkey: state.key,
        # ExDTLS then asks for a client certificate; its chain is checked below
        verify_peer: state.verify == :verify_peer
      )

    {:ok, [], {dtls, state}}
  rescue
    error -> {:error, {:init, Exception.message(error)}}
  end

  @impl Transport
  @spec session_recv(binary(), {reference(), state()}) :: Transport.on_session_event()
  def session_recv(data, {dtls, _state} = protocol) do
    case ExDTLS.handle_data(dtls, data) do
      {:ok, plain} ->
        {:ok, [{:data, plain}], protocol}

      :handshake_want_read ->
        {:ok, [], protocol}

      {:handshake_packets, packets, timeout} ->
        {:ok, sends(packets) ++ [{:timer, timeout}], protocol}

      {:handshake_finished, _local_keys, _remote_keys, _profile, packets} ->
        finish(protocol, sends(packets))

      {:handshake_finished, _local_keys, _remote_keys, _profile} ->
        finish(protocol, [])

      {:error, reason} when reason in [:peer_closed_for_writing, :closed] ->
        {:ok, [:closed], protocol}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl Transport
  @spec session_send(iodata(), {reference(), state()}) :: {:ok, [binary()]} | {:error, term()}
  def session_send(data, {dtls, _state}) do
    ExDTLS.write_data(dtls, IO.iodata_to_binary(data))
  end

  @impl Transport
  @spec session_timer({reference(), state()}) :: Transport.on_session_event()
  def session_timer({dtls, _state} = protocol) do
    case ExDTLS.handle_timeout(dtls) do
      :ok -> {:ok, [], protocol}
      {:retransmit, packets, timeout} -> {:ok, sends(packets) ++ [{:timer, timeout}], protocol}
      {:error, :closed} -> {:ok, [:closed], protocol}
    end
  end

  # A close_notify alert when the handshake had finished
  @impl Transport
  @spec session_close({reference(), state()}) :: [binary()]
  def session_close({dtls, _state}) do
    case ExDTLS.close(dtls) do
      {:ok, packets} -> packets
      _other -> []
    end
  rescue
    _error -> []
  end

  @doc """
  Returns the client's certificate (DER), or `nil` when it sent none.

  ```elixir
  def handle_session(session, state) do
    cert = Heliostat.Transports.DTLS.peercert(session)
    {:continue, Map.put(state, :client_cert, cert)}
  end
  ```
  """
  @spec peercert(Heliostat.Session.t()) :: :public_key.der_encoded() | nil
  def peercert(%Heliostat.Session{protocol: {dtls, _state}}), do: ExDTLS.get_peer_cert(dtls)

  # Sockets: the same as UDP, without the DTLS options

  @impl Transport
  @spec default_options() :: UDP.options()
  defdelegate default_options(), to: UDP

  @impl Transport
  @spec require_options() :: UDP.options()
  defdelegate require_options(), to: UDP

  @impl Transport
  @spec open_socket(:inet.port_number(), options()) :: Transport.on_socket_open()
  def open_socket(port, options), do: UDP.open_socket(port, Keyword.drop(options, @dtls_options))

  @impl Transport
  @spec close_socket(Transport.socket()) :: Transport.on_socket_close()
  defdelegate close_socket(socket), to: UDP

  @impl Transport
  @spec send(Transport.socket(), Transport.socket_info(), iodata()) :: Transport.on_send()
  defdelegate send(socket, peer, data), to: UDP

  @impl Transport
  @spec recv(Transport.socket(), non_neg_integer(), timeout()) :: Transport.on_recv()
  defdelegate recv(socket, length, timeout), to: UDP

  @impl Transport
  @spec sockname(Transport.socket()) :: Transport.on_sockname()
  defdelegate sockname(socket), to: UDP

  @impl Transport
  @spec getopts(Transport.socket(), Transport.socket_get_options()) :: Transport.on_getopts()
  defdelegate getopts(socket, options), to: UDP

  @impl Transport
  @spec setopts(Transport.socket(), Transport.socket_set_options()) :: Transport.on_setopts()
  defdelegate setopts(socket, options), to: UDP

  @impl Transport
  @spec getstat(Transport.socket()) :: Transport.socket_stats()
  defdelegate getstat(socket), to: UDP

  @impl Transport
  @spec secure?() :: true
  def secure?, do: true

  # Helpers

  defp sends(packets), do: Enum.map(packets, &{:send, &1})

  # The client's certificate chain is checked once the handshake is done
  defp finish({dtls, state} = protocol, sends) do
    case check_peer(dtls, state) do
      :ok -> {:ok, sends ++ [{:timer, :cancel}, :established], protocol}
      {:error, reason} -> {:error, {:bad_cert, reason}}
    end
  end

  defp check_peer(_dtls, %{verify: :verify_none}), do: :ok

  defp check_peer(dtls, %{cacerts: cacerts}) do
    case ExDTLS.get_peer_cert(dtls) do
      nil -> {:error, :no_peer_cert}
      peer_cert -> validate_peer_cert(peer_cert, cacerts)
    end
  end

  @doc false
  # Valid if one of the CAs issued the client's certificate
  @spec validate_peer_cert(:public_key.der_encoded(), [:public_key.der_encoded()]) ::
          :ok | {:error, term()}
  def validate_peer_cert(peer_cert, cacerts) do
    Enum.reduce_while(cacerts, {:error, :unknown_ca}, fn ca, error ->
      case :public_key.pkix_path_validation(ca, [peer_cert], []) do
        {:ok, _result} -> {:halt, :ok}
        {:error, {:bad_cert, reason}} -> {:cont, pick_error(error, reason)}
      end
    end)
  end

  # A specific reason from a matching CA beats the generic one
  defp pick_error({:error, :unknown_ca}, reason) when reason != :invalid_issuer,
    do: {:error, reason}

  defp pick_error(error, _reason), do: error

  defp ensure_ex_dtls do
    if Code.ensure_loaded?(ExDTLS) do
      :ok
    else
      {:error, {:missing_dependency, :ex_dtls}}
    end
  end

  defp read_cert(options) do
    case {options[:cert], options[:certfile]} do
      {cert, _} when is_binary(cert) -> {:ok, cert}
      {nil, path} when is_binary(path) -> pem_entry(path, :Certificate)
      _ -> {:error, :no_certificate}
    end
  end

  # ExDTLS reads the key as DER of any type
  defp read_key(options) do
    case {options[:key], options[:keyfile]} do
      {{_type, der}, _} when is_binary(der) -> {:ok, der}
      {nil, path} when is_binary(path) -> pem_entry(path, :key)
      _ -> {:error, :no_key}
    end
  end

  defp read_verify(options) do
    case Keyword.get(options, :verify, :verify_none) do
      :verify_none ->
        {:ok, :verify_none, []}

      :verify_peer ->
        case read_cacerts(options) do
          {:ok, []} -> {:error, :no_cacerts}
          {:ok, cacerts} -> {:ok, :verify_peer, cacerts}
          error -> error
        end

      other ->
        {:error, {:invalid_verify, other}}
    end
  end

  defp read_cacerts(options) do
    case {options[:cacerts], options[:cacertfile]} do
      {cacerts, _} when is_list(cacerts) -> {:ok, cacerts}
      {nil, path} when is_binary(path) -> pem_entries(path, :Certificate)
      _ -> {:ok, []}
    end
  end

  defp pem_entry(path, kind) do
    case pem_entries(path, kind) do
      {:ok, [der | _]} -> {:ok, der}
      {:ok, []} -> {:error, {:no_pem_entry, kind, path}}
      error -> error
    end
  end

  # :key matches any private key type
  defp pem_entries(path, kind) do
    case File.read(path) do
      {:ok, pem} ->
        ders =
          for {type, der, :not_encrypted} <- :public_key.pem_decode(pem),
              pem_kind?(type, kind),
              do: der

        {:ok, ders}

      {:error, reason} ->
        {:error, {:file, path, reason}}
    end
  end

  defp pem_kind?(type, :key), do: type in [:RSAPrivateKey, :ECPrivateKey, :PrivateKeyInfo]
  defp pem_kind?(type, kind), do: type == kind
end
