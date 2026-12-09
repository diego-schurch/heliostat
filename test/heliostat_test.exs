defmodule HeliostatTest do
  use ExUnit.Case, async: true

  test "local_info returns the port the OS picked" do
    server =
      start_supervised!(
        {Heliostat, port: 0, num_sockets: 2, handler_module: Heliostat.TestHandler}
      )

    assert {:ok, {{0, 0, 0, 0}, port}} = Heliostat.local_info(server)
    assert port > 0
  end

  test "local_info returns :error while the socket pool is down" do
    server =
      start_supervised!({Heliostat, port: 0, handler_module: Heliostat.TestHandler})

    :ok = Supervisor.terminate_child(server, Heliostat.SocketPool)

    assert Heliostat.local_info(server) == :error
  end
end
