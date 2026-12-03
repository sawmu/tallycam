package org.tallycam.android

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class DiscoveryTest {
    @Test fun findsPairedIdentityInDnsSd() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val nsd = context.getSystemService(NsdManager::class.java)
        val host = id()
        val service = NsdServiceInfo().apply {
            serviceType = "_tallycam._tcp."; serviceName = "TallyCam Stage 8"; port = 19245
            setAttribute("hostId", host); setAttribute("major", "1")
        }
        val ready = CountDownLatch(1)
        val registration = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(s: NsdServiceInfo) { ready.countDown() }
            override fun onUnregistrationFailed(s: NsdServiceInfo, code: Int) {}
            override fun onServiceUnregistered(s: NsdServiceInfo) {}
            override fun onRegistrationFailed(s: NsdServiceInfo, code: Int) {}
        }
        nsd.registerService(service, NsdManager.PROTOCOL_DNS_SD, registration)
        try {
            assertTrue(ready.await(8, TimeUnit.SECONDS))
            val route = runBlocking { discoverDirector(context, host) }
            assertEquals(19245, route?.port)
        } finally { nsd.unregisterService(registration) }
    }
}
