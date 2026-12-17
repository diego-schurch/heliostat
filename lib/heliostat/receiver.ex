defmodule Heliostat.Receiver do
  @moduledoc false
  # Reads packets from one socket and sends each to the session the
  # transport's route/3 names. One receiver per socket, since a second
  # concurrent recv gets :ealready.
  #
  # Each receiver also counts the sessions it starts per IP address in
  # one-second windows, for :max_new_sessions_per_ip

  use Task, restart: :permanent

  @retry_delay 10
  @window_ms 1_000

  alias Heliostat.{ServerConfig, SocketPool}

  # Started by ListenerPoolSupervisor, one per socket:
  #   start_link({server_pid, config, 1})
  @spec start_link({pid(), ServerConfig.t(), pos_integer()}) :: {:ok, pid()}
  def start_link({server, %ServerConfig{} = config, id}) do
    Task.start_link(__MODULE__, :run, [server, config, id])
  end

  # Looks up this receiver's socket (id 1 -> socket 1) and the handler
  # supervisor, then loops forever
  @spec run(pid(), ServerConfig.t(), pos_integer()) :: no_return()
  def run(server, %ServerConfig{} = config, id) do
    socket = server |> Heliostat.Server.socket_pool() |> SocketPool.socket_for(id)
    handler_supervisor = Heliostat.Server.handler_supervisor(server)

    loop(config, socket, handler_supervisor, new_limiter())
  end

  # Waits up to recv_timeout for a packet, handles it, and repeats:
  #   {:ok, {{1, 2, 3, 4}, 5000, "hi"}} -> dispatch
  #   {:error, :timeout}                -> nothing arrived, wait again
  #   {:error, :ealready}               -> another recv is pending, retry shortly
  #   {:error, :closed}                 -> exit, so the supervisor restarts us
  defp loop(config, socket, handler_supervisor, limiter) do
    limiter =
      case config.transport_module.recv(socket, 0, config.recv_timeout) do
        {:ok, {address, port, data}} ->
          dispatch(config, socket, handler_supervisor, {address, port}, data, limiter)

        {:error, :timeout} ->
          limiter

        {:error, :ealready} ->
          Process.sleep(@retry_delay)
          limiter

        {:error, reason} ->
          exit(reason)
      end

    loop(config, socket, handler_supervisor, limiter)
  end

  # Asks the transport which session the packet belongs to, then delivers it:
  #   {:session, key}  -> to the key's session, starting it if new
  #   {:existing, key} -> to the key's session only, never starting one
  #   {:reply, "pong"} -> answered directly, no session involved
  #   :drop            -> ignored
  defp dispatch(config, socket, handler_supervisor, peer, data, limiter) do
    case config.transport_module.route(data, peer, config.transport_state) do
      {:existing, key} ->
        with {:ok, pid} <- find_handler(config, key) do
          send(pid, {:heliostat_packet, data})
        end

        limiter

      {:session, key} ->
        case find_or_start_handler(config, socket, handler_supervisor, peer, key, limiter) do
          {:ok, pid, limiter} ->
            send(pid, {:heliostat_packet, data})
            limiter

          {:error, limiter} ->
            limiter
        end

      {:reply, reply} ->
        # Best effort, like any datagram
        _ = config.transport_module.send(socket, peer, reply)
        limiter

      :drop ->
        limiter
    end
  end

  # Finds the session registered under a key:
  #   find_handler(config, {{1, 2, 3, 4}, 5000}) #=> {:ok, pid} | :error
  # A packet for a session that has ended is dropped, as datagrams allow.
  # The Registry drops a dead session's key only once it handles the DOWN,
  # so a dead pid counts as no session: a new one can register over it.
  defp find_handler(config, key) do
    case Registry.lookup(config.session_registry, key) do
      [{pid, _}] -> if Process.alive?(pid), do: {:ok, pid}, else: :error
      [] -> :error
    end
  end

  # Returns the key's session, or starts one if the gate is open and the
  # peer is under its limit:
  #   existing session          -> {:ok, pid, limiter}
  #   new session started       -> {:ok, pid, limiter with the count + 1}
  #   suspended, limited, error -> {:error, limiter}
  defp find_or_start_handler(config, socket, handler_supervisor, peer, key, limiter) do
    with :error <- find_handler(config, key),
         # Suspended: drop packets that would start a session
         true <- Heliostat.SessionGate.open?(config.session_registry),
         {:ok, limiter} <- allow(limiter, peer, config.max_new_sessions_per_ip),
         {:ok, pid} <- start_handler(config, socket, handler_supervisor, peer, key) do
      {:ok, pid, limiter}
    else
      {:ok, pid} -> {:ok, pid, limiter}
      {:limited, limiter} -> {:error, limiter}
      _error -> {:error, limiter}
    end
  end

  # Sessions started per address in the current window:
  #   %{window_start: 1_000, counts: %{{1, 2, 3, 4} => 2}}
  defp new_limiter, do: %{window_start: System.monotonic_time(:millisecond), counts: %{}}

  # Allows a new session unless the address hit its max this window. With max 2:
  #   1st and 2nd from {1, 2, 3, 4} -> {:ok, limiter}
  #   3rd within the same second    -> {:limited, limiter}
  #   after the window resets       -> {:ok, limiter}
  # Counts per address, not port, so one host can't get around it with many ports
  defp allow(limiter, _peer, :infinity), do: {:ok, limiter}

  defp allow(limiter, {address, _port}, max) do
    now = System.monotonic_time(:millisecond)
    limiter = if now - limiter.window_start >= @window_ms, do: new_limiter(), else: limiter
    count = Map.get(limiter.counts, address, 0)

    if count < max do
      {:ok, %{limiter | counts: Map.put(limiter.counts, address, count + 1)}}
    else
      {:limited, limiter}
    end
  end

  # Starts a handler under the handler supervisor, registered under the key
  # so the next packet finds it:
  #   start_handler(config, socket, sup, {{1, 2, 3, 4}, 5000}, key) #=> {:ok, pid}
  defp start_handler(config, socket, handler_supervisor, peer, key) do
    session = Heliostat.Session.new(socket, config.transport_module, peer, config.session_timeout)

    args =
      {config.handler_options, config.genserver_options, session, {config.session_registry, key},
       {config.transport_state, config.handshake_timeout}}

    case DynamicSupervisor.start_child(handler_supervisor, {config.handler_module, args}) do
      {:ok, pid} -> {:ok, pid}
      # Another receiver won the race
      {:error, {:already_started, pid}} -> {:ok, pid}
      # Drop the packet, as datagrams allow
      {:error, _reason} -> :error
    end
  end
end
