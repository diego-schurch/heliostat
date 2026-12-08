defmodule Heliostat.Transport do
  # TODO IMPLEMENT DTLS
  # This implementation just works on linux hosts due SO_REUSEPORT (reuseport load balancing)

  # Sockets and options
  @type socket() :: :inet.socket() | :ssl.sslsocket()

  @type socket_options() ::
          [:inet.inet_backend() | :gen_udp.open_option()] | [:ssl.tls_server_option()]

  @type address() :: :inet.ip_address() | :inet.local_address()

  @type socket_info() :: {address(), :inet.port_number()}

  @type socket_stats() :: {:ok, [{:inet.stat_option(), integer()}]} | {:error, :inet.posix()}

  @type socket_get_options() :: [:inet.socket_getopt()]

  @type socket_set_options() :: [:inet.socket_setopt()]

  @type shutdown_how() :: :read | :write | :read_write

  # Return values: UDP, Unix and DTLS
  @type on_socket_open() :: {:ok, socket()} | {:error, term()}

  @type on_socket_close() :: :ok | {:error, any()}

  @type on_sockname() :: {:ok, socket_info()} | {:error, :inet.posix()}

  @type on_getopts() :: {:ok, [:inet.socket_optval()]} | {:error, :inet.posix()}

  @type on_setopts() :: :ok | {:error, :inet.posix()}

  @type on_send() :: :ok | {:error, term()}

  # UDP and Unix receive the sender with the data; DTLS sockets belong to one client
  @type on_recv() ::
          {:ok, {address(), :inet.port_number(), binary()}}
          | {:ok, binary()}
          | {:error, :closed | :timeout | :inet.posix()}

  # Return values: DTLS only
  @type on_accept() :: {:ok, socket()} | {:error, :closed | :timeout | :ssl.error_alert()}

  @type on_handshake() :: {:ok, socket()} | {:error, :closed | :timeout | :ssl.error_alert()}

  @type on_controlling_process() ::
          :ok | {:error, :closed | :not_owner | :badarg | :inet.posix()}

  @type on_shutdown() :: :ok | {:error, :inet.posix()}

  @type on_peername() :: {:ok, socket_info()} | {:error, :inet.posix()}

  @type on_peercert() :: {:ok, :public_key.der_encoded()} | {:error, reason :: any()}

  @type on_connection_information() ::
          {:ok, :ssl.connection_info()} | {:error, reason :: any()}

  # Callbacks: options
  @callback default_options() :: socket_options()
  @callback require_options() :: socket_options()

  # Callbacks: UDP, Unix and DTLS
  @callback open(:inet.port_number(), socket_options()) :: on_socket_open()
  @callback close(socket()) :: on_socket_close()
  @callback send(socket(), socket_info(), iodata()) :: on_send()
  @callback recv(socket(), non_neg_integer(), timeout()) :: on_recv()
  @callback sockname(socket()) :: on_sockname()
  @callback getopts(socket(), socket_get_options()) :: on_getopts()
  @callback setopts(socket(), socket_set_options()) :: on_setopts()
  @callback getstat(socket()) :: socket_stats()
  @callback controlling_process(socket(), pid()) :: on_controlling_process()
  @callback secure?() :: boolean()

  # Callbacks: used by DTLS; non-secure transports pass through or return an error
  @callback accept(socket()) :: on_accept()
  @callback handshake(socket()) :: on_handshake()
  @callback handshake(socket(), timeout()) :: on_handshake()
  @callback shutdown(socket(), shutdown_how()) :: on_shutdown()
  @callback peername(socket()) :: on_peername()
  @callback peercert(socket()) :: on_peercert()
  @callback connection_information(socket()) :: on_connection_information()
end
