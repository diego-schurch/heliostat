defmodule Heliostat.Acceptor do
  @moduledoc false
  # The :connection mode: accepts clients on the listen socket
  # and starts a handler for each. Several acceptors share one listen socket

  use Task, restart: :permanent

  alias Heliostat.{ServerConfig, SocketPool}

  @spec start_link({pid(), ServerConfig.t(), pos_integer()}) :: {:ok, pid()}
  def start_link({server, %ServerConfig{} = config, id}) do
    Task.start_link(__MODULE__, :run, [server, config, id])
  end

  @spec run(pid(), ServerConfig.t(), pos_integer()) :: no_return()
  def run(server, %ServerConfig{} = config, id) do
    listen_socket = server |> Heliostat.Server.socket_pool() |> SocketPool.socket_for(id)
    handler_supervisor = Heliostat.Server.handler_supervisor(server)

    loop(config, listen_socket, handler_supervisor)
  end

  defp loop(config, listen_socket, handler_supervisor) do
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

    loop(config, listen_socket, handler_supervisor)
  end

  # Starts the client's handler and hands it the socket
  defp start_connection(config, socket, handler_supervisor) do
    transport = config.transport_module

    with {:ok, peer} <- transport.peername(socket),
         session = Heliostat.Session.new(socket, transport, peer, config.session_timeout),
         # No session registry: the session owns its socket, so no routing is needed
         args = {config.handler_options, config.genserver_options, session, nil},
         {:ok, pid} <-
           DynamicSupervisor.start_child(handler_supervisor, {config.handler_module, args}) do
      case transport.controlling_process(socket, pid) do
        :ok ->
          send(pid, {:heliostat_ready, config.handshake_timeout})

        {:error, _reason} ->
          transport.close_socket(socket)
          DynamicSupervisor.terminate_child(handler_supervisor, pid)
      end
    else
      # The client left before its session started
      _error -> transport.close_socket(socket)
    end
  end
end
