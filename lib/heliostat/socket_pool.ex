defmodule Heliostat.SocketPool do
  @moduledoc false
  # Opens and owns the server's sockets, so they survive receiver crashes

  use GenServer, restart: :transient

  alias Heliostat.{ServerConfig, Transport}

  @type state :: %{
          transport_module: module(),
          sockets: [{pos_integer(), Transport.socket()}],
          local_info: Transport.socket_info()
        }

  @spec start_link(ServerConfig.t()) :: GenServer.on_start()
  def start_link(%ServerConfig{} = config), do: GenServer.start_link(__MODULE__, config)

  # local_info(pool) #=> {{0, 0, 0, 0}, 1234}
  @doc "Returns the address and port the sockets are bound to."
  @spec local_info(GenServer.server()) :: Transport.socket_info()
  def local_info(server), do: GenServer.call(server, :local_info)

  # With 4 sockets: receiver 1 -> socket 1, ..., receiver 5 -> socket 1
  @doc "Returns the socket for a receiver, spreading receivers evenly."
  @spec socket_for(GenServer.server(), pos_integer()) :: Transport.socket()
  def socket_for(server, receiver_id), do: GenServer.call(server, {:socket_for, receiver_id})

  @impl GenServer
  @spec init(ServerConfig.t()) :: {:ok, state()} | {:stop, term()}
  def init(%ServerConfig{} = config) do
    # So terminate/2 runs on shutdown
    Process.flag(:trap_exit, true)

    case open_sockets(config) do
      {:ok, sockets, local_info} ->
        {
          :ok,
          %{transport_module: config.transport_module, sockets: sockets, local_info: local_info}
        }

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call(:local_info, _from, state), do: {:reply, state.local_info, state}

  def handle_call({:socket_for, receiver_id}, _from, state) do
    socket_id = rem(receiver_id - 1, length(state.sockets)) + 1
    {^socket_id, socket} = List.keyfind(state.sockets, socket_id, 0)
    {:reply, socket, state}
  end

  @impl GenServer
  def terminate(_reason, state) do
    # The transport's close_socket also removes Unix socket files
    close_sockets(state.transport_module, state.sockets)
  end

  # Opens the first socket, reads its port, then opens the rest on that port:
  #   num_sockets: 3, port: 0 -> sockets 1..3, all on the port the OS chose
  defp open_sockets(%ServerConfig{} = config) do
    transport = config.transport_module

    with {:ok, first} <- transport.open_socket(config.port, config.transport_options),
         {:ok, local_info} <- sockname(transport, first) do
      port = resolve_port(local_info, config)

      case open_more_sockets(config, port, 2, ServerConfig.sockets_to_open(config), [{1, first}]) do
        {:ok, sockets} -> {:ok, sockets, local_info}
        {:error, reason, sockets} -> fail(transport, sockets, reason)
      end
    end
  end

  # Opens sockets next_id..total, returning those opened so far on failure:
  #   {:ok, [{1, s1}, {2, s2}]} | {:error, :eaddrinuse, [{1, s1}]}
  defp open_more_sockets(_config, _port, next_id, total, sockets) when next_id > total,
    do: {:ok, Enum.reverse(sockets)}

  defp open_more_sockets(config, port, next_id, total, sockets) do
    case config.transport_module.open_socket(port, config.transport_options) do
      {:ok, socket} ->
        open_more_sockets(config, port, next_id + 1, total, [{next_id, socket} | sockets])

      {:error, reason} ->
        {:error, reason, sockets}
    end
  end

  # Reads the first socket's address, closing it if that fails
  defp sockname(transport, socket) do
    case transport.sockname(socket) do
      {:ok, local_info} -> {:ok, local_info}
      {:error, reason} -> fail(transport, [{1, socket}], reason)
    end
  end

  # With port 0, the other sockets reuse the port the OS gave the first one:
  #   {{0, 0, 0, 0}, 54321}          -> 54321
  #   {{:local, "/tmp/app.sock"}, 0} -> the configured port

  # Unix socket: there's no port, so keep the configured one
  defp resolve_port({{:local, _}, _}, config), do: config.port
  # IP socket: use the port the first socket got
  defp resolve_port({_ip, port}, _config), do: port

  # Closes what was opened, so a failed start leaks no sockets
  defp fail(transport, sockets, reason) do
    close_sockets(transport, sockets)
    {:error, reason}
  end

  defp close_sockets(transport, sockets) do
    Enum.each(sockets, fn {_id, socket} -> transport.close_socket(socket) end)
  end
end
