defmodule Heliostat.ListenerPoolSupervisor do
  @moduledoc false
  # Starts a Receiver per socket and restarts any that crash

  use Supervisor

  alias Heliostat.{Receiver, ServerConfig}

  @spec start_link({pid(), ServerConfig.t()}) :: Supervisor.on_start()
  def start_link({server, %ServerConfig{} = config}) do
    Supervisor.start_link(__MODULE__, {server, config})
  end

  # One receiver per socket, each with a unique id:
  #   num_sockets: 3 -> {Receiver, 1}, {Receiver, 2}, {Receiver, 3}
  @impl Supervisor
  def init({server, %ServerConfig{} = config}) do
    children =
      for id <- 1..ServerConfig.sockets_to_open(config) do
        Supervisor.child_spec({Receiver, {server, config, id}}, id: {Receiver, id})
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
