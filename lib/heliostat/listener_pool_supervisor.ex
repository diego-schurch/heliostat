defmodule Heliostat.ListenerPoolSupervisor do
  @moduledoc false
  # Starts the server's listeners and restarts any that crash: a Receiver per
  # UDP socket, or num_acceptors Acceptors for DTLS

  use Supervisor

  alias Heliostat.{Acceptor, Receiver, ServerConfig}

  @spec start_link({pid(), ServerConfig.t()}) :: Supervisor.on_start()
  def start_link({server, %ServerConfig{} = config}) do
    Supervisor.start_link(__MODULE__, {server, config})
  end

  @impl Supervisor
  def init({server, %ServerConfig{} = config}) do
    module = if config.transport_module.connection_oriented?(), do: Acceptor, else: Receiver

    children =
      for id <- 1..ServerConfig.num_listeners(config) do
        Supervisor.child_spec({module, {server, config, id}}, id: {module, id})
      end

    Supervisor.init(children, strategy: :one_for_one)
  end
end
