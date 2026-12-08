defmodule Heliostat.Socket do
  @moduledoc """
  A client session's view of the server socket: the raw socket its packets
  arrived on, plus the client's address. `send/2` replies to that client.

  The raw socket is shared with every other session on it and is owned by
  `Heliostat.SocketPool`, so a session never closes it.
  """

  alias Heliostat.Transport

  @type t :: %__MODULE__{
          socket: Transport.socket(),
          transport_module: module(),
          peer: Transport.socket_info(),
          read_timeout: timeout(),
          read_timer: reference() | nil,
          read_deadline: integer() | nil,
          timer_deadline: integer() | nil
        }

  defstruct [
    :socket,
    :transport_module,
    :peer,
    :read_timeout,
    read_timer: nil,
    read_deadline: nil,
    timer_deadline: nil
  ]

  @doc false
  @spec new(Transport.socket(), module(), Transport.socket_info(), timeout()) :: t()
  def new(raw_socket, transport_module, peer, read_timeout) do
    %__MODULE__{
      socket: raw_socket,
      transport_module: transport_module,
      peer: peer,
      read_timeout: read_timeout
    }
  end

  @doc "Sends a datagram to the session's client."
  @spec send(t(), iodata()) :: Transport.on_send()
  def send(%__MODULE__{} = socket, data) do
    socket.transport_module.send(socket.socket, socket.peer, data)
  end

  @doc "Returns the client's address and port."
  @spec peername(t()) :: {:ok, Transport.socket_info()}
  def peername(%__MODULE__{} = socket), do: {:ok, socket.peer}

  @doc "Returns the server's address and port."
  @spec sockname(t()) :: Transport.on_sockname()
  def sockname(%__MODULE__{} = socket), do: socket.transport_module.sockname(socket.socket)

  @doc "Returns whether the transport is encrypted."
  @spec secure?(t()) :: boolean()
  def secure?(%__MODULE__{} = socket), do: socket.transport_module.secure?()

  @doc false
  # Whether this session owns its own socket (DTLS) rather than sharing the
  # server's socket (UDP)
  @spec connection_oriented?(t()) :: boolean()
  def connection_oriented?(%__MODULE__{} = socket),
    do: socket.transport_module.connection_oriented?()
end
