# Heliostat

Heliostat is a datagram server for Elixir with pluggable transports, inspired
heavily by [Thousand Island](https://github.com/mtrudel/thousand_island). Where
Thousand Island serves TCP and TLS connections, Heliostat serves UDP and DTLS
clients, and is aimed at services where each client holds a long-lived,
low-latency session. The core is pure Elixir; DTLS uses the optional `ex_dtls`
package.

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

### Transports

Transports implement `Heliostat.Transport`. Two are built in:
`Heliostat.Transports.UDP` (default, also Unix sockets) and
`Heliostat.Transports.DTLS` (DTLS 1.2, using
[ExDTLS](https://hex.pm/packages/ex_dtls)).

Every transport works the same way: the server's sockets receive all packets,
the transport's `route/3` names the session each packet belongs to, and the
session handles it. A transport that runs a protocol in each session, like
DTLS, also implements the session callbacks: the handshake, decryption and
retransmit timers happen inside the session, and handlers see plain data.

DTLS needs the optional dependency, which needs OpenSSL to build (on macOS,
`export PKG_CONFIG_PATH=$(brew --prefix openssl@3)/lib/pkgconfig`):

```elixir
{:ex_dtls, "~> 0.18"}
```

```elixir
{Heliostat,
 port: 1234,
 handler_module: Echo,
 transport_module: Heliostat.Transports.DTLS,
 transport_options: [certfile: "cert.pem", keyfile: "key.pem"],
 max_new_sessions_per_ip: 20}
```

ExDTLS has no DTLS cookie exchange, so set `:max_new_sessions_per_ip` to limit
what a spoofed address can start. See `Heliostat.Transports.DTLS` for client
certificates and limits.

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
  ListenerPoolSupervisor--"1...n"-->Receiver(Receiver: task);
  HandlerSupervisor--1...n-->Handler(Handler: gen_server);
```

- `SocketPool` owns the sockets: several on one port, load-balanced by Linux
- `SessionRegistry` maps route keys to sessions and stores the suspend status
- `DynamicSupervisor` runs one `Handler` per session, which also runs the
  transport's session protocol (DTLS) when it has one
- `Receiver`s, one per socket, read packets and deliver each to its session,
  starting new ones

Each server has its own SessionRegistry, so one node can run many servers.

## Development

```sh
mix test
```

The DTLS tests run only when `ex_dtls` is installed, so install OpenSSL first.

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
