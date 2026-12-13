# Run with `mix run examples/dtls_echo.exs`, then try it with
# `openssl s_client -dtls1_2 -connect 127.0.0.1:4433`
#
# The echo server of echo.exs over DTLS, with a self-signed certificate made
# at start. Use your own with dtls: [certfile: "cert.pem", keyfile: "key.pem"].

defmodule DTLSEcho do
  @moduledoc """
  Echoes each packet back, encrypted. The handler is the same as for UDP:
  the transport does the handshake and the encryption.
  """

  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_session(session, state) do
    IO.inspect(Heliostat.Transports.DTLS.info(session), label: "handshake done")
    {:continue, state}
  end

  @impl Heliostat.Handler
  def handle_packet(data, session, state) do
    Heliostat.Session.send(session, data)
    {:continue, state}
  end
end

key = :public_key.generate_key({:namedCurve, :secp256r1})
%{cert: cert} = :public_key.pkix_test_root_cert(~c"Heliostat DTLS echo", key: key)

{:ok, _pid} =
  Heliostat.start_link(
    port: 4433,
    handler_module: DTLSEcho,
    transport_module: Heliostat.Transports.DTLS,
    transport_options: [dtls: [cert: cert, key: key]],
    max_new_sessions_per_ip: 10
  )

Process.sleep(:infinity)
