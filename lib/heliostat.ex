defmodule Heliostat do
  @type options :: [
          port: :inet.port_number(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        ]

  @spec child_spec(options()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, make_ref()},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor,
      restart: :permanent
    }
  end

  @spec start_link(options()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    opts
    |> Heliostat.ServerConfig.new()
    |> Heliostat.Server.start_link()
  end
end
