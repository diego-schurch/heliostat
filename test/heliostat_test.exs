defmodule HeliostatTest do
  use ExUnit.Case, async: true

  test "starts a server with its socket pool" do
    server =
      start_supervised!(
        {Heliostat, port: 0, num_sockets: 2, handler_module: Heliostat.TestHandler}
      )

    pool = Heliostat.Server.socket_pool(server)
    assert {_ip, port} = Heliostat.SocketPool.local_info(pool)
    assert port > 0
  end
end
