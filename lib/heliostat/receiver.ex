defmodule Heliostat.Receiver do
  @moduledoc false
  # Shared-socket transports (the :datagram and :multiplexed modes): reads
  # packets from one socket and sends each to the session the transport's
  # route/2 names. One receiver per socket, since a second concurrent recv
  # gets :ealready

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

    loop(config, socket, handler_supervisor)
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

  # Asks the transport which session the packet belongs to, then delivers it
  defp dispatch(config, socket, handler_supervisor, peer, data) do
    case config.transport_module.route(data, peer) do
      {:existing, key} ->
        with {:ok, pid} <- find_handler(config, key) do
          send(pid, {:heliostat_packet, data})
        end

      {:session, key} ->
        with {:ok, pid} <- find_or_start_handler(config, socket, handler_supervisor, peer, key) do
          send(pid, {:heliostat_packet, data})
        end

      {:reply, reply} ->
        # Best effort, like any datagram
        _ = config.transport_module.send(socket, peer, reply)

      :drop ->
        :ok
    end
  end

  # A packet for a session that has ended is dropped, as datagrams allow
  defp find_handler(config, key) do
    case Registry.lookup(config.session_registry, key) do
      [{pid, _}] -> {:ok, pid}
      [] -> :error
    end
  end

  defp find_or_start_handler(config, socket, handler_supervisor, peer, key) do
    with :error <- find_handler(config, key),
         # Suspended: drop packets that would start a session
         true <- Heliostat.SessionGate.open?(config.session_registry) do
      start_handler(config, socket, handler_supervisor, peer, key)
    else
      {:ok, pid} -> {:ok, pid}
      _error -> :error
    end
  end

  defp start_handler(config, socket, handler_supervisor, peer, key) do
    session = Heliostat.Session.new(socket, config.transport_module, peer, config.session_timeout)

    args =
      {config.handler_options, config.genserver_options, session, {config.session_registry, key}}

    case DynamicSupervisor.start_child(handler_supervisor, {config.handler_module, args}) do
      {:ok, pid} -> {:ok, pid}
      # Another receiver won the race
      {:error, {:already_started, pid}} -> {:ok, pid}
      # Drop the packet, as datagrams allow
      {:error, _reason} -> :error
    end
  end
end
