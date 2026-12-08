defmodule Heliostat.ServerConfig do
  @type t :: %__MODULE__{
          port: :inet.port_number(),
          genserver_options: GenServer.options(),
          supervisor_options: [Supervisor.option()]
        }

  defstruct port: 4000, genserver_options: [], supervisor_options: []

  @spec new(Heliostat.options()) :: t()
  def new(opts) do
    struct!(__MODULE__, opts)
  end
end
