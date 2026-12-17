defmodule Heliostat.Transports.UDPTest do
  use ExUnit.Case, async: true

  alias Heliostat.Transports.UDP

  test "sends and receives a datagram over IP" do
    {:ok, server} = UDP.open_socket(0, [])
    {:ok, client} = UDP.open_socket(0, [])
    {:ok, {_, server_port}} = UDP.sockname(server)

    :ok = UDP.send(client, {{127, 0, 0, 1}, server_port}, "hello")

    {:ok, {{127, 0, 0, 1}, _client_port, "hello"}} = UDP.recv(server, 0, 1000)
  end

  test "a pool of sockets can share one port" do
    {:ok, first} = UDP.open_socket(0, [])
    {:ok, {_, port}} = UDP.sockname(first)

    assert {:ok, _second} = UDP.open_socket(port, [])
  end

  test "is not secure" do
    refute UDP.secure?()
  end

  test "routes each packet to a session keyed by the sender's address" do
    peer = {{127, 0, 0, 1}, 5000}

    assert UDP.route("hello", peer, nil) == {:session, peer}
  end

  test "has no session protocol" do
    refute Heliostat.Transport.session_protocol?(UDP)
  end

  test "required options override user options" do
    {:ok, socket} = UDP.open_socket(0, mode: :list)

    assert {:ok, [mode: :binary]} = UDP.getopts(socket, [:mode])
  end

  # Unix socket paths are limited to ~104 bytes, so avoid ExUnit's long :tmp_dir
  test "sends and receives over Unix sockets" do
    id = System.unique_integer([:positive])
    server_path = Path.join(System.tmp_dir!(), "heliostat_server_#{id}.sock")
    client_path = Path.join(System.tmp_dir!(), "heliostat_client_#{id}.sock")
    on_exit(fn -> Enum.each([server_path, client_path], &File.rm/1) end)

    {:ok, server} = UDP.open_socket(0, ifaddr: {:local, server_path})
    {:ok, client} = UDP.open_socket(0, ifaddr: {:local, client_path})

    assert {:ok, {{:local, _}, 0}} = UDP.sockname(server)

    :ok = UDP.send(client, {{:local, server_path}, 0}, "hello")

    assert {:ok, {{:local, _}, 0, "hello"}} = UDP.recv(server, 0, 1000)
  end

  # Heliostat's default port is 4000, and OTP refuses any port but 0 for a
  # Unix socket, so a server given a path and no :port must still start
  test "a Unix socket ignores the port" do
    path =
      Path.join(System.tmp_dir!(), "heliostat_port_#{System.unique_integer([:positive])}.sock")

    on_exit(fn -> File.rm(path) end)

    assert {:ok, socket} = UDP.open_socket(4000, ifaddr: {:local, path})
    assert {:ok, {{:local, _}, 0}} = UDP.sockname(socket)
  end

  test "a server on a Unix socket starts with the default port" do
    path =
      Path.join(System.tmp_dir!(), "heliostat_default_#{System.unique_integer([:positive])}.sock")

    on_exit(fn -> File.rm(path) end)

    start_supervised!(
      {Heliostat,
       handler_module: Heliostat.TestHandler, transport_options: [ifaddr: {:local, path}]}
    )

    assert File.exists?(path)
  end

  test "receives large datagrams whole" do
    {:ok, server} = UDP.open_socket(0, [])
    {:ok, {_, port}} = UDP.sockname(server)
    # macOS limits outgoing datagrams to 9216 bytes unless sndbuf is raised
    {:ok, client} = UDP.open_socket(0, sndbuf: 65_535)
    data = :binary.copy("a", 20_000)

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, data)

    assert {:ok, {_, _, ^data}} = UDP.recv(server, 0, 1000)
  end

  test "close_socket removes the Unix socket file and the path can be reused" do
    path = Path.join(System.tmp_dir!(), "heliostat_#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)

    {:ok, socket} = UDP.open_socket(0, ifaddr: {:local, path})
    :ok = UDP.close_socket(socket)

    refute File.exists?(path)
    assert {:ok, _} = UDP.open_socket(0, ifaddr: {:local, path})
  end

  test "open_socket replaces a stale Unix socket file" do
    path = Path.join(System.tmp_dir!(), "heliostat_#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)

    # Simulate a crash: the socket's owner dies without calling close_socket
    task = Task.async(fn -> UDP.open_socket(0, ifaddr: {:local, path}) end)
    {:ok, _} = Task.await(task)
    assert File.exists?(path)

    assert {:ok, _} = UDP.open_socket(0, ifaddr: {:local, path})
  end

  test "open_socket never removes a regular file" do
    path = Path.join(System.tmp_dir!(), "heliostat_#{System.unique_integer([:positive])}.txt")
    File.write!(path, "keep me")
    on_exit(fn -> File.rm(path) end)

    assert {:error, _} = UDP.open_socket(0, ifaddr: {:local, path})
    assert File.read!(path) == "keep me"
  end

  test "setopts rejects changing a required option" do
    {:ok, socket} = UDP.open_socket(0, [])

    assert {:error, :einval} = UDP.setopts(socket, mode: :list)
    assert {:error, :einval} = UDP.setopts(socket, [:list])
    assert :ok = UDP.setopts(socket, active: 10)
    assert {:ok, [mode: :binary, active: 10]} = UDP.getopts(socket, [:mode, :active])
  end
end
