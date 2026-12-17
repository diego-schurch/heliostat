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

  # Opens a socket on the port with the resolved options. A Unix socket has
  # no port, and OTP accepts only 0 for one, so the port is ignored there:
  #   open_socket(1234, recbuf: 65_536)                 #=> {:ok, socket}
  #   open_socket(4000, ifaddr: {:local, "/tmp/a.sock"}) #=> {:ok, socket}
  @impl Transport
  @spec open_socket(:inet.port_number(), options()) :: Transport.on_socket_open()
  def open_socket(port, user_options) do
    case Transport.unix_path(user_options) do
      nil ->
        :gen_udp.open(port, Transport.resolve_options(__MODULE__, user_options))

      path ->
        # A socket file left by a previous run makes the bind fail with :eaddrinuse
        Transport.remove_socket_file(path)
        :gen_udp.open(0, Transport.resolve_options(__MODULE__, user_options))
    end
  end

  # Closes the socket, and removes its file for a Unix socket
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

  # Sends one datagram to a peer:
  #   send(socket, {{127, 0, 0, 1}, 50123}, "hi") #=> :ok
  @impl Transport
  @spec send(Transport.socket(), Transport.socket_info(), iodata()) :: Transport.on_send()
  def send(socket, {address, port}, data), do: :gen_udp.send(socket, address, port, data)

  # Waits for one datagram:
  #   recv(socket, 0, 1_000) #=> {:ok, {{127, 0, 0, 1}, 50123, "hi"}} | {:error, :timeout}
  @impl Transport
  @spec recv(Transport.socket(), non_neg_integer(), timeout()) :: Transport.on_recv()
  defdelegate recv(socket, length, timeout), to: :gen_udp

  @impl Transport
  @spec sockname(Transport.socket()) :: Transport.on_sockname()
  def sockname(socket) do
    # Unix sockets have no port, so add 0 to keep the {address, port} shape:
    #   IP   -> {:ok, {{0, 0, 0, 0}, 1234}}
    #   Unix -> {:ok, {{:local, "/tmp/app.sock"}, 0}}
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
    # Changing a required option would break what open_socket/2 guarantees:
    #   setopts(socket, recbuf: 65_536) #=> :ok
    #   setopts(socket, mode: :list)    #=> {:error, :einval}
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
  @spec secure?() :: false
  def secure?, do: false

  # Each client address is a session, started by its first packet:
  #   route("hi", {{127, 0, 0, 1}, 50123}, nil) #=> {:session, {{127, 0, 0, 1}, 50123}}
  @impl Transport
  @spec route(binary(), Transport.socket_info(), nil) :: {:session, Transport.socket_info()}
  def route(_data, peer, _state), do: {:session, peer}
end
