# Heliostat

Heliostat is a pure Elixir datagram server with pluggable transports, inspired
heavily by [Thousand Island](https://github.com/mtrudel/thousand_island). Where
Thousand Island serves TCP and TLS connections, Heliostat serves UDP and DTLS
clients, and is aimed at services where each client holds a long-lived,
low-latency session.

## Usage

Heliostat doesn't run on its own: you start it inside your application's
supervision tree, either directly or as the transport layer of a higher-level
protocol library, such as one implementing HTTP/3. Your code plugs in by
implementing the `Heliostat.Handler` behaviour.

### Handlers

Every client gets its own session: a process running your handler that keeps
state between packets. An echo server takes a few lines (see [examples](examples)):

```elixir
defmodule Echo do
  use Heliostat.Handler

  @impl Heliostat.Handler
  def handle_packet(data, session, state) do
    Heliostat.Session.send(session, data)
    {:continue, state}
  end
end

{:ok, pid} = Heliostat.start_link(port: 1234, handler_module: Echo)
```

Test it with `nc -u 127.0.0.1 1234`. Other callbacks cover the session's start,
idle timeout, close, errors and shutdown; see `Heliostat.Handler`.

### Starting a server

Call `Heliostat.start_link/1`, or add it to your supervisor:

```elixir
children = [{Heliostat, port: 1234, handler_module: Echo}]
```

All options are listed in the `Heliostat` module docs.

### Transports and modes

Transports implement `Heliostat.Transport`. Two are built in:
`Heliostat.Transports.UDP` (default, also Unix sockets) and
`Heliostat.Transports.DTLS` (DTLS 1.2 via `:ssl`).

```elixir
{Heliostat,
 port: 1234,
 handler_module: Echo,
 transport_module: Heliostat.Transports.DTLS,
 transport_options: [certfile: "cert.pem", keyfile: "key.pem"]}
```

A transport's mode sets how packets find their session:

- `:datagram` - a shared socket; `route/2` maps each packet to a session (UDP)
- `:connection` - each client gets its own socket (DTLS)
- `:multiplexed` - a shared socket with a connection protocol per session, as in QUIC

### Suspend and resume

`Heliostat.suspend/1` blocks new sessions while existing ones keep going;
`Heliostat.resume/1` lifts it. The port stays bound.

```elixir
:ok = Heliostat.suspend(server)
{:ok, :suspended} = Heliostat.status(server)
:ok = Heliostat.resume(server)
```

`info/1`, `local_info/1` and `session_pids/1` inspect a running server.

### Stopping

Listeners stop first, so no session starts during shutdown. Each handler then
runs `handle_shutdown/2`. `Heliostat.stop/2` waits up to 15 seconds by default.

## Architecture

```mermaid
graph TD;
  Server(Server: supervisor, rest_for_one)-->SocketPool(SocketPool: gen_server);
  Server-->SessionRegistry(SessionRegistry: registry);
  Server-->HandlerSupervisor(DynamicSupervisor);
  Server-->ListenerPoolSupervisor(ListenerPoolSupervisor: supervisor);
  ListenerPoolSupervisor--"1...n (:datagram, :multiplexed)"-->Receiver(Receiver: task);
  ListenerPoolSupervisor--"1...n (:connection)"-->Acceptor(Acceptor: task);
  HandlerSupervisor--1...n-->Handler(Handler: gen_server);
```

- `SocketPool` owns the sockets. Shared-socket modes open several on one port,
  load-balanced by Linux
- `SessionRegistry` maps route keys to sessions and stores the suspend status
- `DynamicSupervisor` runs one `Handler` per session
- `Receiver`s read packets and deliver each to its session, starting new ones;
  `Acceptor`s accept clients and hand each socket to a new handler

Each server has its own SessionRegistry, so one node can run many servers.

## Development

```sh
mix test
```

Open an issue before large changes.

## Installation

```elixir
def deps do
  [
    {:heliostat, "~> 0.1.0"}
  ]
end
```

## License

MIT. See [LICENSE](LICENSE).
