defmodule Heliostat.ListenerPoolSupervisor do
  @moduledoc false
  # Starts the server's listeners and restarts any that crash: num_acceptors
  # Acceptors for a :connection transport, else a Receiver per socket

  use Supervisor

  alias Heliostat.{Acceptor, Receiver, ServerConfig}

  @spec start_link({pid(), ServerConfig.t()}) :: Supervisor.on_start()
  def start_link({server, %ServerConfig{} = config}) do
    Supervisor.start_link(__MODULE__, {server, config})
  end

  @impl Supervisor
  def init({server, %ServerConfig{} = config}) do
    module =
      case config.transport_module.mode() do
        :connection -> Acceptor
        mode when mode in [:datagram, :multiplexed] -> Receiver
      end

    children =
      for id <- 1..ServerConfig.num_listener_processes(config) do
        Supervisor.child_spec({module, {server, config, id}}, id: {module, id})
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
