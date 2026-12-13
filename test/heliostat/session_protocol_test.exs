defmodule Heliostat.FakeProtocol do
  @moduledoc false
  # UDP plus a toy session protocol, so tests can drive every action without
  # a real DTLS engine. Client packets:
  #
  #   "hello"   -> replies "challenge" and arms a retransmit timer
  #   "finish"  -> replies "welcome", cancels the timer, :established
  #   "again"   -> :established a second time
  #   "pair"    -> two data actions, "cont" then "after"
  #   "close"   -> {:closed, :peer_closed}
  #   "shut"    -> {:closed, :local_closed}
  #   "alert"   -> replies "alert", then {:closed, {:error, :bad_record_mac}}
  #   "boom"    -> {:error, :boom}
  #   anything  -> {:data, "dec:" <> data}
  #
  # The timer retransmits "retransmit-N" twice, 50 ms apart. Sends are
  # prefixed "enc:", and the session's close sends "bye".

  alias Heliostat.Transports.UDP

  @behaviour Heliostat.Transport

  @impl true
  def init(_options), do: {:ok, :shared}

  @impl true
  def route(_data, peer, :shared), do: {:session, peer}

  @impl true
  def session_init(_peer, :shared), do: {:ok, [], %{retries: 0}}

  @impl true
  def session_recv("hello", protocol), do: {:ok, [{:send, "challenge"}, {:timer, 50}], protocol}

  def session_recv("finish", protocol),
    do: {:ok, [{:send, "welcome"}, {:timer, :cancel}, :established], protocol}

  def session_recv("again", protocol), do: {:ok, [:established], protocol}
  def session_recv("pair", protocol), do: {:ok, [{:data, "cont"}, {:data, "after"}], protocol}
  def session_recv("close", protocol), do: {:ok, [{:closed, :peer_closed}], protocol}
  def session_recv("shut", protocol), do: {:ok, [{:closed, :local_closed}], protocol}

  def session_recv("alert", protocol),
    do: {:ok, [{:send, "alert"}, {:closed, {:error, :bad_record_mac}}], protocol}

  def session_recv("boom", _protocol), do: {:error, :boom}
  def session_recv(data, protocol), do: {:ok, [{:data, "dec:" <> data}], protocol}

  @impl true
  def session_send(data, _protocol), do: {:ok, ["enc:" <> IO.iodata_to_binary(data)]}

  @impl true
  def session_timer(%{retries: retries} = protocol) when retries < 2 do
    retries = retries + 1
    {:ok, [{:send, "retransmit-#{retries}"}, {:timer, 50}], %{protocol | retries: retries}}
  end

  def session_timer(protocol), do: {:ok, [], protocol}

  @impl true
  def session_close(_protocol), do: ["bye"]

  @impl true
  defdelegate default_options(), to: UDP
  @impl true
  defdelegate require_options(), to: UDP
  @impl true
  defdelegate open_socket(port, options), to: UDP
  @impl true
  defdelegate close_socket(socket), to: UDP
  @impl true
  defdelegate send(socket, peer, data), to: UDP
  @impl true
  defdelegate recv(socket, length, timeout), to: UDP
  @impl true
  defdelegate sockname(socket), to: UDP
  @impl true
  defdelegate getopts(socket, options), to: UDP
  @impl true
  defdelegate setopts(socket, options), to: UDP
  @impl true
  defdelegate getstat(socket), to: UDP
  @impl true
  def secure?, do: true
end

defmodule Heliostat.ContinueHandler do
  @moduledoc false
  # Returns {:continue, state, {:continue, :later}} for "cont", to check that
  # a protocol's remaining actions wait for handle_continue

  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_packet("cont", _session, state), do: {:continue, state, {:continue, :later}}

  def handle_packet(data, _session, state) do
    send(state[:test_pid], {:packet, data})
    {:continue, state}
  end

  @impl GenServer
  def handle_continue(:later, {session, state}) do
    send(state[:test_pid], :continued)
    {:noreply, {session, state}}
  end
end

defmodule Heliostat.SessionProtocolTest do
  use ExUnit.Case, async: true

  alias Heliostat.Transports.UDP

  defp start_server(opts \\ []) do
    opts =
      Keyword.merge(
        [
          port: 0,
          num_sockets: 1,
          transport_module: Heliostat.FakeProtocol,
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()]
        ],
        opts
      )

    server = start_supervised!({Heliostat, opts})
    {:ok, {_ip, port}} = Heliostat.local_info(server)
    {server, port}
  end

  defp client(port) do
    {:ok, socket} = UDP.open_socket(0, [])
    on_exit(fn -> UDP.close_socket(socket) end)
    {socket, port}
  end

  defp send_packet({socket, port}, data), do: :ok = UDP.send(socket, {{127, 0, 0, 1}, port}, data)

  defp recv({socket, port}, timeout \\ 1000) do
    case UDP.recv(socket, 0, timeout) do
      {:ok, {_ip, ^port, data}} -> data
      {:error, reason} -> reason
    end
  end

  # Skips the handshake's retransmits, for tests that aren't about them
  defp recv_reply(client) do
    case recv(client) do
      "retransmit-" <> _ -> recv_reply(client)
      data -> data
    end
  end

  defp handshake(client) do
    send_packet(client, "hello")
    assert recv(client) == "challenge"
    send_packet(client, "finish")
    assert recv_reply(client) == "welcome"
  end

  test "handle_session runs once the handshake completes" do
    {_server, port} = start_server()
    client = client(port)

    send_packet(client, "hello")
    assert recv(client) == "challenge"
    # Shorter than the 50 ms retransmit timer
    refute_receive {:handler, _, {:session, _}}, 30

    send_packet(client, "finish")
    assert recv_reply(client) == "welcome"
    assert_receive {:handler, _, {:session, _}}
  end

  test "a second :established doesn't run handle_session again" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)
    assert_receive {:handler, _, {:session, _}}

    send_packet(client, "again")
    send_packet(client, "ping")

    assert recv(client) == "enc:1:dec:ping"
    refute_received {:handler, _, {:session, _}}
  end

  test "data is decoded before the handler and encoded on send" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "ping")

    # TestHandler echoes "<count>:<data>"
    assert recv(client) == "enc:1:dec:ping"
  end

  test "the protocol timer fires until the handshake cancels it" do
    {_server, port} = start_server()
    client = client(port)

    send_packet(client, "hello")
    assert recv(client) == "challenge"
    assert recv(client) == "retransmit-1"

    # retransmit-2 is due 50 ms later; the handshake must cancel it
    send_packet(client, "finish")
    assert recv(client) == "welcome"
    assert recv(client, 200) == :timeout
  end

  test "a handshake that doesn't finish in :handshake_timeout ends the session" do
    {_server, port} = start_server(handshake_timeout: 150)
    client = client(port)

    send_packet(client, "hello")

    assert_receive {:handler, _, {:error, {:handshake, :timeout}}}, 1000
  end

  test "a protocol error during the handshake is a handshake error" do
    {_server, port} = start_server()
    client = client(port)

    send_packet(client, "boom")

    assert_receive {:handler, _, {:error, {:handshake, :boom}}}
  end

  test "a protocol error after the handshake is a protocol error" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "boom")

    assert_receive {:handler, _, {:error, {:protocol, :boom}}}
  end

  test "the client closing runs handle_close, and the protocol's close is sent" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "close")

    assert_receive {:handler, _, :close}
    assert recv(client) == "bye"
  end

  test "the protocol closing the session itself runs handle_close" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "shut")

    assert_receive {:handler, _, :close}
    assert recv(client) == "bye"
  end

  test "the protocol closing with an error during the handshake is a handshake error" do
    {_server, port} = start_server()
    client = client(port)

    send_packet(client, "alert")

    # The protocol's own datagrams go out before the session stops
    assert recv(client) == "alert"
    assert_receive {:handler, _, {:error, {:handshake, :bad_record_mac}}}
  end

  test "the protocol closing with an error after the handshake is a protocol error" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "alert")

    assert recv(client) == "alert"
    assert_receive {:handler, _, {:error, {:protocol, :bad_record_mac}}}
  end

  test "several data actions reach the handler in order" do
    {_server, port} = start_server()
    client = client(port)
    handshake(client)

    send_packet(client, "pair")

    assert recv(client) == "enc:1:cont"
    assert recv(client) == "enc:2:after"
  end

  test "actions after a {:continue, term} result wait for handle_continue" do
    {_server, port} = start_server(handler_module: Heliostat.ContinueHandler)
    client = client(port)
    handshake(client)

    send_packet(client, "pair")

    # A bare variable takes the mailbox's first message, so this checks order
    assert_receive first
    assert_receive second
    assert {first, second} == {:continued, {:packet, "after"}}
  end

  test "sessions without a protocol start at once" do
    {_server, port} = start_server(transport_module: Heliostat.Transports.UDP)
    client = client(port)

    send_packet(client, "ping")

    assert recv(client) == "1:ping"
    assert_receive {:handler, _, {:session, _}}
  end
end
