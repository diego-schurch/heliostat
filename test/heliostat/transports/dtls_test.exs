defmodule Heliostat.Transports.DTLSTest do
  use ExUnit.Case, async: true

  alias Heliostat.TestCerts
  alias Heliostat.Transports.DTLS

  doctest DTLS

  # Starts OTP's DTLS client against a plain UDP socket and returns its first
  # ClientHello (no cookie) with the client's address, and the socket, so a
  # test can answer it.
  #
  #   first_hello() #=> {socket, client_peer, client_hello}
  defp first_hello do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)

    spawn(fn ->
      :ssl.connect({127, 0, 0, 1}, port, [protocol: :dtls, verify: :verify_none], 2_000)
    end)

    {:ok, {ip, client_port, hello}} = :gen_udp.recv(socket, 0, 2_000)
    {socket, {ip, client_port}, hello}
  end

  defp config, do: elem(DTLS.init(dtls: TestCerts.server()), 1)

  test "is secure and runs a session protocol" do
    assert DTLS.secure?()
    assert Heliostat.Transport.session_protocol?(DTLS)
  end

  describe "init/1" do
    test "builds the HeDTLS config from the :dtls options" do
      assert {:ok, %HeDTLS.Config{verify: :none}} = DTLS.init(dtls: TestCerts.server(), buffer: 1)
    end

    test "reads PEM files" do
      dir = Path.join(System.tmp_dir!(), "heliostat_dtls_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      [cert: cert, key: key] = TestCerts.server()
      certfile = Path.join(dir, "cert.pem")
      keyfile = Path.join(dir, "key.pem")
      File.write!(certfile, :public_key.pem_encode([{:Certificate, cert, :not_encrypted}]))

      File.write!(
        keyfile,
        :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
      )

      assert {:ok, config} = DTLS.init(dtls: [certfile: certfile, keyfile: keyfile])
      assert config.certificates == [cert]
    end

    test "says what is wrong with the options" do
      assert {:error, {:dtls, message}} = DTLS.init([])
      assert message =~ ":cert"

      assert {:error, {:dtls, message}} =
               DTLS.init(dtls: TestCerts.server() ++ [verify: :required])

      assert message =~ ":cacerts"
    end
  end

  test "opens a UDP socket, leaving out the :dtls options" do
    {:ok, socket} = DTLS.open_socket(0, dtls: TestCerts.server(), ip: {127, 0, 0, 1})

    assert {:ok, [mode: :binary]} = DTLS.getopts(socket, [:mode])
    DTLS.close_socket(socket)
  end

  describe "route/3" do
    test "a first ClientHello gets a HelloVerifyRequest and starts no session" do
      {socket, peer, hello} = first_hello()

      # A handshake record whose message (after the 13-byte record header) is
      # type 3, HelloVerifyRequest
      assert {:reply, <<22, 254, _minor, _::binary-size(10), 3, _::binary>>} =
               DTLS.route(hello, peer, config())

      :gen_udp.close(socket)
    end

    test "the ClientHello with the cookie starts the session" do
      {socket, {ip, port} = peer, hello} = first_hello()
      config = config()
      {:reply, hello_verify_request} = DTLS.route(hello, peer, config)

      :ok = :gen_udp.send(socket, ip, port, hello_verify_request)
      {:ok, {_ip, _port, second}} = :gen_udp.recv(socket, 0, 2_000)

      assert DTLS.route(second, peer, config) == {:session, peer}

      # The cookie is bound to the client's address
      assert {:reply, _} = DTLS.route(second, {ip, port + 1}, config)
      :gen_udp.close(socket)
    end

    test "anything that isn't a ClientHello goes to an existing session only" do
      peer = {{127, 0, 0, 1}, 5000}
      application_data = <<23, 254, 253, 0, 1, 0::48, 4::16, "data">>

      assert DTLS.route(application_data, peer, config()) == {:existing, peer}
      # Junk too: the session's connection drops it, and with no session the
      # receiver does
      assert DTLS.route("hello", peer, config()) == {:existing, peer}
    end

    test "a ClientHello cut short is dropped" do
      {socket, peer, hello} = first_hello()

      assert DTLS.route(binary_part(hello, 0, 20), peer, config()) == :drop
      :gen_udp.close(socket)
    end
  end
end
