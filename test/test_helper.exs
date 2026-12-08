defmodule Heliostat.TestHandler do
  @moduledoc false
  # Echoes packets back with a per-session count, and reports each callback to
  # the process in the `:test_pid` handler option.
  #
  # Special packets: "close" returns {:close, state}, "error" returns
  # {:error, :boom, state}, "short" sets a 50ms timeout for the next packet only.

  use Heliostat.Handler

  alias Heliostat.Socket

  @impl Heliostat.Handler
  def handle_session(socket, opts) do
    report(opts, {:session, socket.peer})
    {:continue, Map.new(opts) |> Map.put(:count, 0)}
  end

  @impl Heliostat.Handler
  def handle_packet("close", _socket, state), do: {:close, state}
  def handle_packet("error", _socket, state), do: {:error, :boom, state}

  def handle_packet("short", _socket, state), do: {:continue, state, 50}

  def handle_packet(data, socket, state) do
    count = state.count + 1
    Socket.send(socket, "#{count}:#{data}")
    {:continue, %{state | count: count}}
  end

  @impl Heliostat.Handler
  def handle_close(_socket, state), do: report(state, :close)

  @impl Heliostat.Handler
  def handle_error(reason, _socket, state), do: report(state, {:error, reason})

  @impl Heliostat.Handler
  def handle_shutdown(_socket, state), do: report(state, :shutdown)

  @impl Heliostat.Handler
  def handle_timeout(_socket, state), do: report(state, :timeout)

  @impl GenServer
  def handle_info({:push, msg}, {socket, state}) do
    Socket.send(socket, msg)
    {:noreply, {socket, state}}
  end

  defp report(state, event), do: send(state[:test_pid], {:handler, self(), event})
end

defmodule Heliostat.TestCerts do
  @moduledoc false
  # Server certificate options for DTLS tests, generated once per test run.
  # RSA, because test certificates with EC keys fail DTLS 1.2 signature negotiation

  def server_options do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        rsa = [key: {:rsa, 2048, 65_537}]

        %{server_config: options} =
          :public_key.pkix_test_data(%{
            server_chain: %{root: rsa, peer: rsa},
            client_chain: %{root: rsa, peer: rsa}
          })

        :persistent_term.put(__MODULE__, options)
        options

      options ->
        options
    end
  end
end

ExUnit.start()
