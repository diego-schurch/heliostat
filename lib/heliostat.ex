defmodule Heliostat do
  @moduledoc """
  A datagram server.

  Each client gets a session process running your `Heliostat.Handler`:

  ```elixir
  defmodule Echo do
    use Heliostat.Handler

    @impl Heliostat.Handler
    def handle_packet(data, session, state) do
      Heliostat.Session.send(session, data)
      {:continue, state}
    end
  end

  {:ok, _pid} = Heliostat.start_link(port: 1234, handler_module: Echo)
  ```

  ## Options

  * `:handler_module` (required) - the `Heliostat.Handler` for each session
  * `:handler_options` - initial handler state. Defaults to `[]`
  * `:port` - defaults to `4000`; `0` lets the OS pick one
  * `:session_timeout` - idle ms before a session ends. Defaults to `60_000`
  * `:transport_module` - `Heliostat.Transports.UDP` (default),
    `Heliostat.Transports.DTLS` (with the optional `he_dtls` dependency), or
    any module implementing `Heliostat.Transport`
  * `:transport_options` - passed to the transport's `init/1` and `open_socket/2`
  * `:num_sockets` - sockets sharing the port, each with its own receiver. Defaults
    to the number of schedulers
  * `:max_new_sessions_per_ip` - sessions an IP address may start per second, on
    each socket; packets over it are dropped. Defaults to `:infinity`. Worth
    setting when sessions start with a handshake, since each one costs the
    server work (with DTLS, only once the client has returned a cookie)
  * `:recv_timeout` - ms each `recv` waits before retrying. Defaults to `1_000`
  * `:handshake_timeout` - ms allowed for a session protocol's handshake, such as
    DTLS. Defaults to `15_000`
  * `:genserver_options` - passed to each handler's `GenServer.start_link/3`
  * `:supervisor_options` - not used yet
  """

  alias Heliostat.{Server, ServerConfig, SessionGate, SocketPool}

  @typedoc "Options for `start_link/1`, described in the module docs."
  @type options :: [
          port: :inet.port_number(),
          handler_module: module(),
          handler_options: term(),
          session_timeout: timeout(),
          transport_module: transport_module(),
          transport_options: transport_options(),
          num_sockets: pos_integer(),
          max_new_sessions_per_ip: pos_integer() | :infinity,
          recv_timeout: pos_integer(),
          handshake_timeout: timeout(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        ]

  @typedoc "A running server, as returned by `start_link/1`."
  @type server :: Supervisor.supervisor()

  @typedoc "Whether a server accepts new sessions."
  @type status :: :running | :suspended

  @typedoc "A summary of a server, from `info/1`."
  @type info :: %{
          status: status(),
          local_info: Heliostat.Transport.socket_info(),
          sessions: non_neg_integer()
        }

  @typedoc "A module implementing `Heliostat.Transport`."
  @type transport_module :: module()

  @typedoc "Options for the transport's `init/1` and `open_socket/2`."
  @type transport_options() :: Heliostat.Transport.socket_options()

  # Starting and stopping

  @doc """
  Returns a child spec, so a server can be started under your supervisor.

  ```elixir
  children = [{Heliostat, port: 1234, handler_module: Echo}]
  ```
  """
  @spec child_spec(options()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, make_ref()},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor,
      restart: :permanent
    }
  end

  @doc """
  Starts a server linked to the current process. Returns `{:error, reason}`
  when the transport's `init/1` fails, such as on a missing certificate.

  ```elixir
  {:ok, server} = Heliostat.start_link(port: 1234, handler_module: Echo)
  ```
  """
  @spec start_link(options()) :: Supervisor.on_start()
  def start_link(opts) do
    with {:ok, config} <- opts |> ServerConfig.new() |> ServerConfig.init_transport() do
      Server.start_link(config)
    end
  end

  @doc """
  Stops the server, waiting up to `timeout` ms. Sessions get
  `c:Heliostat.Handler.handle_shutdown/2`.

  ```elixir
  :ok = Heliostat.stop(server)
  :ok = Heliostat.stop(server, 30_000)
  ```
  """
  @spec stop(server(), timeout()) :: :ok
  def stop(server, timeout \\ 15_000), do: Supervisor.stop(server, :normal, timeout)

  # Suspending: new sessions are blocked, existing ones keep running

  @doc """
  Stops accepting new sessions; existing ones keep running. Packets that would
  start a session are dropped until `resume/1`.

  ```elixir
  :ok = Heliostat.suspend(server)
  ```
  """
  @spec suspend(server()) :: :ok | :error
  defdelegate suspend(server), to: SessionGate

  @doc """
  Accepts new sessions again after `suspend/1`.

  ```elixir
  :ok = Heliostat.resume(server)
  ```
  """
  @spec resume(server()) :: :ok | :error
  defdelegate resume(server), to: SessionGate

  @doc """
  Returns whether the server accepts new sessions.

  ```elixir
  {:ok, :running} = Heliostat.status(server)
  ```
  """
  @spec status(server()) :: {:ok, status()} | :error
  defdelegate status(server), to: SessionGate

  # Inspecting

  @doc """
  Returns the address and port the server listens on. Useful with `port: 0`.

  ```elixir
  {:ok, {{0, 0, 0, 0}, 54321}} = Heliostat.local_info(server)
  ```
  """
  @spec local_info(server()) :: {:ok, Heliostat.Transport.socket_info()} | :error
  def local_info(server) do
    case Server.socket_pool(server) do
      nil -> :error
      pool -> {:ok, SocketPool.local_info(pool)}
    end
  end

  @doc """
  Returns the pids of the server's sessions.

  ```elixir
  {:ok, [#PID<0.200.0>, #PID<0.201.0>]} = Heliostat.session_pids(server)
  ```
  """
  @spec session_pids(server()) :: {:ok, [pid()]} | :error
  def session_pids(server) do
    case Server.handler_supervisor(server) do
      nil ->
        :error

      supervisor ->
        children = DynamicSupervisor.which_children(supervisor)
        {:ok, for({_id, pid, _type, _modules} <- children, is_pid(pid), do: pid)}
    end
  end

  @doc """
  Returns the server's status, local address and number of sessions.

  ```elixir
  {:ok, %{status: :running, local_info: {{0, 0, 0, 0}, 1234}, sessions: 2}} =
    Heliostat.info(server)
  ```
  """
  @spec info(server()) :: {:ok, info()} | :error
  def info(server) do
    with {:ok, status} <- status(server),
         {:ok, local_info} <- local_info(server),
         supervisor when supervisor != nil <- Server.handler_supervisor(server) do
      %{active: sessions} = DynamicSupervisor.count_children(supervisor)
      {:ok, %{status: status, local_info: local_info, sessions: sessions}}
    else
      _error -> :error
    end
  end
end
