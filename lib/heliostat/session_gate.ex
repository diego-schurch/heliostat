defmodule Heliostat.SessionGate do
  @moduledoc false
  # Decides whether new sessions can start. The status lives in the server's
  # Registry meta, so it resets to :running if the Registry restarts.
  # Receivers also feed existing sessions, so they keep running while
  # suspended and check open?/1 before starting a session.

  alias Heliostat.{Server, ServerConfig}

  @doc "The Registry meta a server starts with."
  @spec meta(ServerConfig.t()) :: keyword()
  def meta(%ServerConfig{}), do: [status: :running]

  @spec suspend(Heliostat.server()) :: :ok | :error
  def suspend(server), do: put_status(server, :suspended)

  @spec resume(Heliostat.server()) :: :ok | :error
  def resume(server), do: put_status(server, :running)

  @spec status(Heliostat.server()) :: {:ok, Heliostat.status()} | :error
  def status(server) do
    case Server.session_registry(server) do
      nil -> :error
      session_registry -> {:ok, get(session_registry, :status)}
    end
  end

  @doc "Returns whether new sessions can start, for the receivers."
  @spec open?(atom()) :: boolean()
  def open?(session_registry), do: get(session_registry, :status) == :running

  defp put_status(server, status) do
    case Server.session_registry(server) do
      nil -> :error
      session_registry -> Registry.put_meta(session_registry, :status, status)
    end
  end

  defp get(session_registry, key) do
    {:ok, value} = Registry.meta(session_registry, key)
    value
  end
end
