defmodule Heliostat.Handler do
  @moduledoc """
  The behaviour for your application's side of a Heliostat server, modeled on
  `ThousandIsland.Handler`.

  Each client gets a **session**: one process running your handler, keyed by
  what the transport's `c:Heliostat.Transport.route/3` returns (for UDP, the
  client's address).

  1. `c:handle_session/2` runs when the session starts, with
     `:handler_options` as state. With a session protocol such as DTLS this is
     after the handshake.
  2. `c:handle_packet/3` runs for every packet from the client, decrypted when
     the transport encrypts.
  3. The session ends with one of:
     * `c:handle_close/2` - a callback returned `{:close, state}`, or, with a
       session protocol, the client or the protocol closed the session
     * `c:handle_timeout/2` - no packet for `:session_timeout` ms
     * `c:handle_error/3` - a callback returned `{:error, reason, state}`, the
       process crashed, the handshake failed (`{:handshake, reason}`) or the
       session protocol failed (`{:protocol, reason}`). Returning
       `{:error, reason, state}` logs nothing: the process exits with
       `{:shutdown, {:error, reason}}`, so log in `c:handle_error/3` if you
       want a record. A raise in a callback still logs a crash report.
     * `c:handle_shutdown/2` - the server is stopping

  The handler is a `GenServer`, so it can take other messages too. In
  `GenServer` callbacks the state is `{session, state}`:

  ```elixir
  defmodule Echo do
    use Heliostat.Handler

    @impl Heliostat.Handler
    def handle_packet(data, session, state) do
      Heliostat.Session.send(session, data)
      {:continue, state}
    end

    @impl GenServer
    def handle_info({:push, msg}, {session, state}) do
      Heliostat.Session.send(session, msg)
      {:noreply, {session, state}}
    end
  end
  ```
  """

  alias Heliostat.Session

  @typedoc "A one-shot timeout, or `{:persistent, timeout}` to change it for good."
  @type timeout_options :: timeout() | {:persistent, timeout()}

  @typedoc "Returned by `c:handle_session/2` and `c:handle_packet/3`."
  @type handler_result ::
          {:continue, state :: term()}
          | {:continue, state :: term(), timeout_options() | {:continue, term()}}
          | {:close, state :: term()}
          | {:error, term(), state :: term()}

  @typedoc "A `GenServer` callback's return value, with the handler's `{session, state}`."
  @type genserver_result ::
          {:noreply, {Session.t(), term()}}
          | {:noreply, {Session.t(), term()}, {:continue, term()}}
          | {:stop, term(), {Session.t(), term()}}

  @doc "Called when a session starts. Defaults to `{:continue, state}`."
  @callback handle_session(session :: Session.t(), state :: term()) :: handler_result()

  @doc "Called for every packet from the client."
  @callback handle_packet(data :: binary(), session :: Session.t(), state :: term()) ::
              handler_result()

  @doc "Called when the session is closed. The return value is ignored."
  @callback handle_close(session :: Session.t(), state :: term()) :: term()

  @doc "Called when the session ends with an error. The return value is ignored."
  @callback handle_error(reason :: any(), session :: Session.t(), state :: term()) :: term()

  @doc "Called when the server stops. The return value is ignored."
  @callback handle_shutdown(session :: Session.t(), state :: term()) :: term()

  @doc """
  Called after `:session_timeout` ms without a packet. Other messages don't reset
  the timer. The return value is ignored.
  """
  @callback handle_timeout(session :: Session.t(), state :: term()) :: term()

  @optional_callbacks handle_session: 2,
                      handle_packet: 3,
                      handle_close: 2,
                      handle_error: 3,
                      handle_shutdown: 2,
                      handle_timeout: 2

  @spec __using__(any()) :: Macro.t()
  defmacro __using__(_opts) do
    quote location: :keep do
      @behaviour Heliostat.Handler

      use GenServer, restart: :temporary

      @doc false
      @spec start_link(
              {term(), GenServer.options(), Heliostat.Session.t(),
               {atom(), Heliostat.Transport.session_key()},
               {Heliostat.Transport.transport_state(), timeout()}}
            ) :: GenServer.on_start()
      def start_link(
            {handler_options, genserver_options, session, {session_registry, key}, protocol_args}
          ) do
        # Started by a receiver under the handler supervisor. Registering under the
        # route key makes session start atomic: a second start for
        # {{127, 0, 0, 1}, 50123} gets {:error, {:already_started, pid}}
        options = Keyword.put(genserver_options, :name, {:via, Registry, {session_registry, key}})
        GenServer.start_link(__MODULE__, {handler_options, session, protocol_args}, options)
      end

      unquote(genserver_impl())
      unquote(handler_impl())
    end
  end

  @doc false
  def genserver_impl do
    quote do
      @impl GenServer
      def init({handler_options, session, protocol_args}) do
        # So terminate/2 runs on shutdown
        Process.flag(:trap_exit, true)

        # Both run before the first packet message
        if Heliostat.Transport.session_protocol?(session.transport_module) do
          {:ok, {session, handler_options}, {:continue, {:heliostat_protocol, protocol_args}}}
        else
          {:ok, {%{session | established: true}, handler_options}, {:continue, :handle_session}}
        end
      end

      @impl GenServer
      def handle_continue(:handle_session, {%Heliostat.Session{} = session, state}) do
        session
        |> __MODULE__.handle_session(state)
        |> Heliostat.Handler.handle_continuation(session)
      end

      def handle_continue({:heliostat_protocol, protocol_args}, {session, state}) do
        Heliostat.Handler.start_protocol(__MODULE__, protocol_args, session, state)
      end

      def handle_continue({:heliostat_resume, continue, actions}, {session, state}) do
        Heliostat.Handler.resume_actions(__MODULE__, continue, actions, session, state)
      end

      @impl GenServer
      def handle_info(
            {:heliostat_packet, data},
            {%Heliostat.Session{protocol: nil} = session, state}
          ) do
        data
        |> __MODULE__.handle_packet(session, state)
        |> Heliostat.Handler.handle_continuation(session)
      end

      def handle_info({:heliostat_packet, data}, {%Heliostat.Session{} = session, state}) do
        Heliostat.Handler.protocol_recv(__MODULE__, data, session, state)
      end

      def handle_info({:heliostat_protocol_timer, token}, {%Heliostat.Session{} = session, state}) do
        Heliostat.Handler.protocol_timer(__MODULE__, token, session, state)
      end

      def handle_info(:heliostat_handshake_timeout, {%Heliostat.Session{} = session, state}) do
        if session.established do
          {:noreply, {session, state}}
        else
          {:stop, {:shutdown, {:handshake, :timeout}}, {session, state}}
        end
      end

      def handle_info(:heliostat_timeout, {%Heliostat.Session{} = session, state}) do
        case Heliostat.Handler.check_deadline(session) do
          {:timeout, session} -> {:stop, {:shutdown, :timeout}, {session, state}}
          {:continue, session} -> {:noreply, {session, state}}
        end
      end

      @impl GenServer
      def terminate({:shutdown, :timeout}, {%Heliostat.Session{} = session, state}) do
        _ = __MODULE__.handle_timeout(session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate({:shutdown, reason}, {%Heliostat.Session{} = session, state})
          when reason in [:local_closed, :peer_closed] do
        _ = __MODULE__.handle_close(session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate({:shutdown, {kind, reason}}, {%Heliostat.Session{} = session, state})
          when kind in [:handshake, :protocol] do
        _ = __MODULE__.handle_error({kind, reason}, session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate({:shutdown, {:error, reason}}, {%Heliostat.Session{} = session, state}) do
        _ = __MODULE__.handle_error(reason, session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate(:shutdown, {%Heliostat.Session{} = session, state}) do
        _ = __MODULE__.handle_shutdown(session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate(reason, {%Heliostat.Session{} = session, state}) do
        _ = __MODULE__.handle_error(reason, session, state)
        Heliostat.Handler.close_session(session)
      end

      def terminate(_reason, _state), do: :ok
    end
  end

  @doc false
  def handler_impl do
    quote do
      @impl Heliostat.Handler
      def handle_session(_session, state), do: {:continue, state}

      @impl Heliostat.Handler
      def handle_packet(_data, _session, state), do: {:continue, state}

      @impl Heliostat.Handler
      def handle_close(_session, _state), do: :ok

      @impl Heliostat.Handler
      def handle_error(_reason, _session, _state), do: :ok

      @impl Heliostat.Handler
      def handle_shutdown(_session, _state), do: :ok

      @impl Heliostat.Handler
      def handle_timeout(_session, _state), do: :ok

      defoverridable Heliostat.Handler
    end
  end

  @doc false
  # Turns a callback's result into a GenServer result, re-arming the idle timer:
  #   {:continue, state}       -> {:noreply, ...}, timer reset to read_timeout
  #   {:continue, state, 50}   -> {:noreply, ...}, 50 ms for the next packet only
  #   {:close, state}          -> {:stop, {:shutdown, :local_closed}, ...}
  #   {:error, :boom, state}   -> {:stop, {:shutdown, {:error, :boom}}, ...}
  # A shutdown reason, so OTP logs no crash report: handle_error/3 has the
  # error, and a raise in a callback still logs one. Wrapped in {:error, _}
  # so a reason like :local_closed can't pass for a close.
  @spec handle_continuation(handler_result(), Session.t()) :: genserver_result()
  def handle_continuation(result, session) do
    case result do
      {:continue, state} ->
        {:noreply, {arm_timer(session, session.read_timeout), state}}

      {:continue, state, {:continue, continue}} ->
        {:noreply, {arm_timer(session, session.read_timeout), state}, {:continue, continue}}

      {:continue, state, {:persistent, timeout}} ->
        session = %{session | read_timeout: timeout}
        {:noreply, {arm_timer(session, timeout), state}}

      {:continue, state, timeout} ->
        {:noreply, {arm_timer(session, timeout), state}}

      {:close, state} ->
        {:stop, {:shutdown, :local_closed}, {cancel_timer(session), state}}

      {:error, :timeout, state} ->
        {:stop, {:shutdown, :timeout}, {cancel_timer(session), state}}

      {:error, reason, state} ->
        {:stop, {:shutdown, {:error, reason}}, {cancel_timer(session), state}}
    end
  end

  @doc false
  # Sends what the session protocol needs to close, such as a DTLS alert.
  # Plain UDP sessions have nothing to send
  @spec close_session(Session.t()) :: :ok
  def close_session(%Session{protocol: nil}), do: :ok

  def close_session(%Session{} = session) do
    _ = Session.send_datagrams(session, session.transport_module.session_close(session.protocol))
    :ok
  end

  # Session protocols

  @doc false
  # Starts the session's protocol and its handshake timeout:
  #   session_init ok    -> runs its actions, e.g. [{:send, hello}, {:timer, 1_000}]
  #   session_init error -> {:stop, {:shutdown, {:handshake, reason}}, ...}
  @spec start_protocol(module(), {term(), timeout()}, Session.t(), term()) :: genserver_result()
  def start_protocol(module, {transport_state, handshake_timeout}, session, state) do
    case session.transport_module.session_init(session.peer, transport_state) do
      {:ok, actions, protocol} ->
        session = %{session | protocol: protocol, handshake_timer: timer(handshake_timeout)}
        run_actions(module, actions, session, state)

      {:error, reason} ->
        {:stop, {:shutdown, {:handshake, reason}}, {session, state}}
    end
  end

  @doc false
  # Passes a datagram to the protocol and runs the actions it returns:
  #   handshake packet -> [{:send, reply}, :established]
  #   app data         -> [{:data, "hi"}], which reaches handle_packet/3
  @spec protocol_recv(module(), binary(), Session.t(), term()) :: genserver_result()
  def protocol_recv(module, data, session, state) do
    case session.transport_module.session_recv(data, session.protocol) do
      {:ok, actions, protocol} ->
        run_actions(module, actions, %{session | protocol: protocol}, state)

      {:error, reason} ->
        {:stop, protocol_error(session, reason), {session, state}}
    end
  end

  @doc false
  # Runs the protocol's timer, e.g. to retransmit a lost handshake packet.
  # A timer replaced or cancelled since it was armed carries an old token, and is ignored
  @spec protocol_timer(module(), reference(), Session.t(), term()) :: genserver_result()
  def protocol_timer(module, token, %Session{protocol_timer: {_timer, token}} = session, state) do
    session = %{session | protocol_timer: nil}

    case session.transport_module.session_timer(session.protocol) do
      {:ok, actions, protocol} ->
        run_actions(module, actions, %{session | protocol: protocol}, state)

      {:error, reason} ->
        {:stop, protocol_error(session, reason), {session, state}}
    end
  end

  def protocol_timer(_module, _token, session, state), do: {:noreply, {session, state}}

  @doc false
  # Carries out a protocol's actions in order. A handler callback that returns
  # {:continue, term} pauses them: its handle_continue runs first, then the rest:
  #   [:established, {:data, "hi"}] -> handle_session/2, then handle_packet/3
  @spec run_actions(module(), [Heliostat.Transport.action()], Session.t(), term()) ::
          genserver_result()
  def run_actions(_module, [], session, state), do: {:noreply, {session, state}}

  def run_actions(module, [action | actions], session, state) do
    case run_action(module, action, session, state) do
      {:noreply, {session, state}} ->
        run_actions(module, actions, session, state)

      {:noreply, {session, state}, {:continue, continue}} when actions != [] ->
        {:noreply, {session, state}, {:continue, {:heliostat_resume, continue, actions}}}

      other ->
        other
    end
  end

  @doc false
  # Runs the paused handle_continue, then the remaining actions
  @spec resume_actions(module(), term(), [Heliostat.Transport.action()], Session.t(), term()) ::
          genserver_result()
  def resume_actions(module, continue, actions, session, state) do
    case module.handle_continue(continue, {session, state}) do
      {:noreply, {session, state}, {:continue, continue}} ->
        {:noreply, {session, state}, {:continue, {:heliostat_resume, continue, actions}}}

      {:noreply, {session, state}, _timeout_or_hibernate} ->
        run_actions(module, actions, session, state)

      {:noreply, {session, state}} ->
        run_actions(module, actions, session, state)

      stop ->
        stop
    end
  end

  # One action from the protocol:
  #   {:send, datagram} -> sent to the client
  #   {:timer, 1_000}   -> session_timer/1 runs in 1 s ({:timer, :cancel} stops it)
  #   :established      -> handshake done, handle_session/2 runs
  #   {:data, "hi"}     -> handle_packet/3 runs
  #   {:closed, reason} -> the session ends (see the clauses below)
  defp run_action(_module, {:send, datagram}, session, state) do
    # Best effort, like any datagram
    _ = session.transport_module.send(session.socket, session.peer, datagram)
    {:noreply, {session, state}}
  end

  defp run_action(_module, {:timer, ms}, session, state) do
    {:noreply, {set_protocol_timer(session, ms), state}}
  end

  # Only the first counts, so handle_session runs once
  defp run_action(_module, :established, %Session{established: true} = session, state),
    do: {:noreply, {session, state}}

  defp run_action(module, :established, session, state) do
    _ = cancel(session.handshake_timer)
    session = %{session | established: true, handshake_timer: nil}

    session
    |> module.handle_session(state)
    |> handle_continuation(session)
  end

  defp run_action(module, {:data, data}, %Session{established: true} = session, state) do
    data
    |> module.handle_packet(session, state)
    |> handle_continuation(session)
  end

  # Data can't arrive before the handshake ends; drop it if a protocol sends some
  defp run_action(_module, {:data, _data}, session, state), do: {:noreply, {session, state}}

  # The protocol ended the session. Closing, by the client or by the protocol,
  # reaches handle_close; an error reaches handle_error, as a handshake error
  # before :established and a protocol error after:
  #   {:closed, :peer_closed}            -> {:shutdown, :peer_closed}
  #   {:closed, {:error, :bad_record_mac}} -> {:shutdown, {:handshake, :bad_record_mac}}
  defp run_action(_module, {:closed, reason}, session, state)
       when reason in [:local_closed, :peer_closed] do
    {:stop, {:shutdown, reason}, {cancel_timer(session), state}}
  end

  defp run_action(_module, {:closed, {:error, reason}}, session, state) do
    {:stop, protocol_error(session, reason), {cancel_timer(session), state}}
  end

  # Errors before the handshake ends are handshake errors:
  #   {:shutdown, {:handshake, :bad_cookie}} | {:shutdown, {:protocol, :bad_record_mac}}
  defp protocol_error(%Session{established: false}, reason), do: {:shutdown, {:handshake, reason}}
  defp protocol_error(%Session{}, reason), do: {:shutdown, {:protocol, reason}}

  # Replaces the protocol timer; a new token makes the old one's message ignored
  defp set_protocol_timer(session, ms) do
    _ =
      case session.protocol_timer do
        {timer, _token} -> cancel(timer)
        nil -> :ok
      end

    case ms do
      :cancel ->
        %{session | protocol_timer: nil}

      ms ->
        token = make_ref()
        timer = Process.send_after(self(), {:heliostat_protocol_timer, token}, ms)
        %{session | protocol_timer: {timer, token}}
    end
  end

  # The handshake timer: timer(15_000) #=> reference, timer(:infinity) #=> nil
  defp timer(:infinity), do: nil
  defp timer(ms), do: Process.send_after(self(), :heliostat_handshake_timeout, ms)

  defp cancel(nil), do: :ok
  defp cancel(timer), do: _ = Process.cancel_timer(timer)

  # The idle timer

  @doc false
  # Runs when the idle timer fires. The timer is lazy, so a packet may have moved
  # the deadline since it was armed:
  #   deadline passed -> {:timeout, session}
  #   deadline moved  -> {:continue, session}, timer re-armed for the time left
  @spec check_deadline(Session.t()) :: {:timeout, Session.t()} | {:continue, Session.t()}
  def check_deadline(%{read_deadline: nil} = session) do
    # The timeout has since been set to :infinity
    {:continue, %{session | read_timer: nil, timer_deadline: nil}}
  end

  def check_deadline(session) do
    now = System.monotonic_time(:millisecond)

    if now >= session.read_deadline do
      {:timeout, session}
    else
      remaining = session.read_deadline - now
      timer = Process.send_after(self(), :heliostat_timeout, remaining)
      {:continue, %{session | read_timer: timer, timer_deadline: session.read_deadline}}
    end
  end

  # Packets only move the deadline; the timer re-checks it when it fires.
  # With a 60 s timeout and a packet every second, one timer is armed, not 60
  defp arm_timer(session, :infinity), do: cancel_timer(session)

  defp arm_timer(session, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    cond do
      is_nil(session.read_timer) ->
        timer = Process.send_after(self(), :heliostat_timeout, timeout)
        %{session | read_deadline: deadline, read_timer: timer, timer_deadline: deadline}

      session.timer_deadline <= deadline ->
        %{session | read_deadline: deadline}

      true ->
        # The new deadline is sooner than the armed timer; re-arm it
        session = cancel_timer(session)
        timer = Process.send_after(self(), :heliostat_timeout, timeout)
        %{session | read_deadline: deadline, read_timer: timer, timer_deadline: deadline}
    end
  end

  # Stops the idle timer, e.g. when the session closes or its timeout is :infinity
  defp cancel_timer(%{read_timer: nil} = session), do: %{session | read_deadline: nil}

  defp cancel_timer(%{read_timer: timer} = session) do
    _ = Process.cancel_timer(timer)

    # Drop a timeout message that was delivered before the cancel
    receive do
      :heliostat_timeout -> :ok
    after
      0 -> :ok
    end

    %{session | read_timer: nil, read_deadline: nil, timer_deadline: nil}
  end
end
