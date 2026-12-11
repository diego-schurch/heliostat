defmodule Heliostat.Transports.DTLS do
  @moduledoc """
  An encrypted transport using DTLS from Erlang's `:ssl`.

  Each client gets its own socket from `accept/1`. `:ssl` allows one DTLS
  listen socket per address and port, shared by `:num_acceptors` processes.

  ```elixir
  Heliostat.start_link(
    handler_module: Echo,
    transport_module: Heliostat.Transports.DTLS,
    transport_options: [certfile: "cert.pem", keyfile: "key.pem"]
  )
  ```
  """

  alias Heliostat.Transport

  @behaviour Transport

  @typedoc "Options for `:ssl.listen/2`."
  @type options() :: [:ssl.tls_server_option()]

  @impl Transport
  @spec default_options() :: options()
  def default_options() do
    [active: false]
  end

  @impl Transport
  @spec require_options() :: options()
  def require_options() do
    [protocol: :dtls, mode: :binary]
  end

  @impl Transport
  @spec open_socket(:inet.port_number(), options()) :: Transport.on_socket_open()
  def open_socket(port, user_options) do
    :ssl.listen(port, Transport.resolve_options(__MODULE__, user_options))
  end

  @impl Transport
  @spec close_socket(Transport.socket()) :: Transport.on_socket_close()
  defdelegate close_socket(socket), to: :ssl, as: :close

  # A DTLS socket belongs to one client, so the destination isn't needed
  @impl Transport
  @spec send(Transport.socket(), Transport.socket_info(), iodata()) :: Transport.on_send()
  def send(socket, _peer, data), do: :ssl.send(socket, data)

  @impl Transport
  @spec recv(Transport.socket(), non_neg_integer(), timeout()) :: Transport.on_recv()
  defdelegate recv(socket, length, timeout), to: :ssl

  @impl Transport
  @spec sockname(Transport.socket()) :: Transport.on_sockname()
  defdelegate sockname(socket), to: :ssl

  @impl Transport
  @spec getopts(Transport.socket(), Transport.socket_get_options()) :: Transport.on_getopts()
  defdelegate getopts(socket, options), to: :ssl

  @impl Transport
  @spec setopts(Transport.socket(), Transport.socket_set_options()) :: Transport.on_setopts()
  def setopts(socket, options) do
    # Changing a required option would break what open/2 guarantees
    if Transport.overrides_required?(options, require_options()) do
      {:error, :einval}
    else
      :ssl.setopts(socket, options)
    end
  end

  @impl Transport
  @spec getstat(Transport.socket()) :: Transport.socket_stats()
  defdelegate getstat(socket), to: :ssl

  @impl Transport
  @spec controlling_process(Transport.socket(), pid()) :: Transport.on_controlling_process()
  defdelegate controlling_process(socket, pid), to: :ssl

  @impl Transport
  @spec secure?() :: true
  def secure?, do: true

  @impl Transport
  @spec mode() :: :connection
  def mode, do: :connection

  # Never called: DTLS packets arrive on each client's own socket
  @impl Transport
  @spec route(binary(), Transport.socket_info()) :: :drop
  def route(_data, _peer), do: :drop

  @impl Transport
  @spec accept(Transport.socket()) :: Transport.on_accept()
  def accept(listen_socket), do: :ssl.transport_accept(listen_socket)

  @impl Transport
  @spec handshake(Transport.socket()) :: Transport.on_handshake()
  defdelegate handshake(socket), to: :ssl

  @impl Transport
  @spec handshake(Transport.socket(), timeout()) :: Transport.on_handshake()
  defdelegate handshake(socket, timeout), to: :ssl

  @impl Transport
  @spec shutdown(Transport.socket(), Transport.shutdown_how()) :: Transport.on_shutdown()
  defdelegate shutdown(socket, how), to: :ssl

  @impl Transport
  @spec peername(Transport.socket()) :: Transport.on_peername()
  defdelegate peername(socket), to: :ssl

  @impl Transport
  @spec peercert(Transport.socket()) :: Transport.on_peercert()
  defdelegate peercert(socket), to: :ssl

  @impl Transport
  @spec connection_information(Transport.socket()) :: Transport.on_connection_information()
  defdelegate connection_information(socket), to: :ssl
end
