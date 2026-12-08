defmodule Heliostat.ReceiverPoolSupervisor do
  @moduledoc """
  Starts the server's `Heliostat.Receiver`s (see `Heliostat.ServerConfig.num_receivers/1`),
  and restarts any receiver that crashes.
  """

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
