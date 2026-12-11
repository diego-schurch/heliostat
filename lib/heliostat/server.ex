defmodule Heliostat.Server do
  @moduledoc false
  # The top supervisor of one server: socket pool, session registry, handlers, receivers

  use Supervisor

  @spec start_link(Heliostat.ServerConfig.t()) :: Supervisor.on_start()
  def start_link(%Heliostat.ServerConfig{} = config) do
    Supervisor.start_link(__MODULE__, config)
  end

  # Child lookups return nil while that child is down or restarting:
  #   socket_pool(server) #=> #PID<0.180.0> | nil

  @doc "Returns the pid of the server's `Heliostat.SocketPool`."
  @spec socket_pool(Supervisor.supervisor()) :: pid() | nil
  def socket_pool(server), do: child(server, Heliostat.SocketPool)

  @doc "Returns the pid of the `DynamicSupervisor` the server's handlers run under."
  @spec handler_supervisor(Supervisor.supervisor()) :: pid() | nil
  def handler_supervisor(server), do: child(server, :handler_supervisor)

  @doc "Returns the pid of the server's `Heliostat.ListenerPoolSupervisor`."
  @spec listener_pool(Supervisor.supervisor()) :: pid() | nil
  def listener_pool(server), do: child(server, Heliostat.ListenerPoolSupervisor)

  # The name is in the child id, so it can be read without asking the Registry:
  #   session_registry(server) #=> :"Elixir.Heliostat.SessionRegistry.42"
  @doc "Returns the name of the server's session registry."
  @spec session_registry(Supervisor.supervisor()) :: atom() | nil
  def session_registry(server) do
    Enum.find_value(Supervisor.which_children(server), fn
      {{:session_registry, name}, pid, _type, _modules} when is_pid(pid) -> name
      _child -> nil
    end)
  end

  @impl Supervisor
  def init(%Heliostat.ServerConfig{} = config) do
    # A Registry needs a unique atom name, so one per server
    session_registry = :"Elixir.Heliostat.SessionRegistry.#{System.unique_integer([:positive])}"
    config = %{config | session_registry: session_registry}

    # rest_for_one: if the socket pool restarts, everything using its sockets does too
    children = [
      {Heliostat.SocketPool, config},
      Supervisor.child_spec(
        {Registry,
         keys: :unique, name: session_registry, meta: Heliostat.SessionGate.meta(config)},
        id: {:session_registry, session_registry}
      ),
      Supervisor.child_spec({DynamicSupervisor, strategy: :one_for_one},
        id: :handler_supervisor
      ),
      {Heliostat.ListenerPoolSupervisor, {self(), config}}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  # Finds a child's pid by id; nil while the child is missing or restarting:
  #   child(server, Heliostat.SocketPool) #=> #PID<0.180.0>
  defp child(server, id) do
    case List.keyfind(Supervisor.which_children(server), id, 0) do
      {^id, pid, _type, _modules} when is_pid(pid) -> pid
      _ -> nil
    end
  end
end
