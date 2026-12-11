defmodule Heliostat.TestHandler do
  @moduledoc false
  # Echoes packets back with a per-session count, and reports each callback to
  # the process in the `:test_pid` handler option.
  #
  # Special packets: "close" returns {:close, state}, "error" returns
  # {:error, :boom, state}, "short" sets a 50ms timeout for the next packet only.

  use Heliostat.Handler

  alias Heliostat.Session

  @impl Heliostat.Handler
  def handle_session(session, opts) do
    report(opts, {:session, session.peer})
    {:continue, Map.new(opts) |> Map.put(:count, 0)}
  end

  @impl Heliostat.Handler
  def handle_packet("close", _session, state), do: {:close, state}
  def handle_packet("error", _session, state), do: {:error, :boom, state}

  def handle_packet("short", _session, state), do: {:continue, state, 50}

  def handle_packet(data, session, state) do
    count = state.count + 1
    Session.send(session, "#{count}:#{data}")
    {:continue, %{state | count: count}}
  end

  @impl Heliostat.Handler
  def handle_close(_session, state), do: report(state, :close)

  @impl Heliostat.Handler
  def handle_error(reason, _session, state), do: report(state, {:error, reason})

  @impl Heliostat.Handler
  def handle_shutdown(_session, state), do: report(state, :shutdown)

  @impl Heliostat.Handler
  def handle_timeout(_session, state), do: report(state, :timeout)

  @impl GenServer
  def handle_info({:push, msg}, {session, state}) do
    Session.send(session, msg)
    {:noreply, {session, state}}
  end

  defp report(state, event), do: send(state[:test_pid], {:handler, self(), event})
end

defmodule Heliostat.TestCerts do
  @moduledoc false
  # Certificates for DTLS tests, generated once per test run. The server's
  # :cacerts trust the client chain's root; other_client_options/0 comes from
  # an unrelated CA. RSA, because test certificates with EC keys fail DTLS 1.2
  # signature negotiation with :ssl clients

  def server_options, do: get().server

  def client_options, do: get().client

  def other_client_options, do: get().other_client

  defp get do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        # One call's server trusts that same call's client root
        %{server_config: server, client_config: client} = generate()
        %{client_config: other_client} = generate()
        certs = %{server: server, client: client, other_client: other_client}

        :persistent_term.put(__MODULE__, certs)
        certs

      certs ->
        certs
    end
  end

  defp generate do
    rsa = [key: {:rsa, 2048, 65_537}]

    :public_key.pkix_test_data(%{
      server_chain: %{root: rsa, peer: rsa},
      client_chain: %{root: rsa, peer: rsa}
    })
  end
end

# The DTLS client in tests is OTP's own
{:ok, _} = Application.ensure_all_started(:ssl)

# Tests tagged :ex_dtls need the optional dependency; :no_ex_dtls ones need it absent
ExUnit.start(exclude: if(Code.ensure_loaded?(ExDTLS), do: [:no_ex_dtls], else: [:ex_dtls]))
