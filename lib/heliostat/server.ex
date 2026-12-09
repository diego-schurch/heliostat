defmodule Heliostat.Server do
  @moduledoc false
  # The top supervisor of one server: socket pool, registry, handlers, receivers

  use Supervisor

  @spec start_link(Heliostat.ServerConfig.t()) :: Supervisor.on_start()
  def start_link(%Heliostat.ServerConfig{} = config) do
    Supervisor.start_link(__MODULE__, config)
  end

  @doc "Returns the pid of the server's `Heliostat.SocketPool`."
  @spec socket_pool(Supervisor.supervisor()) :: pid() | nil
  def socket_pool(server), do: child(server, Heliostat.SocketPool)

  @doc "Returns the pid of the `DynamicSupervisor` the server's handlers run under."
  @spec handler_supervisor(Supervisor.supervisor()) :: pid() | nil
  def handler_supervisor(server), do: child(server, :handler_supervisor)

  @doc "Returns the pid of the server's `Heliostat.ListenerPoolSupervisor`."
  @spec listener_pool(Supervisor.supervisor()) :: pid() | nil
  def listener_pool(server), do: child(server, Heliostat.ListenerPoolSupervisor)

  @impl Supervisor
  def init(%Heliostat.ServerConfig{} = config) do
    # Registry needs a unique atom name per server
    registry = :"Elixir.Heliostat.Registry.#{System.unique_integer([:positive])}"
    config = %{config | registry: registry}

    # rest_for_one: if the socket pool restarts, everything using its sockets does too
    children = [
      {Heliostat.SocketPool, config},
      {Registry, keys: :unique, name: registry},
      Supervisor.child_spec({DynamicSupervisor, strategy: :one_for_one},
        id: :handler_supervisor
      ),
      {Heliostat.ListenerPoolSupervisor, {self(), config}}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  # nil while the child is missing or restarting
  defp child(server, id) do
    case List.keyfind(Supervisor.which_children(server), id, 0) do
      {^id, pid, _type, _modules} when is_pid(pid) -> pid
      _ -> nil
    end
  end
end
