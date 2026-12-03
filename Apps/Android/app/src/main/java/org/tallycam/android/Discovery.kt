package org.tallycam.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

internal data class Route(val address: String, val port: Int)

/** DNS-SD locates the paired host. TLS still verifies the original CA and DNS identity. */
@Suppress("DEPRECATION")
internal suspend fun discoverDirector(context: Context, hostId: String): Route? = withTimeoutOrNull(8000) {
    suspendCancellableCoroutine { continuation ->
        val nsd = context.getSystemService(NsdManager::class.java)
        val handler = Handler(Looper.getMainLooper())
        val queue = ArrayDeque<NsdServiceInfo>()
        var resolving = false
        fun resolveNext() {
            if (!continuation.isActive || resolving || queue.isEmpty()) return
            resolving = true
            val listener = object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                    handler.post { resolving = false; resolveNext() }
                }
                override fun onServiceResolved(info: NsdServiceInfo) {
                    handler.post {
                        resolving = false
                        val address = info.host?.hostAddress
                        if (continuation.isActive && info.attributes.entries.firstOrNull { it.key.equals("hostId", ignoreCase = true) }?.value?.decodeToString() == hostId &&
                            address != null && info.port in 1..65535) {
                            continuation.resume(Route(address, info.port))
                        } else resolveNext()
                    }
                }
            }
            runCatching { nsd.resolveService(queue.removeFirst(), listener) }
                .onFailure { resolving = false; resolveNext() }
        }
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) {
                handler.post { if (continuation.isActive) { queue.addLast(info); resolveNext() } }
            }
            override fun onStartDiscoveryFailed(type: String, code: Int) {
                handler.post { if (continuation.isActive) continuation.resume(null) }
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
        }
        // Stop on success as well as timeout/cancellation.
        val stop = Runnable { runCatching { nsd.stopServiceDiscovery(listener) } }
        continuation.invokeOnCancellation { handler.post(stop) }
        try {
            nsd.discoverServices("_tallycam._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
            continuation.context[kotlinx.coroutines.Job]?.invokeOnCompletion { handler.post(stop) }
        } catch (_: RuntimeException) { if (continuation.isActive) continuation.resume(null) }
    }
}
