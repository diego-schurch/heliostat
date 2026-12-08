defmodule Heliostat do
  @moduledoc """
  A UDP and DTLS server.

  Each client gets a session process running your `Heliostat.Handler`:

  ```elixir
  defmodule Echo do
    use Heliostat.Handler

    @impl Heliostat.Handler
    def handle_packet(data, socket, state) do
      Heliostat.Socket.send(socket, data)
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
  * `:transport_module` - `Heliostat.Transports.UDP` (default) or `Heliostat.Transports.DTLS`
  * `:transport_options` - passed to the transport's `open/2`
  * `:num_sockets` - UDP sockets on the port. Defaults to the number of schedulers
  * `:num_acceptors` - DTLS processes accepting clients. Defaults to `10`
  * `:recv_timeout` - ms each UDP `recv` waits before retrying. Defaults to `1_000`
  * `:handshake_timeout` - ms allowed for a DTLS handshake. Defaults to `15_000`
  * `:genserver_options` - passed to each handler's `GenServer.start_link/3`
  * `:supervisor_options` - not used yet
  """

  @typedoc "Options for `start_link/1`, described in the module docs."
  @type options :: [
          port: :inet.port_number(),
          handler_module: module(),
          handler_options: term(),
          session_timeout: timeout(),
          transport_module: transport_module(),
          transport_options: transport_options(),
          num_sockets: pos_integer(),
          num_acceptors: pos_integer(),
          recv_timeout: pos_integer(),
          handshake_timeout: timeout(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        ]

  @typedoc "A built-in transport."
  @type transport_module :: Heliostat.Transports.UDP | Heliostat.Transports.DTLS

  @typedoc "Options for a built-in transport."
  @type transport_options() ::
          Heliostat.Transports.UDP.options() | Heliostat.Transports.DTLS.options()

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

  @doc "Starts a server linked to the current process."
  @spec start_link(options()) :: Supervisor.on_start()
  def start_link(opts) do
    opts
    |> Heliostat.ServerConfig.new()
    |> Heliostat.Server.start_link()
  end
end
