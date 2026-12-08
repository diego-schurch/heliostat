defmodule Heliostat.Receiver do
  @moduledoc false
  # Connectionless transports (UDP): reads packets from one socket and sends
  # each to its client's handler. One receiver per socket, since a second
  # concurrent recv gets :ealready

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
