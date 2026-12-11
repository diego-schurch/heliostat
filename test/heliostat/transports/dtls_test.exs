defmodule Heliostat.Transports.DTLSTest do
  use ExUnit.Case, async: true

  alias Heliostat.TestCerts
  alias Heliostat.Transports.DTLS

  @peer {{127, 0, 0, 1}, 5000}

  # A DTLS 1.2 record header (type, version, epoch, sequence, length), then a
  # handshake message type
  defp record(type, epoch, handshake_type) do
    <<type, 254, 253, epoch::16, 0::48, 1::16, handshake_type, "rest">>
  end

  describe "route/3" do
    test "only a ClientHello may start a session" do
      assert DTLS.route(record(22, 0, 1), @peer, nil) == {:session, @peer}
    end

    test "other handshake messages need a session" do
      # ClientKeyExchange
      assert DTLS.route(record(22, 0, 16), @peer, nil) == {:existing, @peer}
      # Encrypted handshake (epoch 1)
      assert DTLS.route(record(22, 1, 1), @peer, nil) == {:existing, @peer}
    end

    test "application data, alerts and garbage need a session" do
      assert DTLS.route(record(23, 1, 0), @peer, nil) == {:existing, @peer}
      assert DTLS.route(record(21, 0, 0), @peer, nil) == {:existing, @peer}
      assert DTLS.route("hello", @peer, nil) == {:existing, @peer}
      assert DTLS.route(<<>>, @peer, nil) == {:existing, @peer}
    end
  end

  test "is secure and runs a session protocol" do
    assert DTLS.secure?()
    assert Heliostat.Transport.session_protocol?(DTLS)
  end

  test "opens a UDP socket, leaving out the DTLS options" do
    options = [certfile: "cert.pem", keyfile: "key.pem", verify: :verify_peer, cacerts: []]

    {:ok, socket} = DTLS.open_socket(0, options)

    assert {:ok, [mode: :binary]} = DTLS.getopts(socket, [:mode])
    DTLS.close_socket(socket)
  end

  describe "validate_peer_cert/2" do
    test "accepts a certificate issued by a trusted CA" do
      cacerts = TestCerts.server_options()[:cacerts]
      cert = TestCerts.client_options()[:cert]

      assert DTLS.validate_peer_cert(cert, cacerts) == :ok
    end

    test "rejects a certificate from another CA" do
      cacerts = TestCerts.server_options()[:cacerts]
      cert = TestCerts.other_client_options()[:cert]

      # Both test CAs have the same name, so the issuer matches but the signature doesn't
      assert DTLS.validate_peer_cert(cert, cacerts) == {:error, :invalid_signature}
    end

    test "accepts a pinned self-signed certificate, and no other" do
      %{cert: pinned} = :public_key.pkix_test_root_cert(~c"pinned", key: {:rsa, 2048, 65_537})
      %{cert: other} = :public_key.pkix_test_root_cert(~c"other", key: {:rsa, 2048, 65_537})

      assert DTLS.validate_peer_cert(pinned, [pinned]) == :ok
      assert DTLS.validate_peer_cert(other, [pinned]) == {:error, :unknown_ca}
    end
  end

  @tag :no_ex_dtls
  test "init fails without ExDTLS" do
    assert DTLS.init(TestCerts.server_options()) == {:error, {:missing_dependency, :ex_dtls}}
  end

  describe "init/1" do
    @describetag :ex_dtls

    test "takes a DER certificate and key" do
      assert {:ok, %{verify: :verify_none}} = DTLS.init(TestCerts.server_options())
    end

    @tag :tmp_dir
    test "reads PEM files", %{tmp_dir: dir} do
      options = TestCerts.server_options()
      certfile = Path.join(dir, "cert.pem")
      keyfile = Path.join(dir, "key.pem")

      File.write!(
        certfile,
        :public_key.pem_encode([{:Certificate, options[:cert], :not_encrypted}])
      )

      {key_type, key_der} = options[:key]
      File.write!(keyfile, :public_key.pem_encode([{key_type, key_der, :not_encrypted}]))

      assert {:ok, state} = DTLS.init(certfile: certfile, keyfile: keyfile)
      assert state.cert == options[:cert]
      assert state.key == key_der
    end

    test "needs a certificate and a key" do
      options = TestCerts.server_options()

      assert DTLS.init([]) == {:error, :no_certificate}
      assert DTLS.init(cert: options[:cert]) == {:error, :no_key}
      assert {:error, {:file, "missing.pem", :enoent}} = DTLS.init(certfile: "missing.pem")
    end

    test ":verify_peer needs CA certificates" do
      options = Keyword.take(TestCerts.server_options(), [:cert, :key])

      assert DTLS.init([verify: :verify_peer] ++ options) == {:error, :no_cacerts}
      assert DTLS.init([verify: :maybe] ++ options) == {:error, {:invalid_verify, :maybe}}
    end
  end
end
