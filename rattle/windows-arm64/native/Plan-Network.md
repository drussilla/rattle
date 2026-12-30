# Networking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** `std::net` works on Windows ARM64.

**Architecture:** `os::windows::socket` wraps `ws2_32`. `std/net/socket.rt` and `socket/options.rt` replace
upstream's with the same methods on a `Socket` that owns a handle. Checked text edits do the rest.

**Tech Stack:** Rattle, PowerShell 7.4, Winsock 2.2.

**Spec:** [Design-Network.md](Design-Network.md)

## Global Constraints

- Nothing outside `rattle/windows-arm64` changes.
- At most 8 operands in a call. Handles are 32 bits, extended with their sign.
- Tests use only 127.0.0.1 and ::1.
- Constants: `AF_INET` 2, `AF_INET6` 23, `SOCK_STREAM` 1, `SOCK_DGRAM` 2, `WSASocketW` flags 0x81,
  `FIONBIO` 0x8004667E, `SIO_UDP_CONNRESET` 0x9800000C, `SIO_UDP_NETRESET` 0x9800000F,
  `SOL_SOCKET` 0xFFFF, `SO_BROADCAST` 0x20, `SO_SNDTIMEO` 0x1005, `SO_RCVTIMEO` 0x1006, `SO_ERROR` 0x1007,
  `TCP_NODELAY` 6/1, `IP_TTL` 0/4, `IP_MULTICAST_TTL` 0/10, `IP_MULTICAST_LOOP` 0/11,
  `IP_ADD_MEMBERSHIP` 0/12, `IP_DROP_MEMBERSHIP` 0/13, `IPV6_MULTICAST_LOOP` 41/11,
  `IPV6_ADD_MEMBERSHIP` 41/12, `IPV6_DROP_MEMBERSHIP` 41/13.
- Kinds: 10013 `PermissionDenied`, 10022 `InvalidInput`, 10035 `WouldBlock`, 10045 `Unsupported`,
  10048 `AddrInUse`, 10049 `AddrNotAvailable`, 10050 `NetworkDown`, 10051 `NetworkUnreachable`,
  10053 `ConnectionAborted`, 10054 `ConnectionReset`, 10057 `NotConnected`, 10058 `BrokenPipe`,
  10060 `TimedOut`, 10061 `ConnectionRefused`, 10065 `HostUnreachable`, 10069 `QuotaExceeded`.

## Review Focus

1. A stream that gets more buffers in `write_vectored` than one call takes: it writes some and says how many. Task 1.
2. A timeout below a millisecond, or of more than 49 days: neither becomes "no timeout". Task 3.
3. An empty name of a host, or one with a zero byte: an error, not this machine's addresses. Task 4.
4. A connection whose client is gone before it is read: `ConnectionReset` or the end, and no hang. Task 1.
5. `try_clone` of a socket, and then dropping one of the two: the other works. Tasks 1 and 2.

### Task 1: Connections

**Files:** create `library/os/windows/calls/network.rt`, `library/os/windows/socket.rt`,
`library/std/net/socket.rt`, `library/std/net/socket/options.rt`, `tests/library/connections.rt`.
Modify `library/Edits.ps1`, `library/upstream.txt`, `library/std/io/error_kind.rt`, `library/os/windows.rt`,
`library/os/windows/calls.rt`, `../TestLibrary.ps1` (allow `WS2_32.dll` where a test says so).
Delete `library/std/os/unix.rt` and `tests/refused/socket.rt`; create `tests/refused/unix_socket.rt` and
`tests/refused/socket_descriptor.rt`.

**Produces:** `os::windows::socket::{open, close, duplicate, bind, listen, accept, connect, connect_within,
shutdown, local_address, peer_address, receive, receive_from, send, send_to, receive_vectored,
send_vectored, set_nonblocking, set_option, option}`; `Socket` with upstream's methods.

- [ ] Write `connections.rt`: echo on both versions of IP, `peek`, `shutdown`, clone, vectored writes with
  100 buffers, a big transfer (4 MiB) between two threads, timeouts, a nonblocking listener, refused and
  zero-timeout connections, a client that is gone, a port in use, `Debug`.
- [ ] Run `./TestLibrary.ps1 -Only connections`. Expected: the build is refused at `socket`.
- [ ] Implement, and run it again. Expected: `connections passed.`
- [ ] Commit.

### Task 2: Datagrams

- [ ] Write `datagrams.rt`: `send_to`, `connect`, cut short with and without `peek`, empty ones, nothing
  heard of a lost one, a connected one's error, no peer, clone, nonblocking.
- [ ] Watch it fail, implement, watch it pass, commit.

### Task 3: Options

- [ ] Write `socket_options.rt`: each option set and read back, times below 1 ms and above 49 days, a
  multicast group on the loopback in both versions of IP, `take_error`.
- [ ] Watch it fail, implement, watch it pass, commit.

### Task 4: Hosts

**Files:** create `library/os/windows/host.rt`, `library/std/net/lookup/system.rt`, `tests/library/hosts.rt`.

- [ ] Write `hosts.rt`: `localhost` with IPv4 first, this machine's own name, literal addresses, an empty
  name, one with a zero byte, one in `.invalid`, bad ports, connecting by name.
- [ ] Watch it fail, implement, watch it pass, commit.

### Task 5: Upstream's programs

**Files:** create `tests/upstream/Programs.ps1` and `tests/upstream/*.txt`; modify `../TestLibrary.ps1`.

- [ ] List the six programs with their edits, and write the expected output of `sockets` and `options` by hand.
- [ ] Run them. Fix what differs without a reason in the design. Commit.

### Task 6: Everything

- [ ] Rebuild the command with the library, run `all.sh`, `TestCommand.ps1` and the coverage check.
- [ ] Update `Design.md`, `../Bootstrap.md` and the description of the pull request. Push.
