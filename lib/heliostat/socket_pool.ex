defmodule Heliostat.SocketPool do
  @moduledoc """
  Opens and owns all the server's sockets, bound to the same port, and hands
  one to each receiver.

  Owning the sockets here means they stay open, with any queued packets, when
  a receiver crashes. Receivers read from them with `recv` (passive mode),
  which works from a process that doesn't own the socket.
  """

  use GenServer, restart: :transient

  alias Heliostat.{ServerConfig, Transport}

  @type state :: %{
          transport_module: module(),
          sockets: [{pos_integer(), Transport.socket()}],
          local_info: Transport.socket_info()
        }

  @spec start_link(ServerConfig.t()) :: GenServer.on_start()
  def start_link(%ServerConfig{} = config), do: GenServer.start_link(__MODULE__, config)

  @doc "Returns the address and port the sockets are bound to."
  @spec local_info(GenServer.server()) :: Transport.socket_info()
  def local_info(server), do: GenServer.call(server, :local_info)

  @doc "Returns the socket a receiver should read from, spreading receivers evenly."
  @spec socket_for(GenServer.server(), pos_integer()) :: Transport.socket()
  def socket_for(server, receiver_id), do: GenServer.call(server, {:socket_for, receiver_id})

  @impl GenServer
  @spec init(ServerConfig.t()) :: {:ok, state()} | {:stop, term()}
  def init(%ServerConfig{} = config) do
    # Without this, terminate/2 isn't called when the supervisor shuts us down
    Process.flag(:trap_exit, true)

    case open_sockets(config) do
      {:ok, sockets, local_info} ->
        {:ok,
         %{transport_module: config.transport_module, sockets: sockets, local_info: local_info}}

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
    # Closing through the transport also removes Unix socket files
    close_sockets(state.transport_module, state.sockets)
  end

  defp open_sockets(%ServerConfig{} = config) do
    transport = config.transport_module

    with {:ok, first} <- transport.open(config.port, config.transport_options),
         {:ok, local_info} <- sockname(transport, first) do
      port = bind_port(local_info, config)

      case open_more(config, port, 2, ServerConfig.num_sockets(config), [{1, first}]) do
        {:ok, sockets} -> {:ok, sockets, local_info}
        {:error, reason, sockets} -> fail(transport, sockets, reason)
      end
    end
  end

  defp open_more(_config, _port, next_id, total, sockets) when next_id > total,
    do: {:ok, Enum.reverse(sockets)}

  defp open_more(config, port, next_id, total, sockets) do
    case config.transport_module.open(port, config.transport_options) do
      {:ok, socket} -> open_more(config, port, next_id + 1, total, [{next_id, socket} | sockets])
      {:error, reason} -> {:error, reason, sockets}
    end
  end

  defp sockname(transport, socket) do
    case transport.sockname(socket) do
      {:ok, local_info} -> {:ok, local_info}
      {:error, reason} -> fail(transport, [{1, socket}], reason)
    end
  end

  # With port 0 the OS picks a port for the first socket; the others must use the same one
  defp bind_port({{:local, _}, _}, config), do: config.port
  defp bind_port({_ip, port}, _config), do: port

  defp fail(transport, sockets, reason) do
    close_sockets(transport, sockets)
    {:error, reason}
  end

  defp close_sockets(transport, sockets) do
    Enum.each(sockets, fn {_id, socket} -> transport.close(socket) end)
  end
end
