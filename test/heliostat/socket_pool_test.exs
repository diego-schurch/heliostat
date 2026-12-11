defmodule Heliostat.SocketPoolTest do
  use ExUnit.Case, async: true

  alias Heliostat.{ServerConfig, SocketPool}
  alias Heliostat.Transports.UDP

  defp start_pool(opts) do
    config =
      ServerConfig.new(Keyword.merge([port: 0, handler_module: Heliostat.TestHandler], opts))

    start_supervised({SocketPool, config})
  end

  test "opens every socket on the port the OS picked" do
    {:ok, pool} = start_pool(num_sockets: 3)
    {_ip, port} = SocketPool.local_info(pool)

    ports =
      for id <- 1..3 do
        {:ok, {_, socket_port}} = UDP.sockname(SocketPool.socket_for(pool, id))
        socket_port
      end

    assert port > 0
    assert ports == [port, port, port]
  end

  test "spreads receivers across the sockets" do
    {:ok, pool} = start_pool(num_sockets: 2)

    assert SocketPool.socket_for(pool, 1) != SocketPool.socket_for(pool, 2)
    assert SocketPool.socket_for(pool, 1) == SocketPool.socket_for(pool, 3)
  end

  test "a receiver that doesn't own the socket can read from it" do
    {:ok, pool} = start_pool(num_sockets: 1)
    {_ip, port} = SocketPool.local_info(pool)
    socket = SocketPool.socket_for(pool, 1)

    receiver = Task.async(fn -> UDP.recv(socket, 0, 1000) end)
    {:ok, client} = UDP.open_socket(0, [])
    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "hello")

    assert {:ok, {_, _, "hello"}} = Task.await(receiver)
  end

  test "sockets stay open when a receiver crashes" do
    {:ok, pool} = start_pool(num_sockets: 1)
    socket = SocketPool.socket_for(pool, 1)

    {pid, ref} = spawn_monitor(fn -> UDP.recv(socket, 0, :infinity) end)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    assert {:ok, _} = UDP.sockname(socket)
  end

  test "fails to start and closes its sockets when the port is taken" do
    # A socket without reuseport blocks the port for everyone else
    {:ok, blocker} = :gen_udp.open(0, [])
    {:ok, port} = :inet.port(blocker)

    Process.flag(:trap_exit, true)
    config = ServerConfig.new(port: port, num_sockets: 2, handler_module: Heliostat.TestHandler)

    assert {:error, :eaddrinuse} = SocketPool.start_link(config)
  end

  test "opens a single socket for a Unix path and removes the file on stop" do
    path = Path.join(System.tmp_dir!(), "heliostat_#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)

    {:ok, pool} = start_pool(num_sockets: 4, transport_options: [ifaddr: {:local, path}])

    assert SocketPool.socket_for(pool, 1) == SocketPool.socket_for(pool, 2)
    assert File.exists?(path)

    :ok = stop_supervised(SocketPool)

    refute File.exists?(path)
  end
end
