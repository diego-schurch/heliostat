defmodule Heliostat.Server do
  use Supervisor

  @spec start_link(Heliostat.ServerConfig.t()) :: Supervisor.on_start()
  def start_link(%Heliostat.ServerConfig{} = config) do
    Supervisor.start_link(__MODULE__, config)
  end

  @doc "Returns the pid of the server's `Heliostat.SocketPool`."
  @spec socket_pool(Supervisor.supervisor()) :: pid()
  def socket_pool(server), do: child(server, Heliostat.SocketPool)

  @doc "Returns the pid of the `DynamicSupervisor` the server's handlers run under."
  @spec handler_supervisor(Supervisor.supervisor()) :: pid()
  def handler_supervisor(server), do: child(server, :handler_supervisor)

  @doc "Returns the pid of the server's `Heliostat.ReceiverPoolSupervisor`."
  @spec receiver_pool(Supervisor.supervisor()) :: pid()
  def receiver_pool(server), do: child(server, Heliostat.ReceiverPoolSupervisor)

  @impl Supervisor
  def init(%Heliostat.ServerConfig{} = config) do
    # Registry needs an atom name, unique to each running server
    registry = :"Elixir.Heliostat.Registry.#{System.unique_integer([:positive])}"
    config = %{config | registry: registry}

    # rest_for_one: if a child restarts, every child after it restarts too. So if
    # the socket pool restarts, the handlers holding its old sockets restart with it
    children = [
      {Heliostat.SocketPool, config},
      {Registry, keys: :unique, name: registry},
      Supervisor.child_spec({DynamicSupervisor, strategy: :one_for_one},
        id: :handler_supervisor
      ),
      {Heliostat.ReceiverPoolSupervisor, {self(), config}}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp child(server, id) do
    {^id, pid, _type, _modules} = List.keyfind(Supervisor.which_children(server), id, 0)
    pid
  end
end
