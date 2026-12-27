//! Two ephemeral WireGuard peers inside the SkyMuse packet tunnel extension.
//! Their connected UDP sockets only accept each other on IPv4 localhost.
use boringtun::{
    noise::{Tunn, TunnResult},
    x25519::{PublicKey, StaticSecret},
};
use rand_core::{OsRng, RngCore};
use std::{
    io::{self, ErrorKind},
    net::{Ipv4Addr, UdpSocket},
    os::{fd::AsRawFd, unix::net::UnixDatagram},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

const LOCAL: Ipv4Addr = Ipv4Addr::LOCALHOST;
const MTU: usize = 1500;
const WIRE: usize = MTU + 64;
const TICK: Duration = Duration::from_millis(100);
const ROUTE: [u8; 8] = [10, 7, 1, 1, 10, 7, 0, 1];
type Deliver = extern "C" fn(*const u8, usize);

struct Worker {
    queue: UnixDatagram,
    stop: Arc<AtomicBool>,
    handle: JoinHandle<()>,
}
static WORKER: Mutex<Option<Worker>> = Mutex::new(None);

struct Peer {
    socket: UdpSocket,
    tunnel: Tunn,
}

fn random_key() -> io::Result<StaticSecret> {
    let mut bytes = [0; 32];
    OsRng
        .try_fill_bytes(&mut bytes)
        .map_err(|_| io::Error::other("entropy unavailable"))?;
    Ok(StaticSecret::from(bytes))
}

fn peers() -> io::Result<[Peer; 2]> {
    let a = UdpSocket::bind((LOCAL, 0))?;
    let b = UdpSocket::bind((LOCAL, 0))?;
    a.connect(b.local_addr()?)?;
    b.connect(a.local_addr()?)?;
    let client = random_key()?;
    let server = random_key()?;
    let client_public = PublicKey::from(&client);
    let server_public = PublicKey::from(&server);
    let mut pair = [
        Peer {
            socket: a,
            tunnel: Tunn::new(client, server_public, None, None, 1, None),
        },
        Peer {
            socket: b,
            tunnel: Tunn::new(server, client_public, None, None, 2, None),
        },
    ];
    for p in &pair {
        p.socket
            .set_read_timeout(Some(Duration::from_millis(500)))?;
        p.socket
            .set_write_timeout(Some(Duration::from_millis(500)))?;
    }
    // Require a full initiation, response and authenticated keepalive before
    // reporting that the extension can start accepting IP packets.
    let mut wire = [0; WIRE];
    let mut out = [0; WIRE];
    let invalid = || io::Error::other("WireGuard handshake failed");
    let TunnResult::WriteToNetwork(init) =
        pair[0].tunnel.format_handshake_initiation(&mut out, false)
    else {
        return Err(invalid());
    };
    pair[0].socket.send(init)?;
    for (step, i) in [1, 0, 1].into_iter().enumerate() {
        let peer = &mut pair[i];
        let n = peer.socket.recv(&mut wire)?;
        match peer
            .tunnel
            .decapsulate(Some(LOCAL.into()), &wire[..n], &mut out)
        {
            TunnResult::WriteToNetwork(packet) => {
                peer.socket.send(packet)?;
            }
            TunnResult::Done if step == 2 => {
                for p in &pair {
                    p.socket.set_nonblocking(true)?;
                }
                return Ok(pair);
            }
            _ => return Err(invalid()),
        }
    }
    Err(invalid())
}

fn permitted(ip: &[u8]) -> bool {
    (20..=MTU).contains(&ip.len())
        && ip[0] >> 4 == 4
        && (20..ip.len()).contains(&(usize::from(ip[0] & 15) * 4))
        && usize::from(u16::from_be_bytes([ip[2], ip[3]])) == ip.len()
        && matches!(ip[9], 6 | 17)
        && ip[12..20] == ROUTE
}

impl Peer {
    fn encrypt(&mut self, ip: &[u8]) {
        let mut out = [0; WIRE];
        if let TunnResult::WriteToNetwork(wire) = self.tunnel.encapsulate(ip, &mut out) {
            let _ = self.socket.send(wire);
        }
    }

    fn receive(&mut self, wire: &[u8], client: Option<Deliver>) {
        let mut packet = wire;
        let mut plain = [0; WIRE];
        loop {
            match self
                .tunnel
                .decapsulate(Some(LOCAL.into()), packet, &mut plain)
            {
                TunnResult::WriteToNetwork(bytes) => {
                    let _ = self.socket.send(bytes);
                    packet = &[]; // BoringTun drains queued packets on empty input.
                }
                TunnResult::WriteToTunnelV4(ip, _) => {
                    if let Some(deliver) = client {
                        // The only sender is the paired server below.
                        deliver(ip.as_ptr(), ip.len());
                    } else if permitted(ip) {
                        // IPv4 and transport checksums are invariant under this swap.
                        ip[12..20].rotate_left(4);
                        self.encrypt(ip);
                    }
                    return;
                }
                _ => return,
            }
        }
    }
}

fn run(mut peers: [Peer; 2], queue: UnixDatagram, stop: Arc<AtomicBool>, deliver: Deliver) {
    let mut fds = [
        queue.as_raw_fd(),
        peers[0].socket.as_raw_fd(),
        peers[1].socket.as_raw_fd(),
    ]
    .map(|fd| libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    });
    let mut tick = Instant::now();
    let mut buf = [0; WIRE];
    while !stop.load(Ordering::Acquire) {
        if tick.elapsed() >= TICK {
            for peer in &mut peers {
                if let TunnResult::WriteToNetwork(bytes) = peer.tunnel.update_timers(&mut buf) {
                    let _ = peer.socket.send(bytes);
                }
            }
            tick = Instant::now();
        }
        // SAFETY: fds is live and exclusively held for the duration of poll.
        let ready = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, TICK.as_millis() as _) };
        if ready < 0 {
            if io::Error::last_os_error().kind() == ErrorKind::Interrupted {
                continue;
            }
            return;
        }
        for (i, fd) in fds.iter().enumerate() {
            if fd.revents & (libc::POLLERR | libc::POLLHUP | libc::POLLNVAL) != 0 {
                return;
            }
            if fd.revents & libc::POLLIN == 0 {
                continue;
            }
            // Bound each batch so newly decrypted traffic and timers are serviced.
            for _ in 0..16 {
                if stop.load(Ordering::Acquire) {
                    return;
                }
                if i == 0 {
                    let Ok(n) = queue.recv(&mut buf) else { break };
                    peers[0].encrypt(&buf[..n]);
                } else {
                    let peer = &mut peers[i - 1];
                    let Ok(n) = peer.socket.recv(&mut buf) else {
                        break;
                    };
                    peer.receive(&buf[..n], (i == 1).then_some(deliver));
                }
            }
        }
    }
}

fn launch(deliver: Deliver) -> io::Result<Worker> {
    let pair = peers()?;
    // Kernel-bounded message queue, preserving packet boundaries. The producer
    // never blocks network extension packetFlow callbacks under backpressure.
    let (queue, reader) = UnixDatagram::pair()?;
    // Darwin defaults the local datagram receive queue to just 4 KiB. Request
    // room for bursts of packetFlow frames. Lower system limits remain usable.
    let capacity: libc::c_int = 512 * 1024;
    // SAFETY: reader owns this descriptor and capacity is a live C integer.
    unsafe {
        libc::setsockopt(
            reader.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_RCVBUF,
            std::ptr::from_ref(&capacity).cast(),
            std::mem::size_of_val(&capacity) as _,
        );
    }
    queue.set_nonblocking(true)?;
    reader.set_nonblocking(true)?;
    let stop = Arc::new(AtomicBool::new(false));
    let flag = stop.clone();
    let handle = thread::Builder::new()
        .name("SkyMuse-WG".into())
        .spawn(move || run(pair, reader, flag, deliver))?;
    Ok(Worker {
        queue,
        stop,
        handle,
    })
}

#[no_mangle]
pub extern "C" fn smwg_embedded_start(deliver: Option<Deliver>) -> bool {
    let Some(deliver) = deliver else { return false };
    let mut slot = WORKER.lock().unwrap_or_else(|e| e.into_inner());
    if slot.as_ref().is_some_and(|w| !w.handle.is_finished()) {
        return false;
    }
    *slot = launch(deliver).ok();
    slot.is_some()
}

/// # Safety
/// Non-null packet must point to length readable bytes until this call returns.
#[no_mangle]
pub unsafe extern "C" fn smwg_embedded_send(packet: *const u8, length: usize) -> bool {
    if packet.is_null() || !(20..=MTU).contains(&length) {
        return false;
    }
    let ip = unsafe { std::slice::from_raw_parts(packet, length) };
    if !permitted(ip) {
        return false;
    }
    WORKER.try_lock().is_ok_and(|slot| {
        slot.as_ref()
            .is_some_and(|w| !w.handle.is_finished() && w.queue.send(ip).ok() == Some(length))
    })
}

#[no_mangle]
pub extern "C" fn smwg_embedded_stop() {
    let mut slot = WORKER.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(w) = slot.take() {
        w.stop.store(true, Ordering::Release);
        let _ = w.queue.send(&[0]); // wake poll before joining
        let _ = w.handle.join();
    }
}

#[no_mangle]
pub extern "C" fn smwg_embedded_running() -> bool {
    WORKER
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .as_ref()
        .is_some_and(|w| !w.handle.is_finished())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::{channel, Sender};

    static SINK: Mutex<Option<Sender<Vec<u8>>>> = Mutex::new(None);

    extern "C" fn receive(bytes: *const u8, length: usize) {
        // SAFETY: The worker holds this buffer during the entire callback.
        let ip = unsafe { std::slice::from_raw_parts(bytes, length) };
        if let Some(tx) = SINK.lock().unwrap().as_ref() {
            let _ = tx.send(ip.to_vec());
        }
    }

    fn packet(protocol: u8, length: usize) -> Vec<u8> {
        let mut bytes = vec![0; length];
        bytes[0] = 0x45;
        bytes[2..4].copy_from_slice(&(length as u16).to_be_bytes());
        bytes[8] = 64;
        bytes[9] = protocol;
        bytes[12..20].copy_from_slice(&ROUTE);
        for (index, byte) in bytes[20..].iter_mut().enumerate() {
            *byte = index as u8;
        }
        bytes
    }

    fn submit(ip: &[u8]) -> bool {
        unsafe { smwg_embedded_send(ip.as_ptr(), ip.len()) }
    }

    #[test]
    fn authenticated_loopback_via_ffi() {
        let (tx, rx) = channel();
        *SINK.lock().unwrap() = Some(tx);
        assert!(!smwg_embedded_start(None));
        assert!(!smwg_embedded_running());
        assert!(!submit(&packet(17, 64)));
        for _ in 0..2 {
            assert!(smwg_embedded_start(Some(receive)));
            assert!(!smwg_embedded_start(Some(receive)));
            assert!(smwg_embedded_running());
            for (index, bad) in [(0, 0x65), (0, 0x41), (2, 2), (9, 1), (13, 0), (19, 2)] {
                let mut ip = packet(17, 64);
                ip[index] = bad;
                assert!(!submit(&ip));
            }
            assert!(!submit(&packet(17, MTU + 1)));
            for mut ip in [packet(17, 64), packet(6, MTU), packet(17, 97)] {
                assert!(submit(&ip));
                ip[12..20].rotate_left(4);
                assert_eq!(rx.recv_timeout(Duration::from_secs(1)).unwrap(), ip);
            }
            let mut burst = packet(6, MTU);
            for index in 0..64 {
                burst[32] = index;
                assert!(submit(&burst));
            }
            burst[12..20].rotate_left(4);
            for index in 0..64 {
                burst[32] = index;
                assert_eq!(rx.recv_timeout(Duration::from_secs(1)).unwrap(), burst);
            }
            smwg_embedded_stop();
            smwg_embedded_stop();
            assert!(!smwg_embedded_running());
            assert!(rx.try_recv().is_err());
        }
    }
}
