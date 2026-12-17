defmodule Heliostat.HandlerTest do
  use ExUnit.Case, async: true

  alias Heliostat.{Server, SocketPool}
  alias Heliostat.Transports.UDP

  defp start_server(opts \\ []) do
    opts =
      Keyword.merge(
        [
          port: 0,
          num_sockets: 2,
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()]
        ],
        opts
      )

    server = start_supervised!(Supervisor.child_spec({Heliostat, opts}, id: :server))
    {_ip, port} = server |> Server.socket_pool() |> SocketPool.local_info()
    {server, port}
  end

  defp client do
    {:ok, client} = UDP.open_socket(0, [])
    client
  end

  defp request(client, port, data) do
    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, data)
    {:ok, {_, ^port, reply}} = UDP.recv(client, 0, 1000)
    reply
  end

  defp sessions(server) do
    server
    |> Server.handler_supervisor()
    |> DynamicSupervisor.count_children()
    |> Map.get(:active)
  end

  test "replies to the client that sent the packet" do
    {_server, port} = start_server()

    assert request(client(), port, "hello") == "1:hello"
  end

  test "keeps state between packets from the same client" do
    {server, port} = start_server()
    client = client()

    assert request(client, port, "a") == "1:a"
    assert request(client, port, "b") == "2:b"
    assert_received {:handler, _, {:session, _}}
    refute_received {:handler, _, {:session, _}}
    assert sessions(server) == 1
  end

  test "gives each client its own session" do
    {server, port} = start_server()

    assert request(client(), port, "a") == "1:a"
    assert request(client(), port, "b") == "1:b"
    assert sessions(server) == 2
  end

  test "ends an idle session and starts a new one on the next packet" do
    {server, port} = start_server(session_timeout: 50)
    client = client()

    assert request(client, port, "a") == "1:a"
    assert_receive {:handler, pid, :timeout}, 500
    # The report comes from terminate/2, before the process exits
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
    assert sessions(server) == 0

    # The count starts again, because this is a new session
    assert request(client, port, "b") == "1:b"
  end

  test "a one-shot timeout applies to the next packet only" do
    {_server, port} = start_server(session_timeout: 5_000)
    client = client()

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "short")

    assert_receive {:handler, _, :timeout}, 500
  end

  test "returning {:close, state} ends the session" do
    {_server, port} = start_server()

    :ok = UDP.send(client(), {{127, 0, 0, 1}, port}, "close")

    assert_receive {:handler, _, :close}
  end

  test "a packet right after a session ends starts a new session" do
    {server, port} = start_server()
    client = client()
    assert request(client, port, "a") == "1:a"

    # A Registry drops a dead process's key only when its partition handles
    # the DOWN, so until then lookups still return the dead pid. Suspending
    # the partition holds that window open; under load it happens by itself.
    partition = Module.concat(Server.session_registry(server), "PIDPartition0")
    :sys.suspend(partition)
    on_exit(fn -> if Process.whereis(partition), do: :sys.resume(partition) end)

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "close")
    assert_receive {:handler, pid, :close}
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}

    assert request(client, port, "b") == "1:b"
    :sys.resume(partition)
  end

  test "returning {:error, reason, state} calls handle_error, and logs no crash report" do
    {_server, port} = start_server()

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :ok = UDP.send(client(), {{127, 0, 0, 1}, port}, "error")
        assert_receive {:handler, pid, {:error, :boom}}
        # The report comes from terminate/2: wait for the exit, which is when
        # OTP would log a crash report
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
      end)

    assert log == ""
  end

  test "an error whose reason looks like a close still calls handle_error" do
    {_server, port} = start_server()

    :ok = UDP.send(client(), {{127, 0, 0, 1}, port}, "error_local_closed")

    assert_receive {:handler, _, {:error, :local_closed}}
    refute_received {:handler, _, :close}
  end

  test "calls handle_shutdown when the server stops" do
    {_server, port} = start_server()
    assert request(client(), port, "a") == "1:a"

    :ok = stop_supervised(:server)

    assert_received {:handler, _, :shutdown}
  end

  test "handlers can push messages to their client" do
    {_server, port} = start_server()
    client = client()
    assert request(client, port, "a") == "1:a"
    assert_received {:handler, pid, {:session, _}}

    send(pid, {:push, "pushed"})

    assert {:ok, {_, ^port, "pushed"}} = UDP.recv(client, 0, 1000)
  end

  # Packets only move the idle deadline; the timer armed for the first one
  # finds the deadline moved and waits for the time left
  test "a session that keeps getting packets outlives its first timeout" do
    {_server, port} = start_server(session_timeout: 150)
    client = client()

    for n <- 1..5 do
      assert request(client, port, "a") == "#{n}:a"
      Process.sleep(60)
    end

    refute_received {:handler, _, :timeout}
    assert_receive {:handler, _, :timeout}, 500
  end

  test "{:persistent, ms} changes the timeout for every packet after it" do
    {_server, port} = start_server(session_timeout: 5_000)
    client = client()

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "persist")
    assert request(client, port, "a") == "1:a"

    # A one-shot timeout would be back to 5 s after "a"
    assert_receive {:handler, _, :timeout}, 500
  end

  test "{:persistent, :infinity} ends the idle timeout" do
    {server, port} = start_server(session_timeout: 50)
    client = client()

    :ok = UDP.send(client, {{127, 0, 0, 1}, port}, "forever")
    Process.sleep(200)

    refute_received {:handler, _, :timeout}
    assert sessions(server) == 1
    assert request(client, port, "a") == "1:a"
  end

  test "returning {:error, :timeout, state} ends the session as a timeout" do
    {_server, port} = start_server()

    :ok = UDP.send(client(), {{127, 0, 0, 1}, port}, "timeout")

    assert_receive {:handler, _, :timeout}
  end
end
