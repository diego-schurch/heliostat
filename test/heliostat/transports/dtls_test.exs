defmodule Heliostat.Transports.DTLSTest do
  use ExUnit.Case, async: true

  alias Heliostat.Transports.DTLS

  setup_all do
    %{server_options: Heliostat.TestCerts.server_options()}
  end

  # Opens a listen socket and connects one client, returning the server's
  # handshaken socket for that client and the client's socket
  defp connect(server_options) do
    {:ok, listen} = DTLS.open_socket(0, server_options)
    {:ok, {_, port}} = DTLS.sockname(listen)
    test = self()

    client =
      Task.async(fn ->
        {:ok, socket} =
          :ssl.connect(
            {127, 0, 0, 1},
            port,
            [protocol: :dtls, mode: :binary, active: false, verify: :verify_none],
            5_000
          )

        # Hand the socket to the test process, so it outlives this task
        :ok = :ssl.controlling_process(socket, test)
        socket
      end)

    {:ok, accepted} = DTLS.accept(listen)
    {:ok, server} = DTLS.handshake(accepted, 5_000)
    client = Task.await(client)

    %{listen: listen, port: port, server: server, client: client}
  end

  test "is secure" do
    assert DTLS.secure?()
  end

  test "gives each client its own socket, so never routes packets" do
    assert DTLS.mode() == :connection
    assert DTLS.route("hello", {{127, 0, 0, 1}, 5000}) == :drop
  end

  test "accepts a client, completes the handshake and exchanges data", %{server_options: opts} do
    %{server: server, client: client} = connect(opts)

    :ok = :ssl.send(client, "ping")
    assert {:ok, "ping"} = DTLS.recv(server, 0, 1_000)

    # The destination is ignored, since the socket belongs to one client
    :ok = DTLS.send(server, :ignored, "pong")
    assert {:ok, "pong"} = :ssl.recv(client, 0, 1_000)
  end

  test "reports the client's address and the connection details", %{server_options: opts} do
    %{server: server, client: client, port: port} = connect(opts)
    {:ok, {_, client_port}} = :ssl.sockname(client)

    assert {:ok, {{127, 0, 0, 1}, ^client_port}} = DTLS.peername(server)
    assert {:ok, {_, ^port}} = DTLS.sockname(server)
    assert {:ok, info} = DTLS.connection_information(server)
    assert info[:protocol] == :"dtlsv1.2"
  end

  test "has no peer certificate when the client sends none", %{server_options: opts} do
    %{server: server} = connect(opts)

    assert {:error, :no_peercert} = DTLS.peercert(server)
  end

  test "forces binary mode and rejects changing it", %{server_options: opts} do
    {:ok, listen} = DTLS.open_socket(0, [mode: :list] ++ opts)

    assert {:ok, [mode: :binary]} = DTLS.getopts(listen, [:mode])
    assert {:error, :einval} = DTLS.setopts(listen, mode: :list)
    assert :ok = DTLS.setopts(listen, active: false)
  end

  test "only one listen socket can be open per port", %{server_options: opts} do
    {:ok, listen} = DTLS.open_socket(0, opts)
    {:ok, {_, port}} = DTLS.sockname(listen)

    assert {:error, :already_listening} = DTLS.open_socket(port, opts)
  end

  test "transfers a client socket to another process", %{server_options: opts} do
    %{server: server, client: client} = connect(opts)
    test = self()

    owner =
      spawn(fn ->
        receive do
          :go -> send(test, {:received, DTLS.recv(server, 0, 1_000)})
        end
      end)

    :ok = DTLS.controlling_process(server, owner)
    :ok = :ssl.send(client, "hello")
    send(owner, :go)

    assert_receive {:received, {:ok, "hello"}}
  end

  test "close_socket closes the socket", %{server_options: opts} do
    {:ok, listen} = DTLS.open_socket(0, opts)

    assert :ok = DTLS.close_socket(listen)
    assert {:error, _} = DTLS.sockname(listen)
  end
end
