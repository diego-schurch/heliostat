defmodule Heliostat.Handler do
  @moduledoc """
  Defines the behaviour of the application layer of a Heliostat server, in the
  same spirit as `ThousandIsland.Handler`, adapted to UDP.

  UDP has no connections, so Heliostat keeps a **session** per client address
  instead: one handler process per `{address, port}`.

  The lifecycle of a session is:

  1. The first packet from a client starts a handler process and calls
     `c:handle_session/2` with the server's `handler_options` as state.
  2. Every packet from that client, the first one included, calls
     `c:handle_packet/3`.
  3. The session ends when:
     * a callback returns `{:close, state}`, which calls `c:handle_close/2`;
     * no packet arrives for `session_timeout` ms, which calls `c:handle_timeout/2`;
     * a callback returns `{:error, reason, state}` or the process crashes,
       which calls `c:handle_error/3`;
     * the server shuts down, which calls `c:handle_shutdown/2`.
  4. A later packet from the same client starts a new session.

  With a connection transport such as DTLS, a session is a connection instead:
  it starts when a client connects and the handshake succeeds, and it also ends
  when the client closes the connection, which calls `c:handle_close/2`. The
  handler owns the client's socket and closes it when the session ends. A
  failed handshake calls `c:handle_error/3` with `{:handshake, reason}`.

  The handler is a `GenServer`, so it can also receive messages from the rest
  of your application. In `GenServer` callbacks the state has the form
  `{socket, state}`:

      defmodule Echo do
        use Heliostat.Handler

        @impl Heliostat.Handler
        def handle_packet(data, socket, state) do
          Heliostat.Socket.send(socket, data)
          {:continue, state}
        end

        @impl GenServer
        def handle_info({:push, msg}, {socket, state}) do
          Heliostat.Socket.send(socket, msg)
          {:noreply, {socket, state}}
        end
      end

  Every packet from a client arrives in order in the same process, so state
  kept between packets is safe. Packets that arrive while a session is ending
  are dropped, as UDP allows.
  """

  @typedoc "The possible ways to set the session timeout when returning `:continue`"
  @type timeout_options :: timeout() | {:persistent, timeout()}

  @typedoc "The value returned by `c:handle_session/2` and `c:handle_packet/3`"
  @type handler_result ::
          {:continue, state :: term()}
          | {:continue, state :: term(), timeout_options() | {:continue, term()}}
          | {:close, state :: term()}
          | {:error, term(), state :: term()}

  @doc """
  Called when the first packet of a session arrives, before `c:handle_packet/3`
  runs for it.

  Returning `{:continue, state, timeout}` sets the idle timeout until the next
  packet only; `{:continue, state, {:persistent, timeout}}` replaces the
  session's timeout for all later packets.
  """
  @callback handle_session(socket :: Heliostat.Socket.t(), state :: term()) :: handler_result()

  @doc "Called for every packet the client sends, including the first one."
  @callback handle_packet(data :: binary(), socket :: Heliostat.Socket.t(), state :: term()) ::
              handler_result()

  @doc "Called when a callback returned `{:close, state}`. The return value is ignored."
  @callback handle_close(socket :: Heliostat.Socket.t(), state :: term()) :: term()

  @doc """
  Called when a callback returned `{:error, reason, state}` or the handler
  crashed. The return value is ignored.
  """
  @callback handle_error(reason :: any(), socket :: Heliostat.Socket.t(), state :: term()) ::
              term()

  @doc "Called when the server is shutting down. The return value is ignored."
  @callback handle_shutdown(socket :: Heliostat.Socket.t(), state :: term()) :: term()

  @doc """
  Called when no packet arrived from the client for the session timeout.
  Messages from other processes don't reset the timeout. The return value is
  ignored.
  """
  @callback handle_timeout(socket :: Heliostat.Socket.t(), state :: term()) :: term()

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
      @spec start_link({term(), GenServer.options(), Heliostat.Socket.t(), atom() | nil}) ::
              GenServer.on_start()
      def start_link({handler_options, genserver_options, socket, registry}) do
        # Registering through the name makes starting a UDP session atomic: if
        # two receivers race for the same client, the second gets :already_started.
        # Connection sessions (DTLS) have their own socket and no registry
        options =
          if registry do
            Keyword.put(genserver_options, :name, {:via, Registry, {registry, socket.peer}})
          else
            genserver_options
          end

        GenServer.start_link(__MODULE__, {handler_options, socket}, options)
      end

      unquote(genserver_impl())
      unquote(handler_impl())
    end
  end

  @doc false
  def genserver_impl do
    quote do
      @impl GenServer
      def init({handler_options, socket}) do
        # So terminate/2 runs, and handle_shutdown/2 is called, on server shutdown
        Process.flag(:trap_exit, true)

        if Heliostat.Socket.connection_oriented?(socket) do
          # Wait for :heliostat_ready, sent once this process owns the socket
          {:ok, {socket, handler_options}}
        else
          # The continue runs before any message, so the session starts before
          # its first packet is handled
          {:ok, {socket, handler_options}, {:continue, :handle_session}}
        end
      end

      @impl GenServer
      def handle_continue(:handle_session, {%Heliostat.Socket{} = socket, state}) do
        socket
        |> __MODULE__.handle_session(state)
        |> Heliostat.Handler.handle_continuation(socket)
      end

      @impl GenServer
      def handle_info({:heliostat_packet, data}, {%Heliostat.Socket{} = socket, state}) do
        data
        |> __MODULE__.handle_packet(socket, state)
        |> Heliostat.Handler.handle_continuation(socket)
      end

      def handle_info({:heliostat_ready, timeout}, {%Heliostat.Socket{} = socket, state}) do
        case socket.transport_module.handshake(socket.socket, timeout) do
          {:ok, raw_socket} ->
            socket = %{socket | socket: raw_socket}
            {:noreply, {socket, state}, {:continue, :handle_session}}

          {:error, reason} ->
            {:stop, {:shutdown, {:handshake, reason}}, {socket, state}}
        end
      end

      def handle_info(
            {:ssl, raw_socket, data},
            {%Heliostat.Socket{socket: raw_socket} = socket, state}
          ) do
        data
        |> __MODULE__.handle_packet(socket, state)
        |> Heliostat.Handler.handle_continuation(socket)
      end

      def handle_info(
            {:ssl_closed, raw_socket},
            {%Heliostat.Socket{socket: raw_socket} = socket, state}
          ) do
        {:stop, {:shutdown, :peer_closed}, {socket, state}}
      end

      def handle_info(
            {:ssl_error, raw_socket, reason},
            {%Heliostat.Socket{socket: raw_socket} = socket, state}
          ) do
        {:stop, reason, {socket, state}}
      end

      def handle_info(:heliostat_timeout, {%Heliostat.Socket{} = socket, state}) do
        case Heliostat.Handler.check_deadline(socket) do
          {:timeout, socket} -> {:stop, {:shutdown, :timeout}, {socket, state}}
          {:continue, socket} -> {:noreply, {socket, state}}
        end
      end

      @impl GenServer
      def terminate({:shutdown, :timeout}, {%Heliostat.Socket{} = socket, state}) do
        _ = __MODULE__.handle_timeout(socket, state)
        Heliostat.Handler.close_session(socket)
      end

      def terminate({:shutdown, reason}, {%Heliostat.Socket{} = socket, state})
          when reason in [:local_closed, :peer_closed] do
        _ = __MODULE__.handle_close(socket, state)
        Heliostat.Handler.close_session(socket)
      end

      def terminate({:shutdown, {:handshake, reason}}, {%Heliostat.Socket{} = socket, state}) do
        _ = __MODULE__.handle_error({:handshake, reason}, socket, state)
        Heliostat.Handler.close_session(socket)
      end

      def terminate(:shutdown, {%Heliostat.Socket{} = socket, state}) do
        _ = __MODULE__.handle_shutdown(socket, state)
        Heliostat.Handler.close_session(socket)
      end

      def terminate(reason, {%Heliostat.Socket{} = socket, state}) do
        _ = __MODULE__.handle_error(reason, socket, state)
        Heliostat.Handler.close_session(socket)
      end

      def terminate(_reason, _state), do: :ok
    end
  end

  @doc false
  def handler_impl do
    quote do
      @impl Heliostat.Handler
      def handle_session(_socket, state), do: {:continue, state}

      @impl Heliostat.Handler
      def handle_packet(_data, _socket, state), do: {:continue, state}

      @impl Heliostat.Handler
      def handle_close(_socket, _state), do: :ok

      @impl Heliostat.Handler
      def handle_error(_reason, _socket, _state), do: :ok

      @impl Heliostat.Handler
      def handle_shutdown(_socket, _state), do: :ok

      @impl Heliostat.Handler
      def handle_timeout(_socket, _state), do: :ok

      defoverridable Heliostat.Handler
    end
  end

  @doc false
  @spec handle_continuation(handler_result(), Heliostat.Socket.t()) ::
          {:noreply, {Heliostat.Socket.t(), term()}}
          | {:noreply, {Heliostat.Socket.t(), term()}, {:continue, term()}}
          | {:stop, term(), {Heliostat.Socket.t(), term()}}
  def handle_continuation(result, socket) do
    case result do
      {:continue, state} ->
        await_data(socket)
        {:noreply, {arm_timer(socket, socket.read_timeout), state}}

      {:continue, state, {:continue, continue}} ->
        await_data(socket)
        {:noreply, {arm_timer(socket, socket.read_timeout), state}, {:continue, continue}}

      {:continue, state, {:persistent, timeout}} ->
        await_data(socket)
        socket = %{socket | read_timeout: timeout}
        {:noreply, {arm_timer(socket, timeout), state}}

      {:continue, state, timeout} ->
        await_data(socket)
        {:noreply, {arm_timer(socket, timeout), state}}

      {:close, state} ->
        {:stop, {:shutdown, :local_closed}, {cancel_timer(socket), state}}

      {:error, :timeout, state} ->
        {:stop, {:shutdown, :timeout}, {cancel_timer(socket), state}}

      {:error, reason, state} ->
        {:stop, reason, {cancel_timer(socket), state}}
    end
  end

  @doc false
  # Closes the session's socket if the session owns it (DTLS). A UDP session
  # shares the server's socket, which the socket pool owns, so it's left open
  @spec close_session(Heliostat.Socket.t()) :: :ok
  def close_session(socket) do
    if Heliostat.Socket.connection_oriented?(socket) do
      _ = socket.transport_module.close(socket.socket)
    end

    :ok
  end

  # A connection socket delivers its next packet as a message only after
  # active: :once is set again. UDP packets come from the receivers instead
  defp await_data(socket) do
    if Heliostat.Socket.connection_oriented?(socket) do
      _ = socket.transport_module.setopts(socket.socket, active: :once)
    end

    :ok
  end

  @doc false
  # Called when the timer fires. The timer is armed lazily (see arm_timer/2),
  # so a packet may have moved the deadline forward since it was armed
  @spec check_deadline(Heliostat.Socket.t()) ::
          {:timeout, Heliostat.Socket.t()} | {:continue, Heliostat.Socket.t()}
  def check_deadline(%{read_deadline: nil} = socket) do
    # The timeout has since been set to :infinity
    {:continue, %{socket | read_timer: nil, timer_deadline: nil}}
  end

  def check_deadline(socket) do
    now = System.monotonic_time(:millisecond)

    if now >= socket.read_deadline do
      {:timeout, socket}
    else
      remaining = socket.read_deadline - now
      timer = Process.send_after(self(), :heliostat_timeout, remaining)
      {:continue, %{socket | read_timer: timer, timer_deadline: socket.read_deadline}}
    end
  end

  # Each packet only moves the deadline; the armed timer re-checks it when it
  # fires. This keeps timer work off the per-packet path
  defp arm_timer(socket, :infinity), do: cancel_timer(socket)

  defp arm_timer(socket, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    cond do
      is_nil(socket.read_timer) ->
        timer = Process.send_after(self(), :heliostat_timeout, timeout)
        %{socket | read_deadline: deadline, read_timer: timer, timer_deadline: deadline}

      socket.timer_deadline <= deadline ->
        %{socket | read_deadline: deadline}

      true ->
        # The new deadline is sooner than the armed timer; re-arm it
        socket = cancel_timer(socket)
        timer = Process.send_after(self(), :heliostat_timeout, timeout)
        %{socket | read_deadline: deadline, read_timer: timer, timer_deadline: deadline}
    end
  end

  defp cancel_timer(%{read_timer: nil} = socket), do: %{socket | read_deadline: nil}

  defp cancel_timer(%{read_timer: timer} = socket) do
    _ = Process.cancel_timer(timer)

    # Drop a timeout message that was delivered before the cancel
    receive do
      :heliostat_timeout -> :ok
    after
      0 -> :ok
    end

    %{socket | read_timer: nil, read_deadline: nil, timer_deadline: nil}
  end
end
