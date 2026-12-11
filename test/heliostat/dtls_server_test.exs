defmodule Heliostat.DTLSServerTest do
  use ExUnit.Case, async: true

  alias Heliostat.{Server, ServerConfig, SocketPool}
  alias Heliostat.Transports.DTLS

  @client_options [protocol: :dtls, mode: :binary, active: false, verify: :verify_none]

  defp start_server(opts \\ []) do
    opts =
      Keyword.merge(
        [
          port: 0,
          transport_module: DTLS,
          transport_options: Heliostat.TestCerts.server_options(),
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()],
          num_acceptors: 2
        ],
        opts
      )

    server = start_supervised!(Supervisor.child_spec({Heliostat, opts}, id: :server))
    {_ip, port} = server |> Server.socket_pool() |> SocketPool.local_info()
    {server, port}
  end

  defp connect(port, options \\ @client_options) do
    :ssl.connect({127, 0, 0, 1}, port, options, 5_000)
  end

  defp request(client, data) do
    :ok = :ssl.send(client, data)
    {:ok, reply} = :ssl.recv(client, 0, 1_000)
    reply
  end

  defp receivers(server) do
    server |> Server.listener_pool() |> Supervisor.which_children()
  end

  test "opens one listen socket and starts num_acceptors receivers" do
    config = ServerConfig.new(transport_module: DTLS, num_sockets: 4, handler_module: Echo)
    assert ServerConfig.sockets_to_open(config) == 1

    {server, _port} = start_server(num_sockets: 4, num_acceptors: 3)

    assert length(receivers(server)) == 3
  end

  test "keeps state between packets from the same client" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)

    assert request(client, "a") == "1:a"
    assert request(client, "b") == "2:b"
    assert_received {:handler, _, {:session, {{127, 0, 0, 1}, _}}}
  end

  test "gives each client its own session" do
    {server, port} = start_server()
    {:ok, alice} = connect(port)
    {:ok, bob} = connect(port)

    assert request(alice, "a") == "1:a"
    assert request(bob, "b") == "1:b"

    count = server |> Server.handler_supervisor() |> DynamicSupervisor.count_children()
    assert count.active == 2
  end

  test "handlers can push messages to their client" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"
    assert_received {:handler, pid, {:session, _}}

    send(pid, {:push, "pushed"})

    assert {:ok, "pushed"} = :ssl.recv(client, 0, 1_000)
  end

  test "calls handle_close when the client closes the connection" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    :ok = :ssl.close(client)

    assert_receive {:handler, _, :close}
  end

  test "returning {:close, state} closes the client's connection" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)

    :ok = :ssl.send(client, "close")

    assert_receive {:handler, _, :close}
    assert {:error, :closed} = :ssl.recv(client, 0, 1_000)
  end

  test "closes an idle connection" do
    {_server, port} = start_server(session_timeout: 50)
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    assert_receive {:handler, pid, :timeout}, 500
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert {:error, :closed} = :ssl.recv(client, 0, 1_000)
  end

  test "calls handle_error when the handshake fails" do
    {_server, port} = start_server()

    # The server options' cacerts are the client chain's root, which didn't sign
    # the server's certificate. So the client rejects it and the handshake fails
    wrong_ca = Heliostat.TestCerts.server_options()[:cacerts]
    options = Keyword.merge(@client_options, verify: :verify_peer, cacerts: wrong_ca)

    capture = fn ->
      {:error, _} = connect(port, options)
      assert_receive {:handler, _, {:error, {:handshake, _}}}, 2_000
    end

    ExUnit.CaptureLog.capture_log(capture)
  end

  test "calls handle_shutdown when the server stops" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    :ok = stop_supervised(:server)

    assert_received {:handler, _, :shutdown}
  end

  test "a crashed acceptor is restarted and accepts new clients" do
    {server, port} = start_server(num_acceptors: 1)
    [{_, old, _, _}] = receivers(server)
    ref = Process.monitor(old)

    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"
  end
end
