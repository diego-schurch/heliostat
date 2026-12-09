defmodule Heliostat.Socket do
  @moduledoc """
  The socket a `Heliostat.Handler` gets: the server socket plus the client's
  address. `send/2` replies to that client.
  """

  alias Heliostat.Transport

  @typedoc "A session's socket."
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
  # Whether this session owns its own socket (the :accept mode, DTLS) rather
  # than sharing the server's socket (:datagram and :multiplexed)
  @spec owns_socket?(t()) :: boolean()
  def owns_socket?(%__MODULE__{} = socket), do: socket.transport_module.mode() == :accept
end
