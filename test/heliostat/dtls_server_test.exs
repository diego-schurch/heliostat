defmodule Heliostat.CertHandler do
  @moduledoc false
  # Reports what the DTLS handshake negotiated once it is done

  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_session(session, state) do
    send(state[:test_pid], {:dtls, Heliostat.Transports.DTLS.info(session)})
    {:continue, state}
  end

  @impl Heliostat.Handler
  def handle_error(reason, _session, state), do: send(state[:test_pid], {:error, reason})
end

defmodule Heliostat.DTLSServerTest do
  # End to end: a Heliostat server with Heliostat.Transports.DTLS (on
  # he_dtls), and OTP's :ssl as the DTLS client
  use ExUnit.Case, async: true

  alias Heliostat.{Server, TestCerts}
  alias Heliostat.Transports.DTLS

  # recbuf: room for a whole 16 KB record in one datagram
  @client_options [
    protocol: :dtls,
    mode: :binary,
    active: false,
    verify: :verify_none,
    recbuf: 65_536
  ]

  # Starts a server with the DTLS transport; returns it and its port.
  #
  #   start_server(session_timeout: 200) #=> {server, 51234}
  defp start_server(opts \\ []) do
    {dtls, opts} = Keyword.pop(opts, :dtls, [])

    opts =
      Keyword.merge(
        [
          port: 0,
          num_sockets: 1,
          transport_module: DTLS,
          transport_options: [ip: {127, 0, 0, 1}, dtls: TestCerts.server() ++ dtls],
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()]
        ],
        opts
      )

    server = start_supervised!({Heliostat, opts}, id: make_ref())
    {:ok, {_ip, port}} = Heliostat.local_info(server)
    {server, port}
  end

  # Connects OTP's DTLS client.
  #
  #   connect(port) #=> {:ok, sslsocket}
  defp connect(port, options \\ [], timeout \\ 5_000) do
    :ssl.connect({127, 0, 0, 1}, port, @client_options ++ options, timeout)
  end

  # Sends data and waits for the reply. Active mode: a passive :ssl.recv with a
  # timeout leaves a timer that can crash OTP's DTLS client later.
  #
  #   request(client, "a") #=> "1:a"
  defp request(client, data) do
    :ok = :ssl.send(client, data)
    :ok = :ssl.setopts(client, active: :once)
    assert_receive {:ssl, ^client, reply}, 2_000
    reply
  end

  # How many sessions the server has.
  #
  #   sessions(server) #=> 1
  defp sessions(server) do
    %{active: count} = server |> Server.handler_supervisor() |> DynamicSupervisor.count_children()
    count
  end

  # A relay between a client and the server that passes the client's first
  # two datagrams (the ClientHello, then the ClientHello with the cookie) and
  # everything from the server, then drops the client's: the handshake stops
  # after the server's flight. Returns the relay's port.
  #
  #   stalling_relay(server_port) #=> 52345
  defp stalling_relay(server_port) do
    {:ok, relay} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, relay_port} = :inet.port(relay)
    pid = spawn_link(fn -> relay(relay, server_port, nil, 2) end)
    :ok = :gen_udp.controlling_process(relay, pid)
    relay_port
  end

  # Passes datagrams as stalling_relay/1 says, forever.
  #
  #   relay(socket, server_port, nil, 2) #=> never returns
  defp relay(socket, server_port, client, left) do
    case :gen_udp.recv(socket, 0) do
      {:ok, {_ip, ^server_port, data}} ->
        {ip, port} = client
        :ok = :gen_udp.send(socket, ip, port, data)
        relay(socket, server_port, client, left)

      {:ok, {ip, port, data}} when left > 0 ->
        :ok = :gen_udp.send(socket, {127, 0, 0, 1}, server_port, data)
        relay(socket, server_port, {ip, port}, left - 1)

      {:ok, {ip, port, _data}} ->
        relay(socket, server_port, {ip, port}, 0)
    end
  end

  # A relay that clients connect to: it passes everything both ways, and
  # the server sees every client at the relay's one address and port, as
  # clients behind a NAT that reuses ports. Server datagrams go to the
  # client that sent last. Returns the relay's port.
  #
  #   shared_relay(server_port) #=> 52345
  defp shared_relay(server_port) do
    {:ok, relay} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, relay_port} = :inet.port(relay)
    pid = spawn_link(fn -> shared(relay, server_port, nil) end)
    :ok = :gen_udp.controlling_process(relay, pid)
    relay_port
  end

  # Passes datagrams as shared_relay/1 says, forever.
  #
  #   shared(socket, server_port, nil) #=> never returns
  defp shared(socket, server_port, client) do
    case :gen_udp.recv(socket, 0) do
      {:ok, {_ip, ^server_port, data}} ->
        {ip, port} = client
        :ok = :gen_udp.send(socket, ip, port, data)
        shared(socket, server_port, client)

      {:ok, {ip, port, data}} ->
        :ok = :gen_udp.send(socket, {127, 0, 0, 1}, server_port, data)
        shared(socket, server_port, {ip, port})
    end
  end

  test "an :ssl client completes a handshake and keeps one session" do
    {server, port} = start_server()
    {:ok, client} = connect(port)

    assert request(client, "a") == "1:a"
    assert request(client, "b") == "2:b"
    assert_received {:handler, _, {:session, {{127, 0, 0, 1}, _}}}
    assert sessions(server) == 1
  end

  # RFC 6347, 4.2.8: a client that starts over from the same address and
  # port (a reboot, a NAT reusing the port) proves itself with a cookie; its
  # old session ends and its resent ClientHello starts a new one
  test "a client starting over from the same address gets a new session" do
    {server, port} = start_server()
    relay = shared_relay(port)
    {:ok, first} = connect(relay)
    assert request(first, "a") == "1:a"

    {:ok, second} = connect(relay)
    assert_receive {:handler, _, :close}, 3_000
    assert request(second, "a") == "1:a"
    assert sessions(server) == 1
  end

  test "the client can check the server's certificate" do
    {_server, port} = start_server()

    {:ok, client} =
      connect(port,
        verify: :verify_peer,
        cacerts: TestCerts.server_roots(),
        server_name_indication: :disable
      )

    assert request(client, "a") == "1:a"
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
    assert sessions(server) == 8
  end

  # 8000 bytes: far above the 1200-byte datagrams of the handshake, but
  # under macOS's largest UDP datagram (net.inet.udp.maxdgram, 9216 by
  # default). Each side sends a message as one record in one datagram, so
  # 10000 bytes failed there with :emsgsize; Linux allows about 64 KB.
  test "a large message goes both ways" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    message = :binary.copy("x", 8_000)

    assert request(client, message) == "1:" <> message
  end

  test "the handler sees what was negotiated" do
    {_server, port} = start_server(handler_module: Heliostat.CertHandler)
    {:ok, _client} = connect(port)

    assert_receive {:dtls, info}, 2_000
    assert info.version == :dtls1_2
    assert info.state == :established
    assert info.client_certificate == nil
  end

  test "the client closing the session runs handle_close" do
    {server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    :ok = :ssl.close(client)

    assert_receive {:handler, _, :close}, 2_000
    Process.sleep(50)
    assert sessions(server) == 0
  end

  test "the handler closing the session sends the client a close_notify" do
    {_server, port} = start_server()
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    # Active before sending: the close_notify can come back before a
    # setopts/2 that runs after the send, which then fails with :closed
    :ok = :ssl.setopts(client, active: :once)
    :ok = :ssl.send(client, "close")

    assert_receive {:ssl_closed, ^client}, 2_000
    assert_receive {:handler, _, :close}
  end

  test "a DTLS config that HeDTLS refuses keeps the server from starting" do
    opts = [
      port: 0,
      transport_module: DTLS,
      transport_options: [dtls: [certfile: "/no/such/cert.pem", keyfile: "/no/such/key.pem"]],
      handler_module: Heliostat.TestHandler
    ]

    assert {:error, reason} = start_supervised({Heliostat, opts}, id: make_ref())
    assert inspect(reason) =~ ":dtls"
  end

  test "an idle session times out" do
    {_server, port} = start_server(session_timeout: 200)
    {:ok, client} = connect(port)
    assert request(client, "a") == "1:a"

    assert_receive {:handler, _, :timeout}, 2_000
  end

  test "a handshake that stalls ends with a handshake timeout" do
    {_server, port} = start_server(handshake_timeout: 300)
    relay_port = stalling_relay(port)

    spawn(fn -> connect(relay_port, [], 2_000) end)

    assert_receive {:handler, _, {:error, {:handshake, :timeout}}}, 3_000
  end

  test "a packet that isn't DTLS starts no session" do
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
    assert sessions(server) == 1

    assert Heliostat.resume(server) == :ok
    {:ok, bob} = connect(port)
    assert request(bob, "a") == "1:a"
  end

  test ":max_new_sessions_per_ip limits handshakes from one address" do
    {server, port} = start_server(max_new_sessions_per_ip: 1)
    {:ok, alice} = connect(port)
    assert request(alice, "a") == "1:a"

    # Within the same second, a second client from 127.0.0.1 gets the cookie
    # (it costs the server nothing) but no session
    assert connect(port, [], 500) == {:error, :timeout}
    assert sessions(server) == 1
  end

  # A server asking for client certificates, trusting TestCerts.client().
  #
  #   verify_server(:required) #=> {server, port}
  defp verify_server(verify) do
    start_server(
      handler_module: Heliostat.CertHandler,
      dtls: [verify: verify, cacerts: TestCerts.client_roots()]
    )
  end

  describe "client certificates" do
    test "a trusted certificate: the handler sees it" do
      {_server, port} = verify_server(:required)
      {:ok, _client} = connect(port, TestCerts.client())

      assert_receive {:dtls, info}, 2_000
      assert info.client_certificate == TestCerts.client()[:cert]
    end

    test "a certificate from another CA ends in a handshake error" do
      {_server, port} = verify_server(:required)

      spawn(fn -> connect(port, TestCerts.other_client(), 2_000) end)

      assert_receive {:error, {:handshake, {:alert, :unknown_ca}}}, 3_000
    end

    test "no certificate: fine when optional, a handshake error when required" do
      {_server, port} = verify_server(:optional)
      {:ok, _client} = connect(port)
      assert_receive {:dtls, %{client_certificate: nil}}, 2_000

      {_server, port} = verify_server(:required)
      spawn(fn -> connect(port, [], 2_000) end)
      assert_receive {:error, {:handshake, {:alert, :handshake_failure}}}, 3_000
    end
  end
end
