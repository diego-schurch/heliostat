defmodule Heliostat.Handler do
  @moduledoc """
  The behaviour for your application's side of a Heliostat server, modeled on
  `ThousandIsland.Handler`.

  Each client gets a **session**: one process running your handler. In the
  `:datagram` and `:multiplexed` modes a session is keyed by what the transport's
  `c:Heliostat.Transport.route/2` returns; in the `:connection` mode it is the
  client's DTLS connection. See `Heliostat.Transport` for the modes.

  1. `c:handle_session/2` runs when the session starts, with
     `:handler_options` as state. In the `:connection` mode this is after the handshake.
  2. `c:handle_packet/3` runs for every packet from the client.
  3. The session ends with one of:
     * `c:handle_close/2` - a callback returned `{:close, state}`, or the
       client closed its connection (`:connection` mode)
     * `c:handle_timeout/2` - no packet for `:session_timeout` ms
     * `c:handle_error/3` - a callback returned `{:error, reason, state}`, the
       process crashed, or the handshake failed (`{:handshake, reason}`)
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

  @typedoc "A one-shot timeout, or `{:persistent, timeout}` to change it for good."
  @type timeout_options :: timeout() | {:persistent, timeout()}

  @typedoc "Returned by `c:handle_session/2` and `c:handle_packet/3`."
  @type handler_result ::
          {:continue, state :: term()}
          | {:continue, state :: term(), timeout_options() | {:continue, term()}}
          | {:close, state :: term()}
          | {:error, term(), state :: term()}

  @doc "Called when a session starts. Defaults to `{:continue, state}`."
  @callback handle_session(session :: Heliostat.Session.t(), state :: term()) :: handler_result()

  @doc "Called for every packet from the client."
  @callback handle_packet(data :: binary(), session :: Heliostat.Session.t(), state :: term()) ::
              handler_result()

  @doc "Called when the session is closed. The return value is ignored."
  @callback handle_close(session :: Heliostat.Session.t(), state :: term()) :: term()

  @doc "Called when the session ends with an error. The return value is ignored."
  @callback handle_error(reason :: any(), session :: Heliostat.Session.t(), state :: term()) ::
              term()

  @doc "Called when the server stops. The return value is ignored."
  @callback handle_shutdown(session :: Heliostat.Session.t(), state :: term()) :: term()

  @doc """
  Called after `:session_timeout` ms without a packet. Other messages don't reset
  the timer. The return value is ignored.
  """
  @callback handle_timeout(session :: Heliostat.Session.t(), state :: term()) :: term()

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
               {atom(), Heliostat.Transport.session_key()} | nil}
            ) :: GenServer.on_start()
      def start_link({handler_options, genserver_options, session, registration}) do
        # Registering under the route key makes session start atomic. :connection
        # sessions aren't registered, since they own their socket
        options =
          case registration do
            {session_registry, key} ->
              Keyword.put(genserver_options, :name, {:via, Registry, {session_registry, key}})

            nil ->
              genserver_options
          end

        GenServer.start_link(__MODULE__, {handler_options, session}, options)
      end

      unquote(genserver_impl())
      unquote(handler_impl())
    end
  end

  @doc false
  def genserver_impl do
    quote do
      @impl GenServer
      def init({handler_options, session}) do
        # So terminate/2 runs on shutdown
        Process.flag(:trap_exit, true)

        if Heliostat.Session.owns_socket?(session) do
          # Wait for :heliostat_ready, sent once we own the socket
          {:ok, {session, handler_options}}
        else
          # Runs before the first packet message
          {:ok, {session, handler_options}, {:continue, :handle_session}}
        end
      end

      @impl GenServer
      def handle_continue(:handle_session, {%Heliostat.Session{} = session, state}) do
        session
        |> __MODULE__.handle_session(state)
        |> Heliostat.Handler.handle_continuation(session)
      end

      @impl GenServer
      def handle_info({:heliostat_packet, data}, {%Heliostat.Session{} = session, state}) do
        data
        |> __MODULE__.handle_packet(session, state)
        |> Heliostat.Handler.handle_continuation(session)
      end

      def handle_info({:heliostat_ready, timeout}, {%Heliostat.Session{} = session, state}) do
        case session.transport_module.handshake(session.socket, timeout) do
          {:ok, raw_socket} ->
            session = %{session | socket: raw_socket}
            {:noreply, {session, state}, {:continue, :handle_session}}

          {:error, reason} ->
            {:stop, {:shutdown, {:handshake, reason}}, {session, state}}
        end
      end

      def handle_info(
            {:ssl, raw_socket, data},
            {%Heliostat.Session{socket: raw_socket} = session, state}
          ) do
        data
        |> __MODULE__.handle_packet(session, state)
        |> Heliostat.Handler.handle_continuation(session)
      end

      def handle_info(
            {:ssl_closed, raw_socket},
            {%Heliostat.Session{socket: raw_socket} = session, state}
          ) do
        {:stop, {:shutdown, :peer_closed}, {session, state}}
      end

      def handle_info(
            {:ssl_error, raw_socket, reason},
            {%Heliostat.Session{socket: raw_socket} = session, state}
          ) do
        {:stop, reason, {session, state}}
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

      def terminate({:shutdown, {:handshake, reason}}, {%Heliostat.Session{} = session, state}) do
        _ = __MODULE__.handle_error({:handshake, reason}, session, state)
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
  @spec handle_continuation(handler_result(), Heliostat.Session.t()) ::
          {:noreply, {Heliostat.Session.t(), term()}}
          | {:noreply, {Heliostat.Session.t(), term()}, {:continue, term()}}
          | {:stop, term(), {Heliostat.Session.t(), term()}}
  def handle_continuation(result, session) do
    case result do
      {:continue, state} ->
        await_data(session)
        {:noreply, {arm_timer(session, session.read_timeout), state}}

      {:continue, state, {:continue, continue}} ->
        await_data(session)
        {:noreply, {arm_timer(session, session.read_timeout), state}, {:continue, continue}}

      {:continue, state, {:persistent, timeout}} ->
        await_data(session)
        session = %{session | read_timeout: timeout}
        {:noreply, {arm_timer(session, timeout), state}}

      {:continue, state, timeout} ->
        await_data(session)
        {:noreply, {arm_timer(session, timeout), state}}

      {:close, state} ->
        {:stop, {:shutdown, :local_closed}, {cancel_timer(session), state}}

      {:error, :timeout, state} ->
        {:stop, {:shutdown, :timeout}, {cancel_timer(session), state}}

      {:error, reason, state} ->
        {:stop, reason, {cancel_timer(session), state}}
    end
  end

  @doc false
  # Closes a socket the session owns (:connection mode); shared sockets belong to the pool
  @spec close_session(Heliostat.Session.t()) :: :ok
  def close_session(session) do
    if Heliostat.Session.owns_socket?(session) do
      _ = session.transport_module.close_socket(session.socket)
    end

    :ok
  end

  # Asks an owned socket (:connection mode) for its next packet; on shared sockets
  # packets come from receivers
  defp await_data(session) do
    if Heliostat.Session.owns_socket?(session) do
      _ = session.transport_module.setopts(session.socket, active: :once)
    end

    :ok
  end

  @doc false
  # The timer is lazy, so a packet may have moved the deadline since it was armed
  @spec check_deadline(Heliostat.Session.t()) ::
          {:timeout, Heliostat.Session.t()} | {:continue, Heliostat.Session.t()}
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

  # Packets only move the deadline; the timer re-checks it when it fires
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
