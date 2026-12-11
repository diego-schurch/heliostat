defmodule Heliostat.ListenerPoolSupervisorTest do
  use ExUnit.Case, async: true

  alias Heliostat.{Server, SocketPool}
  alias Heliostat.Transports.UDP

  defp start_server(opts) do
    defaults = [
      port: 0,
      handler_module: Heliostat.TestHandler,
      handler_options: [test_pid: self()]
    ]

    start_supervised!({Heliostat, Keyword.merge(defaults, opts)})
  end

  defp receivers(server) do
    server |> Server.listener_pool() |> Supervisor.which_children()
  end

  test "starts one receiver per socket" do
    server = start_server(num_sockets: 3)

    assert length(receivers(server)) == 3
  end

  test "starts one receiver for a Unix socket" do
    path = Path.join(System.tmp_dir!(), "heliostat_#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)

    server = start_server(num_sockets: 3, transport_options: [ifaddr: {:local, path}])

    assert length(receivers(server)) == 1
  end

  test "receivers read the packets sent to the server" do
    server = start_server(num_sockets: 1)
    {_ip, port} = server |> Server.socket_pool() |> SocketPool.local_info()
    {:ok, client} = UDP.open_socket(0, [])

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "hello")

    assert {:ok, {_, ^port, "1:hello"}} = UDP.recv(client, 0, 1000)
  end

  test "a crashed receiver is restarted and keeps reading from the same socket" do
    # A short recv timeout, so the killed receiver's pending recv expires quickly
    server = start_server(num_sockets: 1, recv_timeout: 100)
    pool = Server.socket_pool(server)
    {_ip, port} = SocketPool.local_info(pool)

    [{_, old, _, _}] = receivers(server)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    # The socket pool wasn't restarted, so the socket is the same one
    assert Server.socket_pool(server) == pool
    {:ok, client} = UDP.open_socket(0, [])

    # Wait for the killed receiver's pending recv to time out
    Process.sleep(200)
    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "again")

    assert {:ok, {_, ^port, "1:again"}} = UDP.recv(client, 0, 1000)
    [{_, new, _, _}] = receivers(server)
    assert new != old
  end
end
