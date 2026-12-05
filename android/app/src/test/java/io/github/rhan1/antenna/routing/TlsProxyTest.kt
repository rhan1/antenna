package io.github.rhan1.antenna.routing

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.*
import org.junit.Test
import java.net.ServerSocket
import java.net.Socket
import javax.net.ssl.SSLServerSocket
import kotlin.concurrent.thread

class TlsProxyTest {
    @Test fun tlsProxySupportsAbsoluteAndConnectRequests() {
        val cert = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
        val serverCerts = HandshakeCertificates.Builder().heldCertificate(cert).build()
        val clientCerts = HandshakeCertificates.Builder().addTrustedCertificate(cert.certificate).build()
        val target = MockWebServer(); target.useHttps(serverCerts.sslSocketFactory(), false); target.enqueue(MockResponse().setBody("secure")); target.start()
        val context = javax.net.ssl.SSLContext.getInstance("TLS").apply { init(arrayOf(serverCerts.keyManager), arrayOf(serverCerts.trustManager), null) }
        val proxyServer = context.serverSocketFactory.createServerSocket(0) as SSLServerSocket
        proxyServer.soTimeout = 30000
        val worker = thread(isDaemon = true) {
            repeat(4) {
                proxyServer.accept().use { socket ->
                    socket.soTimeout = 30000
                    val input = socket.getInputStream(); val out = socket.getOutputStream()
                    fun line(): String { val bytes = ArrayList<Byte>(); while (true) { val b = input.read(); if (b < 0 || b == 10) break; if (b != 13) bytes.add(b.toByte()) }; return bytes.toByteArray().decodeToString() }
                    val request = line(); val headers = mutableListOf<String>(); while (true) { val h = line(); if (h.isEmpty()) break; headers.add(h) }
                    if (request.startsWith("CONNECT")) {
                        if (headers.none { it.equals("Proxy-Authorization: Basic dXNlci1leGFtcGxlOnBhc3MtZXhhbXBsZQ==", true) }) { out.write("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 0\r\n\r\n".toByteArray()); out.flush() }
                        else Socket("localhost", target.port).use { upstream ->
                            out.write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray()); out.flush()
                            val forward = thread(isDaemon = true) { runCatching { input.copyTo(upstream.getOutputStream()); upstream.shutdownOutput() } }
                            runCatching { upstream.getInputStream().copyTo(out) }; forward.join(10000)
                        }
                    } else {
                        if (headers.any { it.equals("Proxy-Authorization: Basic dXNlci1leGFtcGxlOnBhc3MtZXhhbXBsZQ==", true) }) out.write("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nplain".toByteArray())
                        else out.write("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
                        out.flush()
                    }
                }
            }
        }
        val proxy = ProxyConfig("localhost", proxyServer.localPort, ProxyScheme.HTTPS, "user-example", "pass-example")
        // The first HTTP request demonstrates a surfaced 407; the CONNECT request sends preemptive credentials.
        val base = proxyClient(proxy, clientCerts.sslSocketFactory()).newBuilder().dns { listOf(java.net.InetAddress.getByName("127.0.0.1")) }.sslSocketFactory(clientCerts.sslSocketFactory(), clientCerts.trustManager).build()
        val noAuth = proxyClient(proxy.copy(username = null, password = null), clientCerts.sslSocketFactory()).newBuilder().dns { listOf(java.net.InetAddress.getByName("127.0.0.1")) }.build()
        noAuth.newCall(Request.Builder().url("http://example.com/").build()).execute().use { assertEquals(407, it.code) }
        base.newCall(Request.Builder().url("http://example.com/").build()).execute().use { assertEquals("plain", it.body.string()) }
        base.newCall(Request.Builder().url("https://localhost:${target.port}/").build()).execute().use { assertEquals("secure", it.body.string()) }
        worker.join(10000); proxyServer.close(); target.shutdown()
    }
}
