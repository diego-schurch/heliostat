defmodule Heliostat.Transports.UDP do
  @moduledoc """
  The default transport: UDP, or Unix datagram sockets.

  Sockets share their port with `reuseport_lb`; the OS balances clients across
  them on Linux only. For a Unix socket, pass a path:

  ```elixir
  Heliostat.start_link(handler_module: Echo, transport_options: [ifaddr: {:local, "/tmp/app.sock"}])
  ```
  """

  alias Heliostat.Transport

  @behaviour Transport

  @typedoc "Options for `:gen_udp.open/2`."
  @type options() :: [:inet.inet_backend() | :gen_udp.open_option()]

  @impl Transport
  @spec default_options() :: options()
  def default_options() do
    [reuseport: true, reuseport_lb: true, buffer: 65_536, active: false]
  end

  @impl Transport
  @spec require_options() :: options()
  def require_options() do
    [mode: :binary]
  end

  @impl Transport
  @spec open_socket(:inet.port_number(), options()) :: Transport.on_socket_open()
  def open_socket(port, user_options) do
    # A socket file left by a previous run makes the bind fail with :eaddrinuse
    user_options |> Transport.unix_path() |> Transport.remove_socket_file()

    :gen_udp.open(port, Transport.resolve_options(__MODULE__, user_options))
  end

  @impl Transport
  @spec close_socket(Transport.socket()) :: Transport.on_socket_close()
  def close_socket(socket) do
    # Read the path before closing, since a closed socket has no name
    path =
      case :inet.sockname(socket) do
        {:ok, {:local, path}} -> path
        _ -> nil
      end

    result = :gen_udp.close(socket)
    Transport.remove_socket_file(path)
    result
  end

  @impl Transport
  @spec send(Transport.socket(), Transport.socket_info(), iodata()) :: Transport.on_send()
  def send(socket, {address, port}, data), do: :gen_udp.send(socket, address, port, data)

  @impl Transport
  @spec recv(Transport.socket(), non_neg_integer(), timeout()) :: Transport.on_recv()
  defdelegate recv(socket, length, timeout), to: :gen_udp

  @impl Transport
  @spec sockname(Transport.socket()) :: Transport.on_sockname()
  def sockname(socket) do
    # Unix sockets have no port, so add 0 to keep the {address, port} shape
    case :inet.sockname(socket) do
      {:ok, {:local, _} = address} -> {:ok, {address, 0}}
      other -> other
    end
  end

  @impl Transport
  @spec getopts(Transport.socket(), Transport.socket_get_options()) :: Transport.on_getopts()
  defdelegate getopts(socket, options), to: :inet

  @impl Transport
  @spec setopts(Transport.socket(), Transport.socket_set_options()) :: Transport.on_setopts()
  def setopts(socket, options) do
    # Changing a required option would break what open/2 guarantees
    if Transport.overrides_required?(options, require_options()) do
      {:error, :einval}
    else
      :inet.setopts(socket, options)
    end
  end

  @impl Transport
  @spec getstat(Transport.socket()) :: Transport.socket_stats()
  defdelegate getstat(socket), to: :inet

  @impl Transport
  @spec controlling_process(Transport.socket(), pid()) :: Transport.on_controlling_process()
  defdelegate controlling_process(socket, pid), to: :gen_udp

  @impl Transport
  @spec secure?() :: false
  def secure?, do: false

  @impl Transport
  @spec mode() :: :datagram
  def mode, do: :datagram

  # Each client address is a session, started by its first packet
  @impl Transport
  @spec route(binary(), Transport.socket_info()) :: {:session, Transport.socket_info()}
  def route(_data, peer), do: {:session, peer}

  # UDP has no connections, so these pass the socket through unchanged
  @impl Transport
  @spec accept(Transport.socket()) :: {:ok, Transport.socket()}
  def accept(socket), do: {:ok, socket}

  @impl Transport
  @spec handshake(Transport.socket()) :: {:ok, Transport.socket()}
  def handshake(socket), do: {:ok, socket}

  @impl Transport
  @spec handshake(Transport.socket(), timeout()) :: {:ok, Transport.socket()}
  def handshake(socket, _timeout), do: {:ok, socket}

  @impl Transport
  @spec shutdown(Transport.socket(), Transport.shutdown_how()) :: :ok
  def shutdown(_socket, _how), do: :ok

  # Returns {:error, :enotconn} unless the socket was connected to a peer
  @impl Transport
  @spec peername(Transport.socket()) :: Transport.on_peername()
  defdelegate peername(socket), to: :inet

  @impl Transport
  @spec peercert(Transport.socket()) :: {:error, :not_secure}
  def peercert(_socket), do: {:error, :not_secure}

  @impl Transport
  @spec connection_information(Transport.socket()) :: {:error, :not_secure}
  def connection_information(_socket), do: {:error, :not_secure}
end
