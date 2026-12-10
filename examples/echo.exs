# Run with `mix run examples/echo.exs`, then try it with `nc -u 127.0.0.1 1234`

defmodule Echo do
  @moduledoc """
  A sample Handler implementation of the Echo protocol

  https://en.wikipedia.org/wiki/Echo_Protocol
  """

  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_packet(data, session, state) do
    Heliostat.Session.send(session, data)
    {:continue, state}
  end
end

{:ok, _pid} = Heliostat.start_link(port: 1234, handler_module: Echo)

Process.sleep(:infinity)
