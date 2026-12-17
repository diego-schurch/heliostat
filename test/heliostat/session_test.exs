defmodule Heliostat.SessionTest do
  use ExUnit.Case, async: true

  alias Heliostat.Session
  alias Heliostat.Transports.{DTLS, UDP}

  # A session on a real UDP socket, as a handler sees it.
  #
  #   session(UDP) #=> %Session{transport_module: UDP, peer: {{127, 0, 0, 1}, 9}, ...}
  defp session(transport) do
    {:ok, socket} = UDP.open_socket(0, [])
    on_exit(fn -> UDP.close_socket(socket) end)
    %Session{socket: socket, transport_module: transport, peer: {{127, 0, 0, 1}, 9}}
  end

  test "peername/1 is the client's address and port" do
    assert Session.peername(session(UDP)) == {:ok, {{127, 0, 0, 1}, 9}}
  end

  test "sockname/1 is the server socket's address and port" do
    session = session(UDP)
    {:ok, {_ip, port}} = :inet.sockname(session.socket)
    assert {:ok, {_ip, ^port}} = Session.sockname(session)
  end

  test "secure?/1 says whether the transport encrypts" do
    refute Session.secure?(session(UDP))
    assert Session.secure?(session(DTLS))
  end
end
