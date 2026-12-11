defmodule Heliostat.RoutedUDP do
  @moduledoc false
  # UDP routed by the packet's text, so tests can drive every route/3 result.
  # Packets are "<action>:<key>:<payload>":
  #
  #   session:<key>:...   -> {:session, key}
  #   existing:<key>:...  -> {:existing, key}
  #   reply:<key>:...     -> {:reply, "pong"}
  #   anything else       -> :drop

  alias Heliostat.Transports.UDP

  @behaviour Heliostat.Transport

  @impl true
  def route(data, _peer, _state) do
    case String.split(data, ":", parts: 3) do
      ["session", key, _payload] -> {:session, key}
      ["existing", key, _payload] -> {:existing, key}
      ["reply", _key, _payload] -> {:reply, "pong"}
      _ -> :drop
    end
  end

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
  defdelegate secure?(), to: UDP
end

defmodule Heliostat.ReceiverTest do
  use ExUnit.Case, async: true

  alias Heliostat.{Receiver, Server, SocketPool}
  alias Heliostat.Transports.UDP

  defp start_server(opts \\ []) do
    opts =
      Keyword.merge(
        [
          port: 0,
          num_sockets: 1,
          transport_module: Heliostat.RoutedUDP,
          handler_module: Heliostat.TestHandler,
          handler_options: [test_pid: self()]
        ],
        opts
      )

    server = start_supervised!({Heliostat, opts})
    {_ip, port} = server |> Server.socket_pool() |> SocketPool.local_info()
    {server, port}
  end

  defp client do
    {:ok, client} = UDP.open_socket(0, [])
    client
  end

  defp send_packet(client, port, data), do: :ok = UDP.send(client, {{127, 0, 0, 1}, port}, data)

  defp sessions(server) do
    server
    |> Server.handler_supervisor()
    |> DynamicSupervisor.count_children()
    |> Map.get(:active)
  end

  test "{:session, key} starts one session per key, whatever address the packets come from" do
    {server, port} = start_server()
    first = client()
    second = client()

    send_packet(first, port, "session:a:one")
    assert {:ok, {_, ^port, "1:session:a:one"}} = UDP.recv(first, 0, 1000)

    # Same key from another address: the same session gets it, and replies
    # to the address it started with
    send_packet(second, port, "session:a:two")
    assert {:ok, {_, ^port, "2:session:a:two"}} = UDP.recv(first, 0, 1000)

    assert sessions(server) == 1
  end

  test "{:existing, key} reaches a running session" do
    {_server, port} = start_server()
    client = client()

    send_packet(client, port, "session:a:one")
    assert {:ok, {_, ^port, "1:session:a:one"}} = UDP.recv(client, 0, 1000)

    send_packet(client, port, "existing:a:two")
    assert {:ok, {_, ^port, "2:existing:a:two"}} = UDP.recv(client, 0, 1000)
  end

  test "{:existing, key} never starts a session" do
    {server, port} = start_server()
    client = client()

    send_packet(client, port, "existing:b:hello")

    assert {:error, :timeout} = UDP.recv(client, 0, 200)
    refute_received {:handler, _, {:session, _}}
    assert sessions(server) == 0
  end

  test "{:reply, data} answers the sender without a session" do
    {server, port} = start_server()
    client = client()

    send_packet(client, port, "reply:_:ping")

    assert {:ok, {_, ^port, "pong"}} = UDP.recv(client, 0, 1000)
    assert sessions(server) == 0
  end

  test ":drop ignores the packet" do
    {server, port} = start_server()
    client = client()

    send_packet(client, port, "garbage")

    assert {:error, :timeout} = UDP.recv(client, 0, 200)
    assert sessions(server) == 0
  end

  test ":max_new_sessions_per_ip caps the sessions an address starts each second" do
    {server, port} = start_server(max_new_sessions_per_ip: 2)
    client = client()

    send_packet(client, port, "session:a:one")
    assert {:ok, {_, ^port, "1:session:a:one"}} = UDP.recv(client, 0, 1000)
    send_packet(client, port, "session:b:one")
    assert {:ok, {_, ^port, "1:session:b:one"}} = UDP.recv(client, 0, 1000)

    # A third from the same address is over the limit, even from another port
    send_packet(client(), port, "session:c:one")

    # Existing sessions still get their packets. One receiver handles packets
    # in order, so the reply also means "c" was already turned away
    send_packet(client, port, "session:a:two")
    assert {:ok, {_, ^port, "2:session:a:two"}} = UDP.recv(client, 0, 1000)
    assert sessions(server) == 2

    # The next second allows new ones again
    Process.sleep(1_100)
    send_packet(client, port, "session:c:two")
    assert {:ok, {_, ^port, "1:session:c:two"}} = UDP.recv(client, 0, 1000)
  end

  test "every socket gets a receiver" do
    {server, _port} = start_server(num_sockets: 3)

    children = server |> Server.listener_pool() |> Supervisor.which_children()

    assert length(children) == 3
    assert Enum.all?(children, &match?({{Receiver, _}, _, _, _}, &1))
  end
end
