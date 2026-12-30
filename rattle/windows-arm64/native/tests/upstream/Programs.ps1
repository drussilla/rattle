# Upstream's own programs that TestLibrary.ps1 runs, from the rattle folder. Each is copied, and changed as Edit
# says if Windows can't have what it asks for. It has to print what upstream's Output has, or else NAME.txt here.
# An edit fails if its text isn't there once, so that a change upstream is noticed.
@{
    net_empty = @{ Sources = @('tests/library/net/empty.rt') }
    # No Unix sockets, and no descriptors.
    net_sockets = @{
        Sources = @('tests/library/net/sockets.rt')
        Edit = { param($Path)
            Update-CompilerText $Path "use std::os::fd::{FromRawFd, IntoRawFd};`nuse std::os::unix::net::UnixStream;`n" ''
            Update-CompilerText $Path @'
    let descriptor = listener.incoming().next().unwrap()?.into_raw_fd();
    let mut server = unsafe { TcpStream::from_raw_fd(descriptor) };
'@.ReplaceLineEndings("`n") '    let mut server = listener.incoming().next().unwrap()?;'
            Update-CompilerText $Path 'through a descriptor' 'through an iterator'
            Update-CompilerText $Path @'
fn pair() -> io::Result<()> {
    let (mut one, mut other) = UnixStream::pair()?;
    one.write_all(b"pair")?;
    one.shutdown(Shutdown::Write)?;
    let mut text = String::new();
    other.read_to_string(&mut text)?;
    println!("{text}: {}", other.peer_addr()?.is_unnamed());

    drop(one);
    println!("closed: {:?}", other.write(b"x"));
    Ok(())
}

'@.ReplaceLineEndings("`n") ''
            Update-CompilerText $Path "    pair()`n" "    Ok(())`n"
        }
    }
    net_threads = @{
        Sources = @('tests/library/net/threads.rt')
        Edit = { param($Path)
            Update-CompilerText $Path "use std::os::unix::net::UnixStream;`n" ''
            Update-CompilerText $Path @'

    let (one, other) = UnixStream::pair()?;
    thread::scope(|scope| scope.spawn(|| (&one).write_all(b"y")).join().unwrap())?;
    println!("{}", (&other).read(&mut [0; 8])?);
'@.ReplaceLineEndings("`n") ''
        }
    }
    # Windows Firewall may ask about a program that listens on more than the loopback. Windows sends nothing from
    # there to a group that nobody is in.
    net_options = @{
        Sources = @('tests/library/net/options.rt')
        Edit = { param($Path)
            Update-CompilerText $Path 'bind("0.0.0.0:0")' 'bind("127.0.0.1:0")'
            Update-CompilerText $Path 'bind("[::]:0")' 'bind("[::1]:0")'
            Update-CompilerText $Path 'sender.send_to(&[1], (group, port))?;' 'let _ = sender.send_to(&[1], (group, port));'
        }
    }
    dns_messages = @{
        Sources = @('library/std/tests/system/dns/messages.rt','library/std/tests/system/dns/replies.rt')
        Output = 'library/std/tests/system/dns/messages.txt'
        HasNoSockets = $true
    }
    dns_server = @{
        Sources = @('library/std/tests/system/dns/server.rt','library/std/tests/system/dns/replies.rt')
        Output = 'library/std/tests/system/dns/server.txt'
    }
}
