defmodule Heliostat.FailingTransport do
  @moduledoc false
  # UDP, except that opening the second socket fails. Tells the test process
  # about each socket it opens, so the test can check they get closed.

  @behaviour Heliostat.Transport

  alias Heliostat.Transports.UDP

  @impl true
  def open_socket(port, options) do
    test_pid = Application.get_env(:heliostat, :failing_transport_test)
    count = Process.get(:opened, 0) + 1
    Process.put(:opened, count)

    if count == 2 do
      {:error, :eaddrinuse}
    else
      {:ok, socket} = UDP.open_socket(port, options)
      send(test_pid, {:opened, socket})
      {:ok, socket}
    end
  end

  @impl true
  defdelegate default_options(), to: UDP
  @impl true
  defdelegate require_options(), to: UDP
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
  @impl true
  defdelegate route(data, peer, state), to: UDP
end

defmodule Heliostat.SocketPoolFailureTest do
  # Not async: the failing transport finds the test process through the
  # application environment
  use ExUnit.Case, async: false

  test "a socket that fails to open closes the ones already open, and the server doesn't start" do
    Application.put_env(:heliostat, :failing_transport_test, self())
    on_exit(fn -> Application.delete_env(:heliostat, :failing_transport_test) end)

    opts = [
      port: 0,
      num_sockets: 3,
      transport_module: Heliostat.FailingTransport,
      handler_module: Heliostat.TestHandler,
      handler_options: [test_pid: self()]
    ]

    assert {:error, _reason} = start_supervised({Heliostat, opts})
    assert_received {:opened, first}
    refute_received {:opened, _}
    assert Port.info(first) == nil
  end
end
