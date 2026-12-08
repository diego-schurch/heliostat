defmodule Heliostat.Listener do
  use GenServer, restart: :transient

  @impl GenServer
  @spec init(Heliostat.ServerConfig.t())
  def init(%Heliostat.ServerConfig{} = server_config) do
  end

  defp start_listen_socket(%Heliostat.ServerConfig{} = server_config) do
    :gen_udp.open(server_config.port)
  end
end
