defmodule Heliostat.Session do
  @moduledoc """
  A client's session, as a `Heliostat.Handler` sees it: the server's socket, the
  client's address and the session's timeout. `send/2` replies to that client,
  through the transport's session protocol when it has one, such as DTLS.
  """

  alias Heliostat.Transport

  @typedoc "A client's session."
  @type t :: %__MODULE__{
          socket: Transport.socket(),
          transport_module: module(),
          peer: Transport.socket_info(),
          read_timeout: timeout(),
          read_timer: reference() | nil,
          read_deadline: integer() | nil,
          timer_deadline: integer() | nil,
          protocol: Transport.protocol() | nil,
          protocol_timer: {reference(), reference()} | nil,
          handshake_timer: reference() | nil,
          established: boolean()
        }

  defstruct [
    :socket,
    :transport_module,
    :peer,
    :read_timeout,
    read_timer: nil,
    read_deadline: nil,
    timer_deadline: nil,
    # Set only for transports with a session protocol
    protocol: nil,
    protocol_timer: nil,
    handshake_timer: nil,
    established: false
  ]

  @doc false
  # Built by the receiver for each new session:
  #   new(socket, Heliostat.Transports.UDP, {{127, 0, 0, 1}, 50123}, 60_000)
  @spec new(Transport.socket(), module(), Transport.socket_info(), timeout()) :: t()
  def new(raw_socket, transport_module, peer, read_timeout) do
    %__MODULE__{
      socket: raw_socket,
      transport_module: transport_module,
      peer: peer,
      read_timeout: read_timeout
    }
  end

  @doc """
  Sends data to the session's client. With a session protocol the data is
  encrypted first, and may leave as more than one datagram.

  ```elixir
  :ok = Heliostat.Session.send(session, "pong")
  ```
  """
  @spec send(t(), iodata()) :: Transport.on_send()
  def send(%__MODULE__{protocol: nil} = session, data) do
    session.transport_module.send(session.socket, session.peer, data)
  end

  def send(%__MODULE__{} = session, data) do
    with {:ok, datagrams} <- session.transport_module.session_send(data, session.protocol) do
      send_datagrams(session, datagrams)
    end
  end

  @doc """
  Returns the client's address and port.

  ```elixir
  {:ok, {{127, 0, 0, 1}, 50123}} = Heliostat.Session.peername(session)
  ```
  """
  @spec peername(t()) :: {:ok, Transport.socket_info()}
  def peername(%__MODULE__{} = session), do: {:ok, session.peer}

  @doc """
  Returns the server's address and port.

  ```elixir
  {:ok, {{0, 0, 0, 0}, 1234}} = Heliostat.Session.sockname(session)
  ```
  """
  @spec sockname(t()) :: Transport.on_sockname()
  def sockname(%__MODULE__{} = session), do: session.transport_module.sockname(session.socket)

  @doc """
  Returns whether the transport is encrypted.

  ```elixir
  false = Heliostat.Session.secure?(session)
  ```
  """
  @spec secure?(t()) :: boolean()
  def secure?(%__MODULE__{} = session), do: session.transport_module.secure?()

  @doc false
  # Sends raw datagrams, stopping at the first error:
  #   send_datagrams(session, ["a", "b"]) #=> :ok
  #   a failed send                       #=> {:error, :emsgsize}
  @spec send_datagrams(t(), [iodata()]) :: Transport.on_send()
  def send_datagrams(%__MODULE__{} = session, datagrams) do
    Enum.reduce_while(datagrams, :ok, fn datagram, :ok ->
      case session.transport_module.send(session.socket, session.peer, datagram) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end
