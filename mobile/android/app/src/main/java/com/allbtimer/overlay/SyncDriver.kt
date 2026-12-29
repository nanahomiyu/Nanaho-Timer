package com.allbtimer.overlay

import android.util.Log
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.concurrent.ExecutorService
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * The I/O half of the shared sync engine (docs/core-contracts.md section 10),
 * the Android port of the desktop driver `desktop/src-tauri/src/sync_driver.rs`:
 *
 * - one driver thread alone calls the engine's `poll` / `onReply` /
 *   `onNoReply`, waiting until the engine's deadline (at most 60 s) or a wake
 *   (reply, re-sync, region / zone change, screen on); between [stop] and the
 *   next [start] it polls nothing and blocks until an event arrives (the
 *   same thread throughout, so a quick stop and start never runs two loops);
 * - each engine Send runs on a probe thread: one datagram per Send (10.2),
 *   cached addresses, the last answering address first, a local send failure
 *   falls through to the next address, a silent Send moves the next one to
 *   the other address family, a Send that cannot leave within
 *   [UdpProbe.LATE_SEND_NS] of its poll (checked at the send) is reported as
 *   no reply;
 * - after each finished round it hands the report to [onRound] (status,
 *   render model, warm-cache persistence live in [SharedRemoteClock]).
 *
 * Every engine call happens under [lock], which [SharedRemoteClock] shares for
 * its own short reads (status, manual-busy, region edits).
 */
class SyncDriver(
    private val engine: SyncEngine,
    val lock: Any,
    private val mono: () -> Long,
    private val wall: () -> Long,
    private val onRound: (RoundReport) -> Unit,
    private val probe: UdpProbe = UdpProbe(mono, wall),
    /**
     * Runs on the driver thread before every poll and before queued replies
     * reach the engine (the suspend check): a reply to a request sent before a
     * sleep must meet the resume boundary first (core-contracts 10.1).
     */
    private val beforeStep: () -> Unit = {},
) {
    private sealed class Event {
        object Wake : Event()
        class Reply(
            val token: Int,
            val data: ByteArray,
            val len: Int,
            val t1Wall: Long,
            val t1Mono: Long,
            val t4Wall: Long,
            val t4Mono: Long,
        ) : Event()
        class NoReply(val token: Int) : Event()
    }

    private val events = LinkedBlockingQueue<Event>()
    @Volatile private var active = false
    private var thread: Thread? = null

    // Probe threads: blocking UDP with a receive timeout. Bounded; a Send that
    // waits for a free thread past LATE_SEND_NS is reported as no reply by
    // the late-send rule, so saturation degrades to "no answer", never to a
    // late datagram with a stale stamp.
    private val probes: ExecutorService = ThreadPoolExecutor(
        MAX_PROBE_THREADS, MAX_PROBE_THREADS, 30L, TimeUnit.SECONDS, LinkedBlockingQueue(),
    ) { r -> Thread(r, "nanaho-ntp").apply { isDaemon = true } }.apply { allowCoreThreadTimeOut(true) }

    @Synchronized
    fun start() {
        active = true
        if (thread == null) thread = Thread(::run, "nanaho-sync").apply { isDaemon = true }.also { it.start() }
        wake()
    }

    /** No poll and no Send until the next [start]; the engine keeps its state. */
    fun stop() {
        active = false
        wake()
    }

    fun clearAddressCache() = probe.clearAddressCache()

    // The caller holds the engine lock through the accompanying status read.
    fun setRegion(detected: Int, forced: Int) {
        clearAddressCache()
        engine.setRegion(detected, forced)
    }

    fun onResume(sleptNs: Long, atMono: Long): Boolean {
        clearAddressCache()
        return engine.onResume(sleptNs, true, atMono)
    }

    /** Re-poll the engine now (after a host event changed it, or on resume). */
    fun wake() {
        events.offer(Event.Wake)
    }

    private fun run() {
        while (true) {
            val event = try {
                if (active) {
                    val until = try {
                        beforeStep()
                        step()
                    } catch (e: Exception) {
                        Log.w(TAG, "sync driver step failed; retrying", e)
                        mono() + 15_000_000_000L
                    }
                    events.poll((until - mono()).coerceIn(0L, MAX_WAIT_NS), TimeUnit.NANOSECONDS)
                } else {
                    // Stopped: no deadline, only an event (a reply still in
                    // flight, or the wake of the next start) moves it.
                    events.take()
                }
            } catch (_: InterruptedException) {
                null
            } ?: continue
            try {
                beforeStep()
            } catch (e: Exception) {
                Log.w(TAG, "suspend check failed", e)
            }
            apply(event)
            while (true) apply(events.poll() ?: break)
        }
    }

    private fun apply(event: Event) {
        try {
            synchronized(lock) {
                when (event) {
                    is Event.Reply -> engine.onReply(
                        event.token, event.data, event.len, event.t1Wall, event.t1Mono, event.t4Wall, event.t4Mono,
                    )
                    is Event.NoReply -> engine.onNoReply(event.token)
                    Event.Wake -> Unit
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "sync event failed", e)
        }
    }

    /** Polls the engine until it waits; returns the wake deadline (mono ns). */
    internal fun step(): Long {
        val reports = ArrayList<RoundReport>(1)
        val until: Long
        synchronized(lock) {
            while (true) {
                val now = mono()
                when (engine.poll(now)) {
                    PollAction.SEND -> dispatch(SyncNames.hosts[engine.sendHost], engine.sendToken, engine.sendTimeoutMs, now)
                    PollAction.DONE -> engine.lastReport()?.let { reports.add(it) }
                    PollAction.WAIT -> {
                        until = engine.waitUntil
                        break
                    }
                }
            }
        }
        for (r in reports) {
            try {
                onRound(r)
            } catch (e: Exception) {
                Log.w(TAG, "sync round callback failed; continuing", e)
            }
        }
        return until
    }

    private fun dispatch(host: String, token: Int, timeoutMs: Int, pollMono: Long) {
        try {
            probes.execute {
                val result = try {
                    probe.send(host, timeoutMs, pollMono)
                } catch (e: Exception) {
                    Log.w(TAG, "NTP probe of $host failed", e)
                    null
                }
                events.offer(
                    if (result == null) {
                        Event.NoReply(token)
                    } else {
                        Event.Reply(token, result.data, result.len, result.t1Wall, result.t1Mono, result.t4Wall, result.t4Mono)
                    },
                )
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            events.offer(Event.NoReply(token))
        }
    }

    companion object {
        private const val TAG = "NanahoSync"
        /** Upper bound on one driver wait; the engine's deadline is usually sooner. */
        const val MAX_WAIT_NS = 60_000_000_000L
        private const val MAX_PROBE_THREADS = 16
    }
}

/** A reply datagram with its two stamps. */
class ProbeReply(
    val data: ByteArray,
    val len: Int,
    val t1Wall: Long,
    val t1Mono: Long,
    val t4Wall: Long,
    val t4Mono: Long,
)

/** One UDP socket as the probe uses it (independent of the platform socket). */
interface NtpSocket : AutoCloseable {
    /** Sends [len] bytes of [data]; throws when nothing left the device. */
    fun send(data: ByteArray, len: Int, to: InetAddress)

    /** Receives into [buf] within [timeoutMs]; the length, or -1 on timeout. */
    fun receive(buf: ByteArray, timeoutMs: Int): Int

    override fun close()
}

private class DatagramNtpSocket : NtpSocket {
    private val socket = DatagramSocket()

    override fun send(data: ByteArray, len: Int, to: InetAddress) {
        socket.send(DatagramPacket(data, len, InetSocketAddress(to, NTP_PORT)))
    }

    override fun receive(buf: ByteArray, timeoutMs: Int): Int {
        socket.soTimeout = timeoutMs.coerceAtLeast(1)
        val packet = DatagramPacket(buf, buf.size)
        return try {
            socket.receive(packet)
            packet.length
        } catch (_: SocketTimeoutException) {
            -1
        }
    }

    override fun close() = socket.close()

    private companion object {
        const val NTP_PORT = 123
    }
}

/**
 * One engine Send, at most one datagram on the wire (section 10.2), the port
 * of the desktop's `Prober`.
 *
 * Addresses are cached per host. A Send starts at the address that last
 * answered (or the one picked after a silent Send) and falls through only
 * when the socket cannot be opened or the send fails locally. Both a local
 * failure and a silent Send spend the address for this cycle (since the last
 * answer): later attempts skip it, and a silent Send moves the next one to an
 * unspent address, of the other family first. The cache is dropped once every
 * address is spent, or when a Send found none it could send on (the route
 * changed); after a resolve error nothing is cached. A Send that cannot leave
 * within [LATE_SEND_NS] of its poll (checked on the t1 stamp, after the socket
 * call and the packet) keeps the addresses.
 */
class UdpProbe(
    private val mono: () -> Long,
    private val wall: () -> Long,
    private val resolve: (String) -> List<InetAddress> = { host -> InetAddress.getAllByName(host).toList() },
    private val openSocket: () -> NtpSocket = { DatagramNtpSocket() },
) {
    private class HostState(val addresses: List<InetAddress>) {
        var start = 0
        /** Indices spent since the last answer (silent, or failed locally). */
        val tried = HashSet<Int>()
        val inFlight = IntArray(addresses.size)
        var answers = 0L

        // A burst can overlap even before the first socket opens. Prefer a
        // free IP, then share the least busy one in resolver order.
        fun reserve(): Int {
            var best = -1
            for (slot in addresses.indices) {
                val k = (start + slot) % addresses.size
                if (k in tried) continue
                if (best < 0 || inFlight[k] < inFlight[best]) best = k
                if (inFlight[k] == 0) break
            }
            if (best >= 0) inFlight[best]++
            return best
        }
    }

    private var generation = 0L
    private val hosts = HashMap<String, HostState>()
    // Per probe thread, reused for every Send (the reply handed to the driver
    // is a copy of the received bytes).
    private val requestBuf = ThreadLocal.withInitial { ByteArray(48) }
    private val receiveBuf = ThreadLocal.withInitial { ByteArray(RECEIVE_BYTES) }

    fun clearAddressCache() = synchronized(hosts) {
        generation++
        hosts.clear()
    }

    private fun state(host: String): HostState? {
        val before = synchronized(hosts) {
            hosts[host]?.let { return it }
            generation
        }
        val addrs = try {
            resolve(host).distinct()
        } catch (_: IOException) {
            return null
        }
        if (addrs.isEmpty()) return null
        // Neither a second concurrent lookup nor DNS from a previous path
        // may replace the reservations created by the first lookup to finish.
        return synchronized(hosts) {
            if (before != generation) null else hosts.getOrPut(host) { HostState(addrs) }
        }
    }

    /** The reply, or null when this Send got no usable answer. */
    fun send(host: String, timeoutMs: Int, pollMono: Long): ProbeReply? {
        val st = state(host) ?: return null
        val n = st.addresses.size
        val request = requestBuf.get()!!
        val buf = receiveBuf.get()!!
        for (attempt in 0 until n) {
            val k: Int
            val answers: Long
            synchronized(hosts) {
                if (hosts[host] !== st) return null
                k = st.reserve()
                answers = st.answers
            }
            if (k < 0) break
            try {
                val sock = try {
                    openSocket()
                } catch (_: IOException) {
                    synchronized(hosts) { if (st.answers == answers) st.tried.add(k) }
                    continue // no socket for this one: next address
                }
                sock.use {
                    val t1Wall = wall()
                    NanahoCore.syncRequestPacket(t1Wall, request)
                    val t1Mono = mono()
                    // The late-send limit holds on the stamp handed to the
                    // transport (after the socket call, the stamp reads and the
                    // packet, on every fallback attempt): a datagram leaving later
                    // would break the courtesy spacing on the wire (10.6).
                    if (t1Mono - pollMono > LATE_SEND_NS) return null // too late: keep the addresses
                    try {
                        sock.send(request, request.size, st.addresses[k])
                    } catch (_: IOException) {
                        synchronized(hosts) { if (st.answers == answers) st.tried.add(k) }
                        return@use // nothing left the device: next address
                    }
                    val deadline = t1Mono + timeoutMs * 1_000_000L
                    while (true) {
                        val remainingMs = ((deadline - mono()) / 1_000_000L).toInt()
                        if (remainingMs <= 0) break
                        val len = try {
                            sock.receive(buf, remainingMs)
                        } catch (_: IOException) {
                            -1
                        }
                        if (len < 0) break
                        val t4Wall = wall()
                        val t4Mono = mono()
                        // Ignore stray datagrams; the core checks everything else.
                        if (len >= 32 && (0 until 8).all { buf[24 + it] == request[40 + it] }) {
                            synchronized(hosts) {
                                st.answers++
                                st.start = k
                                st.tried.clear()
                            }
                            return ProbeReply(buf.copyOf(len), len, t1Wall, t1Mono, t4Wall, t4Mono)
                        }
                    }
                    // One datagram went out and nothing answered: this Send is spent.
                    synchronized(hosts) {
                        // A slower timeout must not displace a newer answer.
                        if (st.answers != answers) return null
                        st.tried.add(k)
                        if (st.tried.size >= n) {
                            if (hosts[host] === st) hosts.remove(host)
                        } else {
                            st.start = nextIndex(st.addresses, k, st.tried)
                        }
                    }
                    return null
                }
            } finally {
                synchronized(hosts) { st.inFlight[k]-- }
            }
        }
        // Every address of the cycle is spent and this Send sent nothing (no
        // route after a network change): resolve again on the next Send.
        synchronized(hosts) { if (hosts[host] === st && st.tried.size == n) hosts.remove(host) }
        return null
    }

    companion object {
        /** A Send whose datagram cannot leave this soon after its poll is not sent. */
        const val LATE_SEND_NS = 500_000_000L
        private const val RECEIVE_BYTES = 512

        /**
         * After [current] went silent: the next address not yet [tried] this
         * cycle of the other family, else the next untried one, so every
         * address gets a turn before the cache is dropped.
         */
        internal fun nextIndex(addrs: List<InetAddress>, current: Int, tried: Set<Int>): Int {
            val n = addrs.size
            val v6 = addrs[current] is Inet6Address
            for (step in 1 until n) {
                val k = (current + step) % n
                if (k !in tried && (addrs[k] is Inet6Address) != v6) return k
            }
            for (step in 1 until n) {
                val k = (current + step) % n
                if (k !in tried) return k
            }
            return (current + 1) % n
        }
    }
}

/**
 * Detects a device suspend between two [check] calls (core-contracts 10.1):
 * `elapsedRealtimeNanos` (the engine clock) counts deep sleep, `uptimeMillis`
 * does not, so their difference grows by the time slept. The engine clock is
 * read between two uptime reads, retried when a stall separates them, so a
 * preemption between the reads is never reported as a sleep. Returns the
 * sleep and the engine clock at the check once per suspend of at least 1 s.
 */
class SleepWatch(
    private val elapsedNs: () -> Long,
    private val uptimeNs: () -> Long,
) {
    data class Resume(val sleptNs: Long, val atMono: Long)

    private var lastElapsed = 0L
    private var lastUptime = 0L
    private var primed = false

    @Synchronized
    fun check(): Resume? {
        var elapsed = 0L
        var uptime = 0L
        var ok = false
        for (attempt in 0 until READ_TRIES) {
            val u0 = uptimeNs()
            val e = elapsedNs()
            if (uptimeNs() - u0 <= READ_SPAN_NS) {
                elapsed = e
                uptime = u0
                ok = true
                break
            }
        }
        if (!ok) return null
        val wasPrimed = primed
        val slept = (elapsed - lastElapsed) - (uptime - lastUptime)
        lastElapsed = elapsed
        lastUptime = uptime
        primed = true
        if (!wasPrimed) return null
        return if (slept >= RESUME_MIN_NS) Resume(slept, elapsed) else null
    }

    companion object {
        const val RESUME_MIN_NS = 1_000_000_000L
        /** One check's reads further apart than this straddled a stall. */
        private const val READ_SPAN_NS = 50_000_000L
        private const val READ_TRIES = 3
    }
}
