defmodule Heliostat.TestHandler do
  @moduledoc false
  # Echoes packets back with a per-session count, and reports each callback to
  # the process in the `:test_pid` handler option.
  #
  # Special packets: "close" returns {:close, state}, "error" returns
  # {:error, :boom, state}, "short" sets a 50ms timeout for the next packet only,
  # "persist" sets a 50ms timeout for good, "forever" sets no timeout for good,
  # "timeout" returns {:error, :timeout, state}, and "error_local_closed"
  # returns {:error, :local_closed, state}.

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
  def handle_packet("error_local_closed", _session, state), do: {:error, :local_closed, state}

  def handle_packet("short", _session, state), do: {:continue, state, 50}
  def handle_packet("persist", _session, state), do: {:continue, state, {:persistent, 50}}
  def handle_packet("forever", _session, state), do: {:continue, state, {:persistent, :infinity}}
  def handle_packet("timeout", _session, state), do: {:error, :timeout, state}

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
  # Certificates for the DTLS tests, made once per test run with P-256 keys:
  #
  #   server()       -> the :dtls options for the server (cert and key)
  #   client()       -> :ssl options for a client certificate the server can trust
  #   client_roots() -> the CA certificates that issued client()
  #   server_roots() -> the CA certificates a client trusts the server with
  #   other_client() -> :ssl options for a certificate from an unrelated CA

  def server, do: get().server
  def server_roots, do: get().server_roots
  def client, do: get().client
  def client_roots, do: get().client_roots
  def other_client, do: get().other_client

  # Made under a global lock, so async tests that start together share one set
  #   get() #=> %{server: [cert: der, key: {:ECPrivateKey, ...}], ...}
  defp get do
    case :persistent_term.get(__MODULE__, nil) do
      nil -> :global.trans({__MODULE__, self()}, &make_once/0)
      certs -> certs
    end
  end

  # Makes the certificates unless another test just did
  #   make_once() #=> %{server: ..., client: ...}
  defp make_once do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        %{server_config: server, client_config: client} = generate()
        %{client_config: other} = generate()
        {key_type, key_der} = server[:key]

        certs = %{
          server: [cert: server[:cert], key: :public_key.der_decode(key_type, key_der)],
          # The server's :cacerts are the client chain's roots, and the reverse
          server_roots: client[:cacerts],
          client: Keyword.take(client, [:cert, :key]),
          client_roots: server[:cacerts],
          other_client: Keyword.take(other, [:cert, :key])
        }

        :persistent_term.put(__MODULE__, certs)
        certs

      certs ->
        certs
    end
  end

  # One server chain and one client chain, each with its own root
  #   generate() #=> %{server_config: [...], client_config: [...]}
  defp generate do
    ec = [key: {:namedCurve, :secp256r1}, digest: :sha256]

    :public_key.pkix_test_data(%{
      server_chain: %{root: ec, peer: ec},
      client_chain: %{root: ec, peer: ec}
    })
  end
end

# The DTLS client in tests is OTP's own
{:ok, _} = Application.ensure_all_started(:ssl)

ExUnit.start()
