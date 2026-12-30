# Networking on Windows ARM64

Status: approved on 2026-12-30.

## Intent

`std::net` is most of what programs miss on Windows. The same code that works on Linux should
build and run here: `TcpStream`, `TcpListener`, `UdpSocket`, their options, and names of hosts.

## Goals

- Programs call Windows's `ws2_32.dll` directly. One without sockets doesn't load it.
- Upstream's public types, its addresses and their texts stay as they are.
- Error numbers are Windows's, with the usual kinds.

## Not goals

- **Unix sockets**, and so `std::os::unix` and `std::os::linux::net`. A use of them stops the build.
- **A socket as a descriptor** (`AsFd`, `into_raw_fd` and the like). Windows closes a socket by another
  call than a file, so an `OwnedFd` can't hold one. A use of them stops the build.
- **Contracts and proofs** for the files that replace upstream's, as for files and folders.
- **`Resolver::of_system`**, which reads `/etc/resolv.conf`. A `Resolver` with servers that the program
  names works.

## What would make it a failure

- A change to upstream's folders, or to what Linux gets.
- A test that needs another machine, or that makes Windows Firewall ask the user something. It may ask
  if a program listens on more than this machine's own addresses, so the tests don't.

## Approaches

**Names of hosts**

| | Approach | Trade-off |
|---|---|---|
| **1** | **`GetAddrInfoW`** | **Follows the PC's hosts file, VPN and DNS settings, with the least code. It waits until Windows answers, with no timeout** |
| 2 | Upstream's resolver, with servers from `GetAdaptersAddresses` | The same code as Linux, with its timeouts. It can miss rules such as a VPN's |
| 3 | No names | Quickest, but `connect("example.com:80")` fails |

1 was picked.

**The owner of a socket**

| | Approach | Trade-off |
|---|---|---|
| **1** | **A type of its own** | **Closed as Windows wants. No conversion to a descriptor** |
| 2 | An `OwnedFd` that knows which kind it holds | The conversions work, but every close and copy of a file has to ask Windows what it is |

1 was picked. What `try_clone` gives shares the handle, which the last owner closes. A second handle from
Windows has timeouts and a peer of its own, and on Linux both are one socket's.

## The parts

| File | What it has |
|---|---|
| `library/os/windows/calls/network.rt` | The functions of `ws2_32` |
| `library/os/windows/socket.rt` | A socket as a number: safe calls with slices, and Windows's constants |
| `library/os/windows/host.rt` | The addresses of a name |
| `library/std/net/socket.rt` | `Socket`, which owns one, with upstream's methods |
| `library/std/net/socket/options.rt` | Its options |
| `library/std/net/lookup/system.rt` | `look_up` by way of `os::windows::host` |
| `Edit-Network` in `library/Edits.ps1` | What changes in `tcp.rt`, `udp.rt`, `show.rt`, `encoding.rt`, `lookup.rt` and `dns` |

`WSAStartup` runs before the first socket or name of a program. Two threads may both run it, which
Windows allows. Nothing calls `WSACleanup`, since the end of the process does that.

A call of the back end has at most 8 operands, and `WSAIoctl` has 9. `ioctlsocket` takes the same
codes and does.

## Where Windows and Linux differ

| Case | What a program gets here |
|---|---|
| Error numbers | Windows's, such as 10061, with the usual kind for each. Sometimes Windows gives another reason: `ConnectionReset` for a connected UDP peer that is gone, where Linux has `ConnectionRefused`, and `ConnectionReset` or `ConnectionAborted` for writing to a closed connection, where Linux has `BrokenPipe` |
| A read that times out | `TimedOut`. Linux gives `WouldBlock` |
| Writing after `shutdown(Write)` | `BrokenPipe`, as on Linux |
| A datagram that is too long for the buffer | It is cut short, as on Linux. Windows reports 10040, with the buffer filled |
| Datagrams to a port that nobody has | An unconnected socket hears nothing of it, and a connected one gets an error, as on Linux. Windows would tell both |
| A connection accepted from a nonblocking listener | It blocks, as on Linux. Windows would let it inherit that |
| Connecting or sending to `0.0.0.0` or `[::]` | It reaches this machine, as on Linux. Windows would refuse it |
| `set_ttl` for IPv6 | It sets the hops of IPv6. Linux sets the option of IPv4, which such packets don't have |
| `shutdown(Read)` with data that nobody read yet | The next read may fail with `ConnectionAborted`. Linux still gives the data |
| A write that times out | Part of it may have been sent, so trying again can repeat some. On Linux, an error means that none was |
| A program that ends with a stream still open, such as by `process::exit` | Windows cuts the connection, and what the other end hasn't read yet can be lost. Linux still delivers it. Dropping the stream first avoids this |
| Listening on `[::]` | Only IPv6. Linux usually takes IPv4 too |
| Binding a port again | No `SO_REUSEADDR`. On Windows it would let two programs have one port, and a port whose connections are closing is free without it. Windows does let one program listen on `127.0.0.1` while another has the same port on `0.0.0.0` |
| Connecting to a port of this machine that nobody has | It takes 2 s, since Windows tries again |
| Names | IPv4 addresses first, as on Linux |

## Tests

Each area has a program in `tests/library`, written before its code: `connections`, `datagrams`,
`socket_options` and `hosts`. Upstream's own programs run too, from `tests/upstream`: `sockets`,
`threads`, `options`, `empty`, and `messages` and `server` of `dns`. A copy of each is made with the
changes that `tests/upstream/Programs.ps1` lists: no Unix sockets or descriptors, and this machine's own
addresses in place of all.

## Effect on the proofs

The prover is built with this library, and a verdict is kept only for the same prover. So all of them
have to be checked again.
