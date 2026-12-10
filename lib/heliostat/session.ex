defmodule Heliostat.Session do
  @moduledoc """
  A client's session, as a `Heliostat.Handler` sees it: the server's socket, the
  client's address and the session's timeout. `send/2` replies to that client.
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
  def send(%__MODULE__{} = session, data) do
    session.transport_module.send(session.socket, session.peer, data)
  end

  @doc "Returns the client's address and port."
  @spec peername(t()) :: {:ok, Transport.socket_info()}
  def peername(%__MODULE__{} = session), do: {:ok, session.peer}

  @doc "Returns the server's address and port."
  @spec sockname(t()) :: Transport.on_sockname()
  def sockname(%__MODULE__{} = session), do: session.transport_module.sockname(session.socket)

  @doc "Returns whether the transport is encrypted."
  @spec secure?(t()) :: boolean()
  def secure?(%__MODULE__{} = session), do: session.transport_module.secure?()

  @doc false
  # Whether this session owns its own socket (the :connection mode) rather
  # than sharing the server's socket (:datagram and :multiplexed)
  @spec owns_socket?(t()) :: boolean()
  def owns_socket?(%__MODULE__{} = session), do: session.transport_module.mode() == :connection
end
