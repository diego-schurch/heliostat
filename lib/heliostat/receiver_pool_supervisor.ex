defmodule Heliostat.ReceiverPoolSupervisor do
  @moduledoc false
  # Starts the server's receivers and restarts any that crash

  use Supervisor

  alias Heliostat.{Receiver, ServerConfig}

  @spec start_link({pid(), ServerConfig.t()}) :: Supervisor.on_start()
  def start_link({server, %ServerConfig{} = config}) do
    Supervisor.start_link(__MODULE__, {server, config})
  end

  @impl Supervisor
  def init({server, %ServerConfig{} = config}) do
    children =
      for id <- 1..ServerConfig.num_receivers(config) do
        Supervisor.child_spec({Receiver, {server, config, id}}, id: {Receiver, id})
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
