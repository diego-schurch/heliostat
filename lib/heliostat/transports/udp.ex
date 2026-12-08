defmodule Heliostat.Transports.UDP do
  @moduledoc """
  UDP and Unix datagram implementation of `Heliostat.Transport`.

  IP sockets share their port through `reuseport_lb`, so a pool of sockets can
  be opened on the same port. Load balancing between them only happens on Linux.
  """

  alias Heliostat.Transport

  @behaviour Transport

  @impl Transport
  def default_options() do
    [reuseport: true, reuseport_lb: true, buffer: 65_536, active: false]
  end

  @impl Transport
  def require_options() do
    [mode: :binary]
  end

  @impl Transport
  @spec open(:inet.port_number(), Transport.socket_options()) :: Transport.on_socket_open()
  def open(port, user_options) do
    # :inet_backend must be the first option
    {backend, user_options} = Enum.split_with(user_options, &match?({:inet_backend, _}, &1))

    # Later options win, so required options go last
    options = backend ++ defaults(user_options) ++ user_options ++ require_options()

    # A socket file left by a previous run makes the bind fail with :eaddrinuse
    remove_socket_file(unix_path(user_options))

    :gen_udp.open(port, options)
  end

  @impl Transport
  @spec close(Transport.socket()) :: Transport.on_socket_close()
  def close(socket) do
    # Read the path before closing, since a closed socket has no name
    path =
      case :inet.sockname(socket) do
        {:ok, {:local, path}} -> path
        _ -> nil
      end

    result = :gen_udp.close(socket)
    remove_socket_file(path)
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
    if Enum.any?(options, &overrides_required?/1) do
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

  # Unix sockets are addressed by path, so port sharing doesn't apply to them
  @spec defaults(Transport.socket_options()) :: keyword()
  defp defaults(user_options) do
    if unix_path(user_options) do
      Keyword.drop(default_options(), [:reuseport, :reuseport_lb])
    else
      default_options()
    end
  end

  # The path of a Unix socket, given as `ifaddr: {:local, path}` or `ip: {:local, path}`
  @spec unix_path(Transport.socket_options()) :: Path.t() | nil
  defp unix_path(options) do
    Enum.find_value(options, fn
      {key, {:local, path}} when key in [:ifaddr, :ip] -> path
      _ -> nil
    end)
  end

  # Only socket files are removed, never a regular file at the same path
  @spec remove_socket_file(Path.t() | nil) :: :ok
  defp remove_socket_file(nil), do: :ok

  defp remove_socket_file(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :other}} -> File.rm(path)
      _ -> :ok
    end

    :ok
  end

  # `:list` and `:binary` are bare atoms for the `mode` option
  @spec overrides_required?(term()) :: boolean()
  defp overrides_required?(:list), do: overrides_required?({:mode, :list})
  defp overrides_required?(:binary), do: overrides_required?({:mode, :binary})

  defp overrides_required?({key, value}) do
    case Keyword.fetch(require_options(), key) do
      {:ok, required} -> value != required
      :error -> false
    end
  end

  defp overrides_required?(_option), do: false
end
