defmodule Heliostat.Receiver do
  @moduledoc """
  Takes a socket from the `Heliostat.SocketPool` and loops on it.

  * **Datagram transports (UDP):** reads packets with `recv` and sends each to
    its client's handler. Each socket has exactly one receiver, because a socket
    rejects a second concurrent `recv` with `{:error, :ealready}`.
  * **Connection transports (DTLS):** waits for new clients with `accept`, and
    hands each client's socket to a new handler, which runs the handshake.
    Several receivers share the one listen socket.
  """

  use Task, restart: :permanent

  @retry_delay 10

  alias Heliostat.{ServerConfig, SocketPool}

  @spec start_link({pid(), ServerConfig.t(), pos_integer()}) :: {:ok, pid()}
  def start_link({server, %ServerConfig{} = config, id}) do
    Task.start_link(__MODULE__, :run, [server, config, id])
  end

  @spec run(pid(), ServerConfig.t(), pos_integer()) :: no_return()
  def run(server, %ServerConfig{} = config, id) do
    socket = server |> Heliostat.Server.socket_pool() |> SocketPool.socket_for(id)
    handler_supervisor = Heliostat.Server.handler_supervisor(server)

    if config.transport_module.connection_oriented?() do
      accept_loop(config, socket, handler_supervisor)
    else
      loop(config, socket, handler_supervisor)
    end
  end

  defp accept_loop(config, listen_socket, handler_supervisor) do
    case config.transport_module.accept(listen_socket) do
      {:ok, socket} ->
        start_connection(config, socket, handler_supervisor)

      # A closed listen socket crashes the receiver, and the supervisor restarts it
      {:error, :closed} ->
        exit(:closed)

      # A client that fails before it's accepted doesn't stop the others
      {:error, _reason} ->
        :ok
    end

    accept_loop(config, listen_socket, handler_supervisor)
  end

  # Starts a handler for a new client and makes it the owner of the client's
  # socket. The handler waits for :heliostat_ready before using the socket
  defp start_connection(config, socket, handler_supervisor) do
    transport = config.transport_module

    with {:ok, peer} <- transport.peername(socket),
         session = Heliostat.Socket.new(socket, transport, peer, config.session_timeout),
         # No registry: the client's own socket routes its data, not its address
         args = {config.handler_options, config.genserver_options, session, nil},
         {:ok, pid} <-
           DynamicSupervisor.start_child(handler_supervisor, {config.handler_module, args}) do
      case transport.controlling_process(socket, pid) do
        :ok ->
          send(pid, {:heliostat_ready, config.handshake_timeout})

        {:error, _reason} ->
          transport.close(socket)
          DynamicSupervisor.terminate_child(handler_supervisor, pid)
      end
    else
      # The client went away before we could start its session
      _error -> transport.close(socket)
    end
  end

  defp loop(config, socket, handler_supervisor) do
    case config.transport_module.recv(socket, 0, config.recv_timeout) do
      {:ok, {address, port, data}} ->
        dispatch(config, socket, handler_supervisor, {address, port}, data)

      {:error, :timeout} ->
        :ok

      {:error, :ealready} ->
        Process.sleep(@retry_delay)

      {:error, reason} ->
        exit(reason)
    end

    loop(config, socket, handler_supervisor)
  end

  # Sends the packet to the client's handler, starting one if it has no session
  defp dispatch(config, socket, handler_supervisor, peer, data) do
    with {:ok, pid} <- find_or_start_handler(config, socket, handler_supervisor, peer) do
      send(pid, {:heliostat_packet, data})
    end
  end

  defp find_or_start_handler(config, socket, handler_supervisor, peer) do
    case Registry.lookup(config.registry, peer) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        session =
          Heliostat.Socket.new(socket, config.transport_module, peer, config.session_timeout)

        args = {config.handler_options, config.genserver_options, session, config.registry}

        case DynamicSupervisor.start_child(handler_supervisor, {config.handler_module, args}) do
          {:ok, pid} -> {:ok, pid}
          # Another receiver started this client's session first
          {:error, {:already_started, pid}} -> {:ok, pid}
          # The packet is dropped, as UDP allows; the receiver keeps running
          {:error, _reason} -> :error
        end
    end
  end
end
