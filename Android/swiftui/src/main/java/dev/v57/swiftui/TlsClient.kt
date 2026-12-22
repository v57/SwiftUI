package dev.v57.swiftui

import android.annotation.SuppressLint
import android.os.Build
import android.util.Log
import java.io.ByteArrayOutputStream
import java.net.Socket
import java.nio.ByteBuffer
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLEngineResult.HandshakeStatus
import javax.net.ssl.SSLEngineResult.Status
import javax.net.ssl.SSLException
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.X509ExtendedTrustManager

/**
 * A TLS client over memory buffers for the Network stand-in (tls.c calls it): encrypted bytes go in with [feed] and
 * come out with [takeOutput]. The system checks the server's chain and name, unless [verify] is off. The caller
 * serializes the calls.
 */
internal class TlsClient(serverName: String, alpn: Array<String>, verify: Boolean) {
    private val engine: SSLEngine
    private var input = ByteBuffer.allocate(32 * 1024).apply { flip() }
    private val output = ByteArrayOutputStream()
    /** Decrypted bytes nobody has read yet. */
    private var plain = ByteBuffer.allocate(0)
    private var packet: ByteBuffer
    private var closed = false

    init {
        val context = SSLContext.getInstance("TLS")
        context.init(null, if (verify) null else arrayOf(TrustAnyone), null)
        engine = if (serverName.isEmpty()) context.createSSLEngine() else context.createSSLEngine(serverName, 443)
        engine.useClientMode = true
        engine.sslParameters = engine.sslParameters.apply {
            protocols = engine.supportedProtocols.filter { it == "TLSv1.2" || it == "TLSv1.3" }.toTypedArray()
            // The name in the certificate; without it the engine checks only the chain.
            if (verify) endpointIdentificationAlgorithm = "HTTPS"
            if (alpn.isNotEmpty() && Build.VERSION.SDK_INT >= 29) applicationProtocols = alpn
        }
        packet = ByteBuffer.allocate(engine.session.packetBufferSize)
        engine.beginHandshake()
    }

    fun feed(bytes: ByteArray) {
        if (input.capacity() - input.remaining() < bytes.size) {
            input = ByteBuffer.allocate((input.remaining() + bytes.size) * 2).put(input).apply { flip() }
        }
        input.compact().put(bytes).flip()
    }

    fun takeOutput(): ByteArray = output.toByteArray().also { output.reset() }

    fun negotiatedProtocol(): String? =
        if (Build.VERSION.SDK_INT >= 29) engine.applicationProtocol?.ifEmpty { null } else null

    /** One handshake step: [DONE], [WANT_INPUT], [UNTRUSTED] or [ERROR]. */
    fun handshake(): Int = try {
        if (advance()) DONE else WANT_INPUT
    } catch (error: SSLException) {
        Log.w("SwiftUI", "TLS: $error")
        // The alert that tells the server why.
        try { wrap(EMPTY.duplicate()) } catch (_: SSLException) {}
        val untrusted = generateSequence<Throwable>(error) { it.cause }.take(8)
            .any { it is CertificateException || it is SSLPeerUnverifiedException }
        if (untrusted) UNTRUSTED else ERROR
    }

    /** Encrypts [bytes] into the output. */
    fun write(bytes: ByteArray): Int = try {
        val source = ByteBuffer.wrap(bytes)
        while (source.hasRemaining()) if (wrap(source) == Status.CLOSED) throw SSLException("closed")
        bytes.size
    } catch (error: SSLException) {
        Log.w("SwiftUI", "TLS: $error")
        ERROR
    }

    /** Decrypts into [into]: how many bytes, or [WANT_INPUT], [CLOSED] or [ERROR]. */
    fun read(into: ByteArray): Int = try {
        while (!plain.hasRemaining() && !closed && unwrap() != Status.BUFFER_UNDERFLOW) advance()
        val count = minOf(into.size, plain.remaining())
        plain.get(into, 0, count)
        if (count > 0) count else if (closed) CLOSED else WANT_INPUT
    } catch (error: SSLException) {
        Log.w("SwiftUI", "TLS: $error")
        ERROR
    }

    /** Does what the handshake asks for; false when it waits for the peer. */
    private fun advance(): Boolean {
        while (true) {
            when (engine.handshakeStatus) {
                HandshakeStatus.NEED_TASK -> while (true) (engine.delegatedTask ?: break).run()
                HandshakeStatus.NEED_WRAP -> if (wrap(EMPTY.duplicate()) == Status.CLOSED) return true
                HandshakeStatus.NOT_HANDSHAKING, HandshakeStatus.FINISHED, null -> return true
                else -> {
                    if (closed) throw SSLException("The server closed the connection")
                    if (unwrap() == Status.BUFFER_UNDERFLOW) return false
                }
            }
        }
    }

    private fun wrap(source: ByteBuffer): Status {
        while (true) {
            packet.clear()
            val result = engine.wrap(source, packet)
            if (result.status == Status.BUFFER_OVERFLOW) {
                packet = ByteBuffer.allocate(maxOf(packet.capacity() * 2, engine.session.packetBufferSize))
                continue
            }
            output.write(packet.array(), 0, packet.position())
            return result.status
        }
    }

    private fun unwrap(): Status {
        if (!input.hasRemaining()) return Status.BUFFER_UNDERFLOW
        var room = engine.session.applicationBufferSize
        while (true) {
            val target = ByteBuffer.allocate(plain.remaining() + room)
            target.put(plain.duplicate())
            val result = engine.unwrap(input, target)
            if (result.status == Status.BUFFER_OVERFLOW) {
                room *= 2
                continue
            }
            plain = target.apply { flip() }
            if (result.status == Status.CLOSED) closed = true
            return result.status
        }
    }

    /** For connections whose owner checks the server itself, or was told by the user not to. */
    @SuppressLint("CustomX509TrustManager", "TrustAllX509TrustManager")
    private object TrustAnyone : X509ExtendedTrustManager() {
        override fun checkClientTrusted(chain: Array<X509Certificate>?, type: String?) {}
        override fun checkClientTrusted(chain: Array<X509Certificate>?, type: String?, socket: Socket?) {}
        override fun checkClientTrusted(chain: Array<X509Certificate>?, type: String?, engine: SSLEngine?) {}
        override fun checkServerTrusted(chain: Array<X509Certificate>?, type: String?) {}
        override fun checkServerTrusted(chain: Array<X509Certificate>?, type: String?, socket: Socket?) {}
        override fun checkServerTrusted(chain: Array<X509Certificate>?, type: String?, engine: SSLEngine?) {}
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    companion object {
        // CNetworkSupport.h's CNS_TLS_ values.
        private const val DONE = 1
        private const val WANT_INPUT = 0
        private const val ERROR = -1
        private const val CLOSED = -2
        private const val UNTRUSTED = -3
        private val EMPTY: ByteBuffer = ByteBuffer.allocate(0)
    }
}
