defmodule Heliostat.HandlerSupervisor do
  @moduledoc false
  # Runs one Handler per session, so observer and crash reports name it
  # rather than showing a generic DynamicSupervisor

  use DynamicSupervisor

  # Starts the supervisor, with no sessions yet:
  #   start_link([]) #=> {:ok, pid}
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts), do: DynamicSupervisor.start_link(__MODULE__, opts)

  # Each session is its own child; one crashing never touches the others:
  #   init([]) #=> {:ok, %{strategy: :one_for_one, ...}}
  @impl DynamicSupervisor
  def init(_opts), do: DynamicSupervisor.init(strategy: :one_for_one)
end
