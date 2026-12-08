defmodule Heliostat.Receiver do
  @moduledoc false
  # Loops on a pool socket: recv for UDP (one per socket), accept for DTLS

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

      # Crash, so the supervisor restarts us
      {:error, :closed} ->
        exit(:closed)

      # One failed client doesn't stop the others
      {:error, _reason} ->
        :ok
    end

    accept_loop(config, listen_socket, handler_supervisor)
  end

  # Starts the client's handler and hands it the socket
  defp start_connection(config, socket, handler_supervisor) do
    transport = config.transport_module

    with {:ok, peer} <- transport.peername(socket),
         session = Heliostat.Socket.new(socket, transport, peer, config.session_timeout),
         # No registry: DTLS routes by socket, not address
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
      # The client left before its session started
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

  # Sends the packet to the client's handler, starting one if needed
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
          # Another receiver won the race
          {:error, {:already_started, pid}} -> {:ok, pid}
          # Drop the packet, as UDP allows
          {:error, _reason} -> :error
        end
    end
  end
end
