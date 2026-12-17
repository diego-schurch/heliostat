# Changelog

## 0.1.0 (2026-12-17)

The first release: a datagram server with pluggable transports, built like
Thousand Island but for UDP.

### Server

- `Heliostat.start_link/1` and `Heliostat.child_spec/1`, with the options
  in the `Heliostat` module docs: `:port`, `:handler_module`,
  `:handler_options`, `:session_timeout`, `:transport_module`,
  `:transport_options`, `:num_sockets`, `:max_new_sessions_per_ip`,
  `:recv_timeout`, `:handshake_timeout` and `:genserver_options`
- Several sockets on one port (`reuseport_lb`), each with its own receiver;
  the OS spreads clients across them on Linux
- `Heliostat.suspend/1`, `Heliostat.resume/1` and `Heliostat.status/1`:
  stop new sessions while existing ones keep going, with the port still
  bound
- `Heliostat.stop/2`: listeners stop first, then each session runs
  `handle_shutdown/2`
- `Heliostat.info/1`, `Heliostat.local_info/1` and
  `Heliostat.session_pids/1` to inspect a running server
- `:max_new_sessions_per_ip` limits the sessions each IP address can start
  per second, whatever its ports

### Handlers

- `use Heliostat.Handler`: one process per session, with the callbacks
  `handle_session/2`, `handle_packet/3`, `handle_timeout/2`,
  `handle_close/2`, `handle_error/3` and `handle_shutdown/2`
- Return `{:continue, state}`, `{:continue, state, timeout}`, `{:close,
  state}` or `{:error, reason, state}`; a timeout of `{:persistent, ms}`
  changes the session's idle timeout for good, and `:infinity` turns it
  off
- `{:error, reason, state}` ends the session quietly: `handle_error/3` gets
  the reason and the process exits with `{:shutdown, {:error, reason}}`, so
  OTP logs no crash report. A raise in a callback still logs one.
- `Heliostat.Session.send/2` pushes data to the client at any time;
  `peername/1`, `sockname/1` and `secure?/1` describe the session

### Transports

- The `Heliostat.Transport` behaviour: sockets, `route/3` to name the
  session each packet belongs to (or answer it, or drop it), and optional
  session callbacks for a protocol run inside each session
- `Heliostat.Transports.UDP`, the default, which also serves Unix datagram
  sockets (`ifaddr: {:local, path}`; `:port` is ignored for them)
- `Heliostat.Transports.DTLS`: DTLS 1.2 through HeDTLS, an optional
  dependency. Cookies before any session starts, the handshake and
  retransmissions inside the session, `:handshake_timeout` for clients
  that never finish, and a client that starts over from the same address
  and port gets a new session

