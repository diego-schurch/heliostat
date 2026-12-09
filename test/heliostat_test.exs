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

  describe "UDP" do
    setup do
      server =
        start_supervised!(
          {Heliostat,
           port: 0, handler_module: Heliostat.TestHandler, handler_options: [test_pid: self()]}
        )

      {:ok, {_ip, port}} = Heliostat.local_info(server)
      %{server: server, port: port}
    end

    test "suspend keeps existing sessions and drops new ones", %{server: server, port: port} do
      alice = udp_client()
      assert udp_request(alice, port, "a") == {:ok, "1:a"}

      assert Heliostat.suspend(server) == :ok
      assert Heliostat.status(server) == {:ok, :suspended}

      assert udp_request(alice, port, "b") == {:ok, "2:b"}
      bob = udp_client()
      assert udp_request(bob, port, "a") == {:error, :timeout}

      assert Heliostat.resume(server) == :ok
      assert Heliostat.status(server) == {:ok, :running}
      assert udp_request(bob, port, "a") == {:ok, "1:a"}
    end

    test "session_pids and info list the sessions", %{server: server, port: port} do
      assert {:ok, %{status: :running, local_info: {_ip, ^port}, sessions: 0}} =
               Heliostat.info(server)

      assert udp_request(udp_client(), port, "a") == {:ok, "1:a"}
      assert_receive {:handler, pid, {:session, _}}

      assert Heliostat.session_pids(server) == {:ok, [pid]}
      assert {:ok, %{sessions: 1}} = Heliostat.info(server)
    end
  end

  test "suspend stops DTLS acceptors and keeps existing connections" do
    server =
      start_supervised!(
        {Heliostat,
         port: 0,
         transport_module: Heliostat.Transports.DTLS,
         transport_options: Heliostat.TestCerts.server_options(),
         handler_module: Heliostat.TestHandler,
         handler_options: [test_pid: self()],
         num_acceptors: 2}
      )

    {:ok, {_ip, port}} = Heliostat.local_info(server)
    {:ok, alice} = dtls_connect(port, 5_000)
    assert dtls_request(alice, "a") == "1:a"

    assert Heliostat.suspend(server) == :ok
    assert Heliostat.Server.listener_pool(server) == nil
    assert dtls_request(alice, "b") == "2:b"
    assert dtls_connect(port, 500) == {:error, :timeout}

    assert Heliostat.resume(server) == :ok
    assert Heliostat.status(server) == {:ok, :running}
    assert {:ok, bob} = dtls_connect(port, 5_000)
    assert dtls_request(bob, "a") == "1:a"
  end

  test "stop shuts down sessions" do
    {:ok, server} =
      Heliostat.start_link(
        port: 0,
        handler_module: Heliostat.TestHandler,
        handler_options: [test_pid: self()]
      )

    {:ok, {_ip, port}} = Heliostat.local_info(server)
    assert udp_request(udp_client(), port, "a") == {:ok, "1:a"}
    assert_receive {:handler, pid, {:session, _}}

    assert Heliostat.stop(server) == :ok
    assert_received {:handler, ^pid, :shutdown}
    refute Process.alive?(server)
  end

  defp udp_client do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)
    socket
  end

  defp udp_request(socket, port, data) do
    :ok = :gen_udp.send(socket, {127, 0, 0, 1}, port, data)

    case :gen_udp.recv(socket, 0, 200) do
      {:ok, {_ip, _port, reply}} -> {:ok, reply}
      {:error, reason} -> {:error, reason}
    end
  end

  defp dtls_connect(port, timeout) do
    :ssl.connect(
      {127, 0, 0, 1},
      port,
      [protocol: :dtls, mode: :binary, active: false, verify: :verify_none],
      timeout
    )
  end

  # Active mode: a passive :ssl.recv with a timeout leaves a timer that later
  # crashes the DTLS client (OTP bug)
  defp dtls_request(client, data) do
    :ok = :ssl.send(client, data)
    :ok = :ssl.setopts(client, active: :once)
    assert_receive {:ssl, ^client, reply}
    reply
  end
end
