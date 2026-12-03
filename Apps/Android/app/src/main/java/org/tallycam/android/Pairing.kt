package org.tallycam.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import kotlinx.serialization.json.*
import okhttp3.*
import java.net.InetAddress
import java.security.*
import java.security.cert.CertificateFactory
import java.util.UUID
import javax.crypto.*
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.*

internal fun id() = UUID.randomUUID().toString()
private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
private fun encode(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)
private fun decode(text: String) = Base64.decode(text, Base64.DEFAULT)

internal fun validCrewName(input: String): Boolean {
    val name = input.trim()
    return name.codePointCount(0, name.length) in 1..128 && name.none { it.isISOControl() }
}

internal class PairingStore(context: Context, name: String = "pairing") {
    private val preferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)
    private val alias = "tallycam.pairing.v1"
    private fun key(): Key {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return store.getKey(alias, null) ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }

    fun read(slot: String = "grant"): JsonObject? {
        val saved = preferences.getString(slot, null) ?: return null
        val (iv, ciphertext) = saved.split(".")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, decode(iv)))
        return Json.parseToJsonElement(cipher.doFinal(decode(ciphertext)).decodeToString()).jsonObject
    }

    fun save(pair: JsonObject, slot: String = "grant") {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val value = encode(cipher.iv) + "." + encode(cipher.doFinal(pair.toString().encodeToByteArray()))
        check(preferences.edit().putString(slot, value).commit())
    }

    fun clear() = preferences.edit().clear().commit()

    fun enroll(raw: String, name: String = "Camera operator"): JsonObject {
        require(validCrewName(name))
        val p = Json.parseToJsonElement(raw.trim()).jsonObject
        require(p.number("v") == 1L)
        require(UUID.fromString(p.string("hostId")).toString() == p.string("hostId"))
        require(p.string("dnsName") == p.string("hostId") + ".tallycam.invalid")
        require(p.number("port") in 1..65535 && p.getValue("addresses").jsonArray.isNotEmpty())
        require(UUID.fromString(p.string("inviteId")).toString() == p.string("inviteId"))
        require(p.string("inviteSecret").matches(Regex("[0-9a-f]{32}")))
        val cert = decode(p.string("caDER"))
        require(MessageDigest.getInstance("SHA-256").digest(cert).hex() == p.string("caSHA256"))
        CertificateFactory.getInstance("X.509").generateCertificate(cert.inputStream())
        return JsonObject(p + fields("displayName" to name.trim(), "device" to id(), "credential" to ByteArray(32)
            .also { SecureRandom().nextBytes(it) }.hex())).also(::save)
    }
}

internal fun transport(pair: JsonObject): OkHttpClient {
    val host = pair.string("dnsName")
    val cert = CertificateFactory.getInstance("X.509")
        .generateCertificate(decode(pair.string("caDER")).inputStream())
    val anchors = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
        load(null); setCertificateEntry("director", cert)
    }
    val trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply {
        init(anchors)
    }.trustManagers.filterIsInstance<X509TrustManager>().single()
    val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
    val routes = pair.getValue("addresses").jsonArray.map { it.jsonPrimitive.content }
    return OkHttpClient.Builder()
        .proxy(java.net.Proxy.NO_PROXY)
        .followRedirects(false)
        .connectionSpecs(listOf(ConnectionSpec.Builder(ConnectionSpec.MODERN_TLS)
            .tlsVersions(TlsVersion.TLS_1_3).build()))
        .sslSocketFactory(tls.socketFactory, trust)
        .dns(object : Dns {
            override fun lookup(hostname: String): List<InetAddress> {
                require(hostname == host)
                return routes.flatMap { route ->
                    runCatching { InetAddress.getAllByName(route).toList() }.getOrDefault(emptyList())
                }
            }
        }).build()
}
