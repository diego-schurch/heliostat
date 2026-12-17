defmodule Heliostat.MonkeyTest do
  # Random ("monkey") testing of sessions: several clients send random runs
  # of data packets and of packets that end their session ("close", "error",
  # "timeout"). A model says what each reply must be: the session's count
  # starts again at 1 after it ends. After every step:
  #
  #   * the reply is the one the model expects, from the server's port
  #   * a session that ended reported it, and its process is gone
  #   * the server runs one session per client whose session is alive
  #
  # Random but repeatable: :rand is seeded from ExUnit's seed, so
  # `mix test --seed N` replays a failure.
  use ExUnit.Case, async: true

  alias Heliostat.{Server, SocketPool}
  alias Heliostat.Transports.UDP

  @clients 3
  @runs 15
  @steps 30

  # Starts a server with the test handler; returns it, its port, and its
  # child id for stop_supervised/1.
  #
  #   start_server() #=> {server, 51234, #Reference<...>}
  defp start_server do
    opts = [
      port: 0,
      num_sockets: 2,
      session_timeout: 5_000,
      handler_module: Heliostat.TestHandler,
      handler_options: [test_pid: self()]
    ]

    id = make_ref()
    server = start_supervised!({Heliostat, opts}, id: id)
    {_ip, port} = server |> Server.socket_pool() |> SocketPool.local_info()
    {server, port, id}
  end

  # The number of sessions running. Counts live processes, not the
  # supervisor's children: the test sees a session's DOWN before the
  # supervisor has handled its EXIT, so for a moment a dead one is listed.
  #
  #   sessions(server) #=> 2
  defp sessions(server) do
    server
    |> Server.handler_supervisor()
    |> DynamicSupervisor.which_children()
    |> Enum.count(fn {_id, pid, _type, _modules} -> is_pid(pid) and Process.alive?(pid) end)
  end

  # One random step: a client and what it sends.
  #
  #   step() #=> {2, {:data, "x7"}} | {0, :close}
  defp step do
    client = :rand.uniform(@clients) - 1

    case :rand.uniform(10) do
      1 -> {client, :close}
      2 -> {client, :error}
      3 -> {client, :timeout}
      _ -> {client, {:data, data()}}
    end
  end

  # Random data that isn't one of the test handler's special packets.
  #
  #   data() #=> "d<random bytes>"
  defp data, do: "d" <> :crypto.strong_rand_bytes(:rand.uniform(300) - 1)

  # Sends one step and checks it against the model (each client's count, 0
  # when it has no session). Returns the new model.
  #
  #   run(%{socket: s, port: p}, %{0 => 2}, {0, {:data, "dx"}}) #=> %{0 => 3}
  defp run(%{port: port} = setup, model, {client, {:data, data}}) do
    socket = elem(setup.sockets, client)
    :ok = UDP.send(socket, {{127, 0, 0, 1}, port}, data)
    {:ok, {_ip, ^port, reply}} = UDP.recv(socket, 0, 2_000)

    count = Map.get(model, client, 0) + 1
    assert reply == "#{count}:#{data}"
    Map.put(model, client, count)
  end

  defp run(%{port: port} = setup, model, {client, ending}) do
    socket = elem(setup.sockets, client)
    :ok = UDP.send(socket, {{127, 0, 0, 1}, port}, Atom.to_string(ending))

    # The report comes from terminate/2; then wait for the process to go
    expected = %{close: :close, error: {:error, :boom}, timeout: :timeout}[ending]
    assert_receive {:handler, pid, ^expected}, 2_000
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 2_000

    Map.delete(model, client)
  end

  test "random runs of packets and endings keep every session's count right" do
    for _run <- 1..@runs do
      {server, port, id} = start_server()

      sockets =
        for _ <- 1..@clients do
          {:ok, socket} = UDP.open_socket(0, [])
          socket
        end

      setup = %{port: port, sockets: List.to_tuple(sockets)}

      Enum.reduce(1..@steps, %{}, fn _step, model ->
        model = run(setup, model, step())
        assert sessions(server) == map_size(model)
        model
      end)

      Enum.each(sockets, &UDP.close_socket/1)
      :ok = stop_supervised(id)
    end
  end
end
