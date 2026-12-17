# Heliostat

Heliostat is a pure Elixir datagram server with pluggable transports, inspired
heavily by [Thousand Island](https://github.com/mtrudel/thousand_island). Where
Thousand Island serves TCP and TLS connections, Heliostat serves UDP clients,
and is aimed at services where each client holds a long-lived, low-latency
session.

## Usage

Heliostat doesn't run on its own: you start it inside your application's
supervision tree, either directly or as the transport layer of a higher-level
protocol library, such as one implementing HTTP/3. Your code plugs in by
implementing the `Heliostat.Handler` behaviour.

### Handlers

Every client gets its own session: a process running your handler that keeps
state between packets. An echo server takes a few lines (see [examples](https://github.com/diego-schurch/heliostat/tree/main/examples)):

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

- `Heliostat.Transports.UDP` (also Unix sockets), the default
- `Heliostat.Transports.DTLS`: DTLS 1.2 with
  [he_dtls](https://github.com/diego-schurch/he_dtls), pure Elixir. Add
  `{:he_dtls, "~> 0.1"}` to your deps to use it.

```elixir
Heliostat.start_link(
  port: 1234,
  handler_module: Echo,
  transport_module: Heliostat.Transports.DTLS,
  transport_options: [dtls: [certfile: "cert.pem", keyfile: "key.pem"]]
)
```

With DTLS, a client must first return a cookie (a HelloVerifyRequest) before
it gets a session, so a spoofed address can't start one. Set
`:max_new_sessions_per_ip` and `:handshake_timeout` to limit what any one
address can cause.

Every transport works the same way: the server's sockets receive all packets,
the transport's `route/3` names the session each packet belongs to, and the
session handles it. A transport that runs a protocol in each session, such as
DTLS, also implements the session callbacks: the handshake, decryption and
retransmit timers happen inside the session, and handlers see plain data.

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
  Server-->HandlerSupervisor(HandlerSupervisor: dynamic supervisor);
  Server-->ListenerPoolSupervisor(ListenerPoolSupervisor: supervisor);
  ListenerPoolSupervisor--"1...n"-->Receiver(Receiver: task);
  HandlerSupervisor--1...n-->Handler(Handler: gen_server);
```

- `SocketPool` owns the sockets: several on one port, which the OS
  load-balances on Linux (see [Platforms](#platforms))
- `SessionRegistry` maps route keys to sessions and stores the suspend status
- `HandlerSupervisor` runs one `Handler` per session, which also runs the
  transport's session protocol when it has one
- `Receiver`s, one per socket, read packets and deliver each to its session,
  starting new ones

Each server has its own SessionRegistry, so one node can run many servers.

## Platforms

Heliostat runs anywhere OTP does, with two differences worth knowing:

- **Sharing the port.** The socket pool opens several sockets on one port
  with `reuseport_lb`. Linux spreads clients across them, so each socket's
  receiver takes a share of the traffic. macOS has no load-balancing
  version of `SO_REUSEPORT`: all the sockets bind, but every datagram goes
  to the last one opened, so one receiver does all the work. Everything still
  works; it just doesn't scale across cores there. Use Linux in production.
- **Datagram size.** A packet must fit in one datagram. macOS caps UDP
  datagrams at 9216 bytes by default (`sysctl net.inet.udp.maxdgram`);
  Linux allows up to 65,507 bytes over IPv4. Over a real network, keep
  packets under the path MTU (about 1,200 bytes is safe) to avoid IP
  fragmentation.

## Installation

```elixir
def deps do
  [
    {:heliostat, "~> 0.1"},
    # Only for Heliostat.Transports.DTLS
    {:he_dtls, "~> 0.1"}
  ]
end
```

## Road to 1.0.0

0.x versions may still change the API between minor versions; the
changelog says what changed. 1.0.0 comes when all of these are done:

- [ ] Used in production for at least three months, with no breaking
      change needed in that time
- [ ] Used by at least one project other than its author's, and its
      feedback taken in
- [ ] HeDTLS at 1.0.0, since the DTLS transport depends on it
- [ ] Continuous integration on GitHub Actions: the suite, Dialyzer and the
      formatter, on Linux and macOS, on every supported Elixir and OTP
      version
- [ ] A support policy for Elixir and OTP versions, written down
- [ ] Benchmarks: packets per second, sessions per server and memory per
      session, on UDP and DTLS, published in the docs
- [ ] Telemetry events for sessions starting and ending, packets and errors
- [ ] Guides: writing a handler, writing a transport, and running behind a
      load balancer
- [ ] The public API reviewed once more, and anything deprecated removed

## Contributing

Pull requests are welcome. For anything bigger than a fix, open an issue
first, so we can agree on the approach before you write the code.

Every pull request needs:

- **A test first.** Write the failing test, then the code that makes it
  pass. A fix comes with a test that fails without it.
- **A comment on every function** saying what it does, with an example,
  private functions included.
- **No new runtime dependencies,** and no native code: only OTP, plus
  HeDTLS (optional) for DTLS.
- **A clean run** of:

  ```sh
  mix format --check-formatted
  mix compile --warnings-as-errors
  mix test
  ```

- **A changelog entry** for anything users will notice.

Security problems are the exception: don't open an issue or a pull request
for them. Report them privately through the repository's
[Security tab](https://github.com/diego-schurch/heliostat/security/advisories/new) instead.

## License

MIT. See [LICENSE](https://github.com/diego-schurch/heliostat/blob/main/LICENSE).
