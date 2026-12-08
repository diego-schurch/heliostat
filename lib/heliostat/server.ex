defmodule Heliostat.Server do
  use Supervisor

  @impl Supervisor
  def init(_config) do
    children = []

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @spec start_link(Heliostat.ServerConfig.t()) :: Supervisor.on_start()
  def start_link(%Heliostat.ServerConfig{} = server_config) do
    Supervisor.start_link(__MODULE__, server_config)
  end
end
