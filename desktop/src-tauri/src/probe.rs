//! One NTP exchange per engine `Send`: name lookup, one datagram, its stamps
//! (core contracts 10.2). Which address a `Send` uses is decided here, what
//! its reply means in the core.

use std::{
    cell::RefCell,
    collections::{HashMap, HashSet},
    future::Future,
    io::{self, ErrorKind},
    net::{Ipv4Addr, Ipv6Addr, SocketAddr},
    rc::Rc,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc,
    },
    time::Duration,
};

use nanaho_core::sync::{host_name, packet::NTP_PACKET_LEN, request_packet, LATE_SEND_NS};
use tokio::time::timeout;

use crate::time_source::{until, HostClock};

pub const NTP_PORT: u16 = 123;
const NS_PER_MS: i64 = 1_000_000;
/// Room for a reply with extension fields.
const RECEIVE_BYTES: usize = 2048;

/// The engine's `Send`, with the monotonic instant of the poll it came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Dispatch {
    pub host: u8,
    pub token: u32,
    pub timeout_ms: u32,
    pub poll_mono: i64,
}

/// A reply that echoed the request, with the stamps of its exchange.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reply {
    pub bytes: Vec<u8>,
    pub t1_wall: i64,
    pub t1_mono: i64,
    pub t4_wall: i64,
    pub t4_mono: i64,
}

/// The one answer to one [`Dispatch`]; no reply when nothing usable came.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Outcome {
    pub token: u32,
    pub reply: Option<Reply>,
}

/// Counts network changes (Sync Region, resume). Addresses found before one
/// are never used after it.
#[derive(Clone, Debug, Default)]
pub struct NetworkEpoch(Arc<AtomicU64>);

impl NetworkEpoch {
    pub fn advance(&self) {
        self.0.fetch_add(1, Ordering::AcqRel);
    }

    fn get(&self) -> u64 {
        self.0.load(Ordering::Acquire)
    }
}

// ---------------------------------------------------------------- network

/// Socket and resolver operations for one exchange.
pub trait Network {
    type Socket: Datagram;
    /// Every address of `host`, both families, in the resolver's order.
    fn resolve(&self, host: &str) -> impl Future<Output = io::Result<Vec<SocketAddr>>>;
    /// A fresh unconnected socket of the family of `to`.
    fn open(&self, to: SocketAddr) -> io::Result<Self::Socket>;
}

pub trait Datagram {
    fn writable(&self) -> impl Future<Output = io::Result<()>>;
    /// Never waits: `WouldBlock` when the packet did not leave.
    fn try_send_to(&self, packet: &[u8], to: SocketAddr) -> io::Result<usize>;
    fn receive(&self, buffer: &mut [u8]) -> impl Future<Output = io::Result<usize>>;
}

#[derive(Clone, Copy, Debug, Default)]
pub struct OsNetwork;

impl Network for OsNetwork {
    type Socket = tokio::net::UdpSocket;

    async fn resolve(&self, host: &str) -> io::Result<Vec<SocketAddr>> {
        // getaddrinfo without a family hint (NAT64 included), on a blocking
        // thread.
        Ok(tokio::net::lookup_host((host, NTP_PORT)).await?.collect())
    }

    fn open(&self, to: SocketAddr) -> io::Result<Self::Socket> {
        let any: SocketAddr = match to {
            SocketAddr::V4(_) => (Ipv4Addr::UNSPECIFIED, 0).into(),
            SocketAddr::V6(_) => (Ipv6Addr::UNSPECIFIED, 0).into(),
        };
        let socket = std::net::UdpSocket::bind(any)?;
        socket.set_nonblocking(true)?;
        tokio::net::UdpSocket::from_std(socket)
    }
}

impl Datagram for tokio::net::UdpSocket {
    async fn writable(&self) -> io::Result<()> {
        tokio::net::UdpSocket::writable(self).await
    }

    fn try_send_to(&self, packet: &[u8], to: SocketAddr) -> io::Result<usize> {
        tokio::net::UdpSocket::try_send_to(self, packet, to)
    }

    async fn receive(&self, buffer: &mut [u8]) -> io::Result<usize> {
        self.recv_from(buffer).await.map(|(length, _)| length)
    }
}

// -------------------------------------------------------------- addresses

/// The addresses of one lookup and what became of them since the last answer.
struct Cycle {
    addresses: Rc<[SocketAddr]>,
    id: u64,
    start: usize,
    spent: HashSet<usize>,
    in_flight: Vec<u32>,
}

/// One reserved address.
struct Slot {
    address: SocketAddr,
    index: usize,
    cycle: u64,
    lookup: Rc<[SocketAddr]>,
}

/// How the attempt on an address ended.
enum Attempt {
    Reply(Reply),
    /// Nothing left the device; another address may still carry this `Send`.
    Local,
    /// Nothing left within the late-send window.
    Late,
    /// Sent, or possibly sent, without an answer.
    Silent,
}

#[derive(Default)]
struct AddressBook {
    epoch: u64,
    cycles: HashMap<u8, Cycle>,
    /// One lookup per host at a time; the others wait for its result.
    lookups: HashMap<u8, Rc<tokio::sync::Mutex<()>>>,
    next_cycle: u64,
}

impl AddressBook {
    /// Forget the previous network's addresses and its running lookups.
    fn enter(&mut self, epoch: u64) {
        if self.epoch != epoch {
            self.epoch = epoch;
            self.cycles.clear();
            self.lookups.clear();
        }
    }

    fn insert(&mut self, host: u8, addresses: Rc<[SocketAddr]>, start: usize) {
        self.next_cycle += 1;
        let cycle = Cycle {
            id: self.next_cycle,
            start,
            spent: HashSet::new(),
            in_flight: vec![0; addresses.len()],
            addresses,
        };
        self.cycles.insert(host, cycle);
    }

    /// The least busy address not spent yet, in circular order from the one
    /// that answered last: a manual burst can outrun the first timeout.
    fn reserve(&mut self, host: u8) -> Option<Slot> {
        let cycle = self.cycles.get_mut(&host)?;
        let count = cycle.addresses.len();
        let index = (0..count)
            .map(|step| (cycle.start + step) % count)
            .filter(|index| !cycle.spent.contains(index))
            .min_by_key(|index| cycle.in_flight[*index])?;
        cycle.in_flight[index] += 1;
        Some(Slot {
            address: cycle.addresses[index],
            index,
            cycle: cycle.id,
            lookup: Rc::clone(&cycle.addresses),
        })
    }

    /// Release a reservation. An answer starts a new cycle on the same lookup.
    /// A timeout counts only against the cycle it was reserved from.
    fn release(&mut self, host: u8, slot: &Slot, attempt: &Attempt) {
        let Some(cycle) = self.cycles.get_mut(&host) else {
            return;
        };
        if let Attempt::Reply(_) = attempt {
            if Rc::ptr_eq(&cycle.addresses, &slot.lookup) {
                self.insert(host, Rc::clone(&slot.lookup), slot.index);
            }
            return;
        }
        if cycle.id != slot.cycle {
            return;
        }
        cycle.in_flight[slot.index] -= 1;
        if let Attempt::Local | Attempt::Silent = attempt {
            cycle.spent.insert(slot.index);
            if cycle.spent.len() == cycle.addresses.len() {
                // Every address had its turn: look the name up again.
                self.cycles.remove(&host);
            } else if let Attempt::Silent = attempt {
                cycle.start = after_silence(&cycle.addresses, slot.index, &cycle.spent);
            }
        }
    }
}

/// Where the `Send` after a silent one starts: the next unspent address of the
/// other family (a black-holed IPv6 route), else the next unspent one.
fn after_silence(addresses: &[SocketAddr], silent: usize, spent: &HashSet<usize>) -> usize {
    let unspent = || {
        (1..addresses.len())
            .map(|step| (silent + step) % addresses.len())
            .filter(|index| !spent.contains(index))
    };
    let family = addresses[silent].is_ipv6();
    unspent()
        .find(|index| addresses[*index].is_ipv6() != family)
        .or_else(|| unspent().next())
        .unwrap_or(silent)
}

// ------------------------------------------------------------------ probe

/// Runs the exchanges. One per driver thread; its futures share the addresses.
pub struct Prober<N> {
    network: N,
    clock: Arc<dyn HostClock>,
    epoch: NetworkEpoch,
    book: RefCell<AddressBook>,
}

impl<N: Network> Prober<N> {
    pub fn new(network: N, clock: Arc<dyn HostClock>, epoch: NetworkEpoch) -> Self {
        Prober {
            network,
            clock,
            epoch,
            book: RefCell::default(),
        }
    }

    /// At most one datagram on the wire, and exactly one outcome.
    pub async fn probe(&self, send: Dispatch) -> Outcome {
        Outcome {
            token: send.token,
            reply: self.exchange(&send).await,
        }
    }

    async fn exchange(&self, send: &Dispatch) -> Option<Reply> {
        let epoch = self.epoch.get();
        self.find_addresses(send, epoch).await?;
        loop {
            let slot = self.enter(epoch)?.reserve(send.host)?;
            let attempt = self.attempt(send, slot.address).await;
            if let Some(mut book) = self.enter(epoch) {
                book.release(send.host, &slot, &attempt);
            }
            match attempt {
                Attempt::Reply(reply) => return Some(reply),
                Attempt::Local => {}
                Attempt::Late | Attempt::Silent => return None,
            }
        }
    }

    /// The address book, unless the network changed since `epoch`.
    fn enter(&self, epoch: u64) -> Option<std::cell::RefMut<'_, AddressBook>> {
        let current = self.epoch.get();
        let mut book = self.book.borrow_mut();
        book.enter(current);
        (current == epoch).then_some(book)
    }

    async fn find_addresses(&self, send: &Dispatch, epoch: u64) -> Option<()> {
        let lookup = {
            let mut book = self.enter(epoch)?;
            if book.cycles.contains_key(&send.host) {
                return Some(());
            }
            Rc::clone(book.lookups.entry(send.host).or_default())
        };
        let _turn = lookup.lock().await;
        if self.enter(epoch)?.cycles.contains_key(&send.host) {
            return Some(());
        }
        // The lookup this one waited for failed, and took too long to repeat.
        self.time_to_send(send)?;
        let found = self.network.resolve(host_name(send.host)).await.ok()?;
        let mut addresses: Vec<SocketAddr> = Vec::with_capacity(found.len());
        for address in found {
            if !addresses.contains(&address) {
                addresses.push(address);
            }
        }
        if addresses.is_empty() {
            return None;
        }
        self.enter(epoch)?.insert(send.host, addresses.into(), 0);
        Some(())
    }

    /// What is left of the window in which the datagram may still leave.
    fn time_to_send(&self, send: &Dispatch) -> Option<Duration> {
        let now = self.clock.mono_ns().ok()?;
        let last = send.poll_mono.saturating_add(LATE_SEND_NS);
        (now <= last).then(|| until(last, now))
    }

    async fn attempt(&self, send: &Dispatch, to: SocketAddr) -> Attempt {
        let Ok(socket) = self.network.open(to) else {
            return Attempt::Local;
        };
        let (request, t1_wall, t1_mono) = loop {
            let Some(left) = self.time_to_send(send) else {
                return Attempt::Late;
            };
            match timeout(left, socket.writable()).await {
                Ok(Ok(())) => {}
                Ok(Err(_)) => return Attempt::Local,
                Err(_) => return Attempt::Late,
            }
            // Nothing may wait between the late check and the send: a late
            // datagram would break the courtesy spacing on the wire (10.6).
            let Ok(t1_wall) = self.clock.wall_ns() else {
                return Attempt::Late;
            };
            let request = request_packet(t1_wall);
            let Ok(t1_mono) = self.clock.mono_ns() else {
                return Attempt::Late;
            };
            if t1_mono.saturating_sub(send.poll_mono) > LATE_SEND_NS {
                return Attempt::Late;
            }
            match socket.try_send_to(&request, to) {
                Ok(NTP_PACKET_LEN) => break (request, t1_wall, t1_mono),
                Err(e) if e.kind() == ErrorKind::WouldBlock => {}
                // It may have left: never send a second one.
                Ok(_) => return Attempt::Silent,
                Err(e) if e.kind() == ErrorKind::ConnectionReset => return Attempt::Silent,
                Err(_) => return Attempt::Local,
            }
        };

        let timeout_ns = i64::from(send.timeout_ms).saturating_mul(NS_PER_MS);
        let deadline = t1_mono.saturating_add(timeout_ns);
        let mut buffer = [0_u8; RECEIVE_BYTES];
        loop {
            let Ok(now) = self.clock.mono_ns() else {
                return Attempt::Silent;
            };
            if now >= deadline {
                return Attempt::Silent;
            }
            let length = match timeout(until(deadline, now), socket.receive(&mut buffer)).await {
                Ok(Ok(length)) => length,
                // Windows reports an ICMP port unreachable here, as
                // WSAECONNRESET: the datagram left and nobody answered.
                Ok(Err(_)) => return Attempt::Silent,
                Err(_) => continue,
            };
            let (Ok(t4_mono), Ok(t4_wall)) = (self.clock.mono_ns(), self.clock.wall_ns()) else {
                return Attempt::Silent;
            };
            let bytes = &buffer[..length.min(RECEIVE_BYTES)];
            // Ignore stray datagrams; the core checks everything else.
            if bytes.get(24..32) == Some(&request[40..48]) {
                return Attempt::Reply(Reply {
                    bytes: bytes.to_vec(),
                    t1_wall,
                    t1_mono,
                    t4_wall,
                    t4_mono,
                });
            }
        }
    }
}
