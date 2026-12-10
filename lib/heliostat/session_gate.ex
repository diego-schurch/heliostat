defmodule Heliostat.SessionGate do
  @moduledoc false
  # Decides whether new sessions can start. The status lives in the server's
  # Registry meta, so it resets to :running if the Registry restarts.
  #
  # How it closes depends on the transport's mode:
  #   :datagram, :multiplexed - receivers also feed existing sessions, so they
  #     keep running and check open?/1 before starting a session
  #   :connection - sessions own their sockets, so the acceptors are stopped

  alias Heliostat.{ListenerPoolSupervisor, Server, ServerConfig}

  @doc "The Registry meta a server starts with."
  @spec meta(ServerConfig.t()) :: keyword()
  def meta(%ServerConfig{} = config) do
    [status: :running, mode: config.transport_module.mode()]
  end

  @spec suspend(Heliostat.server()) :: :ok | :error
  def suspend(server) do
    case Server.registry(server) do
      nil ->
        :error

      registry ->
        put_status(registry, :suspended)

        if mode(registry) == :connection do
          _ = Supervisor.terminate_child(server, ListenerPoolSupervisor)
        end

        :ok
    end
  end

  @spec resume(Heliostat.server()) :: :ok | :error
  def resume(server) do
    with registry when registry != nil <- Server.registry(server),
         :ok <- restart_listeners(server, mode(registry)) do
      put_status(registry, :running)
    else
      _error -> :error
    end
  end

  @spec status(Heliostat.server()) :: {:ok, Heliostat.status()} | :error
  def status(server) do
    case Server.registry(server) do
      nil -> :error
      registry -> {:ok, get(registry, :status)}
    end
  end

  @doc "Returns whether new sessions can start, for the receivers."
  @spec open?(atom()) :: boolean()
  def open?(registry), do: get(registry, :status) == :running

  # The acceptors were stopped by suspend/1
  defp restart_listeners(server, :connection) do
    case Supervisor.restart_child(server, ListenerPoolSupervisor) do
      {:ok, _pid} -> :ok
      {:error, :running} -> :ok
      {:error, _reason} -> :error
    end
  end

  defp restart_listeners(_server, _mode), do: :ok

  defp mode(registry), do: get(registry, :mode)

  defp put_status(registry, status), do: Registry.put_meta(registry, :status, status)

  defp get(registry, key) do
    {:ok, value} = Registry.meta(registry, key)
    value
  end
end
