defmodule Heliostat.CertHandler do
  @moduledoc false
  # Reports the client's certificate once the DTLS handshake is done

  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_session(session, state) do
    send(state[:test_pid], {:peercert, Heliostat.Transports.DTLS.peercert(session)})
    {:continue, state}
  end
end

defmodule Heliostat.DTLSServerTest do
  # End to end, with OTP's :ssl as the DTLS client. Needs the optional ex_dtls
  # dependency (and OpenSSL), so these are skipped without it
  use ExUnit.Case, async: true

  @moduletag :ex_dtls

  # Only run when ExDTLS is there
  @compile {:no_warn_undefined, ExDTLS}

  alias Heliostat.{Server, TestCerts}
  alias Heliostat.Transports.DTLS

  @client_options [protocol: :dtls, mode: :binary, active: false, verify: :verify_none]

  defp start_server(opts \\ []) do
    opts =
      Keyword.merge(
        [
          port: 0,
          num_sockets: 1,
          transport_module: DTLS,
          transport_options: TestCerts.server_options(),
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()]
        ],
        opts
      )

    server = start_supervised!({Heliostat, opts})
    {:ok, {_ip, port}} = Heliostat.local_info(server)
    {server, port}
  end

  defp connect(port, options \\ [], timeout \\ 5_000) do
    :ssl.connect({127, 0, 0, 1}, port, @client_options ++ options, timeout)
  end

  # Active mode: a passive :ssl.recv with a timeout leaves a timer that later
  # crashes the DTLS client (OTP bug)
  defp request(client, data) do
    :ok = :ssl.send(client, data)
    :ok = :ssl.setopts(client, active: :once)
    assert_receive {:ssl, ^client, reply}, 2_000
    reply
  end

  defp sessions(server) do
    %{active: count} = server |> Server.handler_supervisor() |> DynamicSupervisor.count_children()
    count
  end

  # Forwards only the client's first packet (its ClientHello) to the server and
  # drops everything after, so the handshake never completes
  defp first_packet_relay(server_port) do
    {:ok, relay} = :gen_udp.open(0, [:binary, active: false])
    {:ok, relay_port} = :inet.port(relay)

    pid =
      spawn_link(fn ->
        {:ok, {_ip, _port, hello}} = :gen_udp.recv(relay, 0, 5_000)
        :ok = :gen_udp.send(relay, {127, 0, 0, 1}, server_port, hello)
        drop_all(relay)
      end)

    :ok = :gen_udp.controlling_process(relay, pid)
    relay_port
  end

  defp drop_all(socket) do
    _ = :gen_udp.recv(socket, 0)
    drop_all(socket)
  end

  test "an :ssl client completes a handshake and keeps one session" do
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
    assert request(bob, "a") == "1:a"
    assert sessions(server) == 2
  end

  test "serves clients on several sockets sharing the port" do
    {server, port} = start_server(num_sockets: 4)

    clients =
      for _ <- 1..8 do
        {:ok, client} = connect(port)
        client
      end

    for client <- clients, do: assert(request(client, "x") == "1:x")
    assert length(Supervisor.which_children(Server.listener_pool(server))) == 4
  end

  test "the client closing the session runs handle_close" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    :ok = :ssl.close(client)

    assert_receive {:handler, _, :close}, 2_000
  end

  test "an idle session times out" do
    {_server, port} = start_server(session_timeout: 200)
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    assert_receive {:handler, _, :timeout}, 2_000
  end

  test "a handshake that stalls ends with a handshake timeout" do
    {_server, port} = start_server(handshake_timeout: 300)
    relay_port = first_packet_relay(port)

    spawn(fn -> connect(relay_port, [], 2_000) end)

    assert_receive {:handler, _, {:error, {:handshake, :timeout}}}, 3_000
  end

  test "a packet that isn't a ClientHello starts no session" do
    {server, port} = start_server()
    {:ok, raw} = :gen_udp.open(0, [:binary])
    :ok = :gen_udp.send(raw, {127, 0, 0, 1}, port, "hello")

    # One receiver handles packets in order, so this comes after the junk
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"
    assert sessions(server) == 1
  end

  test "suspend turns new clients away and keeps existing sessions" do
    {server, port} = start_server()
    {:ok, alice} = connect(port)
    assert request(alice, "a") == "1:a"

    assert Heliostat.suspend(server) == :ok
    assert request(alice, "b") == "2:b"
    assert connect(port, [], 500) == {:error, :timeout}

    assert Heliostat.resume(server) == :ok
    {:ok, bob} = connect(port)
    assert request(bob, "a") == "1:a"
  end

  describe ":verify_peer" do
    setup do
      # Self-signed client certificates, as ExDTLS's OpenSSL accepts them
      {pinned_key, pinned_cert} = ExDTLS.generate_key_cert()
      {other_key, other_cert} = ExDTLS.generate_key_cert()
      server = Keyword.take(TestCerts.server_options(), [:cert, :key])

      %{
        server_options: server ++ [verify: :verify_peer, cacerts: [pinned_cert]],
        pinned: [cert: pinned_cert, key: {:RSAPrivateKey, pinned_key}],
        other: [cert: other_cert, key: {:RSAPrivateKey, other_key}]
      }
    end

    test "accepts a pinned client certificate", context do
      {_server, port} =
        start_server(
          transport_options: context.server_options,
          handler_module: Heliostat.CertHandler
        )

      {:ok, _client} = connect(port, context.pinned)

      pinned_cert = context.pinned[:cert]
      assert_receive {:peercert, ^pinned_cert}, 2_000
    end

    test "rejects a certificate that isn't pinned", context do
      {_server, port} = start_server(transport_options: context.server_options)

      spawn(fn -> connect(port, context.other, 2_000) end)

      assert_receive {:handler, _, {:error, {:handshake, {:bad_cert, _reason}}}}, 3_000
    end

    test "rejects a client without a certificate", context do
      {_server, port} = start_server(transport_options: context.server_options)

      spawn(fn -> connect(port, [], 2_000) end)

      assert_receive {:handler, _, {:error, {:handshake, _reason}}}, 3_000
    end
  end
end
