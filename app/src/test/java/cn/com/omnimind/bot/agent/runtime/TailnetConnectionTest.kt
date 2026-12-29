package cn.com.omnimind.bot.agent.runtime

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.nio.file.Files

class TailnetConnectionTest {
    @Test
    fun `parses documented tailnet NDJSON events and ignores malformed lines`() {
        assertEquals(
            TailnetProcessEvent.Login("https://login.tailscale.com/a/secret"),
            parseTailnetProcessLine(
                """{"state":"login","url":"https://login.tailscale.com/a/secret"}""",
            ),
        )
        assertEquals(
            TailnetProcessEvent.Ready(ip = "100.70.1.2", port = 43123),
            parseTailnetProcessLine(
                """{"state":"ready","ip":"100.70.1.2","port":43123}""",
            ),
        )
        assertEquals(
            TailnetProcessEvent.Error("network unavailable"),
            parseTailnetProcessLine(
                """{"state":"error","message":"network unavailable"}""",
            ),
        )
        assertNull(parseTailnetProcessLine(""))
        assertNull(parseTailnetProcessLine("not json"))
        assertNull(parseTailnetProcessLine("""{"state":"login","url":""}"""))
        assertNull(parseTailnetProcessLine("""{"state":"ready","ip":"100.70.1.2","port":0}"""))
        assertNull(parseTailnetProcessLine("""{"state":"ready","ip":"","port":43123}"""))
    }

    @Test
    fun `builds the dialer command line with private state dir and fixed hostname`() {
        val executable = File("/data/app/lib/arm64/libomni_tailnet.so")
        val stateDir = File("/data/user/0/example/files/omni_tailnet")
        val args = buildTailnetProcessArgs(
            executable = executable,
            stateDir = stateDir,
            target = TailnetTarget("100.64.0.1", 17321),
        )
        assertEquals(
            listOf(
                executable.absolutePath,
                "--mode", "dial",
                "--state-dir", stateDir.absolutePath,
                "--hostname", "omnibot-phone",
                "--target", "100.64.0.1:17321",
            ),
            args,
        )
    }

    @Test
    fun `tailnet target only accepts CGNAT Tailscale IPv4 addresses`() {
        assertTrue(isTailnetIpv4("100.64.0.1"))
        assertTrue(isTailnetIpv4("100.127.255.254"))
        assertFalse(isTailnetIpv4("100.63.255.255"))
        assertFalse(isTailnetIpv4("100.128.0.1"))
        assertFalse(isTailnetIpv4("192.168.1.10"))
        assertFalse(isTailnetIpv4("8.8.8.8"))
        assertFalse(isTailnetIpv4("100.64.0"))
        assertFalse(isTailnetIpv4("100.64.0.256"))

        assertEquals(
            TailnetTarget("100.64.1.2", 17321),
            parseTailnetTarget("ws://100.64.1.2:17321/codex"),
        )
        assertEquals(
            TailnetTarget("100.64.1.2", 17321),
            parseTailnetTarget("100.64.1.2"),
        )
        assertTrue(
            runCatching { parseTailnetTarget("ws://100.64.1.2:20400/codex") }
                .exceptionOrNull() is IllegalArgumentException,
        )
        assertTrue(
            runCatching { parseTailnetTarget("ws://192.168.1.10:17321/codex") }
                .exceptionOrNull() is IllegalArgumentException,
        )
    }

    @Test
    fun `tailnet transport uses only the current local tunnel port and never falls back`() {
        TailnetTunnelRegistry.clear()
        val directConfig = CodexRemoteBridgeConfig(
            enabled = true,
            bridgeUrl = "ws://192.168.1.10:17321/codex",
            authToken = "bridge-token",
            cwd = "/Users/name/project",
            useTailnet = false,
        )
        assertEquals(directConfig, resolveBridgeTransportConfig(directConfig))

        val tailnetConfig = directConfig.copy(
            bridgeUrl = "ws://100.64.1.2:17321/codex",
            useTailnet = true,
        )
        val notReady = runCatching { resolveBridgeTransportConfig(tailnetConfig) }
            .exceptionOrNull()
        assertTrue(notReady is TailnetNotReadyException)

        val target = TailnetTarget("100.64.1.2", 17321)
        TailnetTunnelRegistry.updateReady(
            TailnetReadyEndpoint(target = target, ip = "100.70.0.2", port = 45678),
        )
        val resolved = resolveBridgeTransportConfig(tailnetConfig)
        assertEquals("ws://127.0.0.1:45678/codex", resolved.bridgeUrl)
        assertFalse(resolved.useTailnet)
        assertEquals("bridge-token", resolved.authToken)
        assertEquals("/Users/name/project", resolved.cwd)
        assertEquals(
            "ws://127.0.0.1:45678/codex",
            normalizeCodexBridgeWebSocketUrl(resolved.bridgeUrl),
        )
        assertEquals(
            "http://127.0.0.1:45678/health",
            normalizeCodexBridgeHealthUrl(resolved.bridgeUrl),
        )
        assertEquals(
            "http://127.0.0.1:45678/fs/upload",
            normalizeCodexBridgeFsUploadUrl(resolved.bridgeUrl),
        )

        // A backend restart that changes the local forwarder port must switch
        // every later transport call to the new loopback port.
        TailnetTunnelRegistry.updateReady(
            TailnetReadyEndpoint(target = target, ip = "100.70.0.2", port = 45679),
        )
        assertEquals(
            "ws://127.0.0.1:45679/codex",
            resolveBridgeTransportConfig(tailnetConfig).bridgeUrl,
        )

        // A ready tunnel bound to another Mac must never receive this
        // configuration's token, even if the configured tailnet IP changed.
        val otherTarget = TailnetTarget("100.64.9.9", 17321)
        TailnetTunnelRegistry.updateReady(
            TailnetReadyEndpoint(target = otherTarget, ip = "100.70.0.2", port = 45679),
        )
        val mismatched = runCatching { resolveBridgeTransportConfig(tailnetConfig) }
            .exceptionOrNull()
        assertTrue(mismatched is TailnetNotReadyException)

        val invalidTarget = tailnetConfig.copy(bridgeUrl = "ws://192.168.1.10:17321/codex")
        assertTrue(
            runCatching { resolveBridgeTransportConfig(invalidTarget) }
                .exceptionOrNull() is IllegalArgumentException,
        )
        TailnetTunnelRegistry.clear()
    }

    @Test
    fun `probe reports not connected or stale target without touching any host`() = runBlocking {
        TailnetTunnelRegistry.clear()
        val config = CodexRemoteBridgeConfig(
            enabled = true,
            bridgeUrl = "ws://100.64.1.2:17321/codex",
            authToken = "bridge-token",
            cwd = "/Users/name/project",
            useTailnet = true,
        )
        val probe = probeCodexRemoteBridge(config)
        assertFalse(probe.ready)
        assertTrue(probe.error.orEmpty().contains("Built-in Tailscale is not connected"))

        TailnetTunnelRegistry.updateReady(
            TailnetReadyEndpoint(
                target = TailnetTarget("100.64.9.9", 17321),
                ip = "100.70.0.2",
                port = 45678,
            ),
        )
        val staleProbe = probeCodexRemoteBridge(config)
        assertFalse(staleProbe.ready)
        assertTrue(staleProbe.error.orEmpty().contains("100.64.9.9"))
        TailnetTunnelRegistry.clear()
    }

    @Test
    fun `process session tracks login ready port changes errors exits and disconnect`() =
        runBlocking {
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            val executable = tempExecutable()
            val stateDir = Files.createTempDirectory("omni-tailnet-state").toFile()
            val fake = FakeProcess()
            val processes = ArrayDeque<FakeProcess>().apply { add(fake) }
            var startedArgs: List<String>? = null
            var startedDir: File? = null
            val readyChanges = mutableListOf<TailnetReadyEndpoint?>()
            val session = TailnetProcessSession(
                processStarter = { args, workingDir ->
                    startedArgs = args
                    startedDir = workingDir
                    processes.removeFirst()
                },
                scope = scope,
                onReadyChanged = { synchronized(readyChanges) { readyChanges += it } },
            )
            try {
                val target = TailnetTarget("100.64.1.2", 17321)
                val starting = session.connect(executable, stateDir, target)
                assertEquals(TailnetConnectionState.STARTING, starting.state)
                assertEquals(
                    buildTailnetProcessArgs(executable, stateDir, target),
                    startedArgs,
                )
                assertEquals(stateDir, startedDir)
                assertTrue(session.hasLiveProcess())
                assertFalse(fake.stdin.closed)

                fake.emit("""{"state":"login","url":"https://login.tailscale.com/a/abc"}""")
                await { session.snapshot().state == TailnetConnectionState.LOGIN }
                assertEquals(
                    "https://login.tailscale.com/a/abc",
                    session.snapshot().loginUrl,
                )

                fake.emit("""{"state":"ready","ip":"100.70.0.2","port":41001}""")
                await { session.snapshot().state == TailnetConnectionState.READY }
                assertEquals(41001, session.snapshot().port)
                assertEquals("100.70.0.2", session.snapshot().ip)
                assertEquals(
                    TailnetReadyEndpoint(TailnetTarget("100.64.1.2", 17321), "100.70.0.2", 41001),
                    readyChanges.lastOrNull(),
                )

                // The Go helper may restart its forwarder and report a new port.
                fake.emit("""{"state":"ready","ip":"100.70.0.2","port":41002}""")
                await { session.snapshot().port == 41002 }
                assertEquals(
                    TailnetReadyEndpoint(TailnetTarget("100.64.1.2", 17321), "100.70.0.2", 41002),
                    readyChanges.lastOrNull(),
                )

                fake.emit("""{"state":"error","message":"backend restarting"}""")
                await { session.snapshot().state == TailnetConnectionState.ERROR }
                assertEquals("backend restarting", session.snapshot().error)
                assertNull(readyChanges.lastOrNull())
                assertNull(session.snapshot().port)

                fake.emit("""{"state":"ready","ip":"100.70.0.2","port":41003}""")
                await { session.snapshot().state == TailnetConnectionState.READY }
                assertEquals(41003, session.snapshot().port)

                val stopped = session.disconnect()
                assertEquals(TailnetConnectionState.STOPPED, stopped.state)
                assertTrue(fake.stdin.closed)
                assertFalse(fake.isAlive())
                assertFalse(session.hasLiveProcess())
                assertNull(readyChanges.lastOrNull())

                val reconnected = FakeProcess()
                processes += reconnected
                val reconnectStarting = session.connect(executable, stateDir, target)
                assertEquals(TailnetConnectionState.STARTING, reconnectStarting.state)
                assertFalse(reconnected.stdin.closed)
                reconnected.emit("""{"state":"ready","ip":"100.70.0.2","port":41004}""")
                await { session.snapshot().state == TailnetConnectionState.READY }
                assertEquals(41004, session.snapshot().port)

                reconnected.finish(9)
                await { session.snapshot().state == TailnetConnectionState.ERROR }
                assertTrue(session.snapshot().error.orEmpty().contains("9"))
                assertNull(readyChanges.lastOrNull())
                assertFalse(session.hasLiveProcess())
            } finally {
                session.close()
                executable.parentFile?.deleteRecursively()
                stateDir.deleteRecursively()
            }
        }

    @Test
    fun `forced restart replaces a live process and fail stops it with an error snapshot`() =
        runBlocking {
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            val executable = tempExecutable()
            val stateDir = Files.createTempDirectory("omni-tailnet-state").toFile()
            val first = FakeProcess()
            val second = FakeProcess()
            val processes = ArrayDeque<FakeProcess>().apply {
                add(first)
                add(second)
            }
            val session = TailnetProcessSession(
                processStarter = { _, _ -> processes.removeFirst() },
                scope = scope,
            )
            try {
                val target = TailnetTarget("100.64.1.2", 17321)
                session.connect(executable, stateDir, target)
                assertFalse(first.stdin.closed)
                val restarted = session.connect(
                    executable,
                    stateDir,
                    target,
                    forceRestart = true,
                )
                assertEquals(TailnetConnectionState.STARTING, restarted.state)
                assertTrue(first.stdin.closed)
                assertFalse(first.isAlive())
                assertFalse(second.stdin.closed)
                assertTrue(second.isAlive())
                second.emit("""{"state":"ready","ip":"100.70.0.2","port":42001}""")
                await { session.snapshot().state == TailnetConnectionState.READY }
                assertEquals(42001, session.snapshot().port)

                val failed = session.fail("foreground timeout")
                assertEquals(TailnetConnectionState.ERROR, failed.state)
                assertEquals("foreground timeout", failed.error)
                assertTrue(second.stdin.closed)
                assertFalse(second.isAlive())
                assertFalse(session.hasLiveProcess())
            } finally {
                session.close()
                executable.parentFile?.deleteRecursively()
                stateDir.deleteRecursively()
            }
        }

    @Test
    fun `missing native executable yields an error without starting a process`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        var started = false
        val session = TailnetProcessSession(
            processStarter = { _, _ ->
                started = true
                error("must not start")
            },
            scope = scope,
        )
        val stateDir = Files.createTempDirectory("omni-tailnet-state").toFile()
        try {
            val state = session.connect(
                executable = File(stateDir, "missing-libomni_tailnet.so"),
                stateDir = stateDir,
                target = TailnetTarget("100.64.1.2", 17321),
            )
            assertEquals(TailnetConnectionState.ERROR, state.state)
            assertTrue(state.error.orEmpty().contains("内置 Tailscale"))
            assertFalse(started)
        } finally {
            session.close()
            stateDir.deleteRecursively()
        }
    }

    private suspend fun await(
        timeoutMs: Long = 3_000,
        condition: () -> Boolean,
    ) {
        withTimeout(timeoutMs) {
            while (!condition()) {
                delay(10)
            }
        }
    }

    private fun tempExecutable(): File {
        val dir = Files.createTempDirectory("omni-tailnet-bin").toFile()
        val file = File(dir, "libomni_tailnet.so")
        file.writeText("#!/bin/sh\nexit 0\n")
        assertTrue(file.setExecutable(true))
        return file
    }

    private class FakeProcess : TailnetProcessHandle {
        private val stdoutSink = PipedOutputStream()
        private val stdout = PipedInputStream(stdoutSink)
        private val stderrSink = PipedOutputStream()
        private val stderr = PipedInputStream(stderrSink)
        val stdin = TrackingOutputStream()

        @Volatile
        private var alive = true

        @Volatile
        private var exit: Int? = null

        override fun outputStream(): OutputStream = stdin
        override fun inputStream() = stdout
        override fun errorStream() = stderr
        override fun isAlive(): Boolean = alive
        override fun exitCode(): Int? = exit

        override fun destroy() {
            finish(143)
        }

        override fun destroyForcibly() {
            finish(137)
        }

        override fun waitFor(timeoutMs: Long): Boolean = true

        fun emit(line: String) {
            stdoutSink.write("$line\n".toByteArray(Charsets.UTF_8))
            stdoutSink.flush()
        }

        fun finish(code: Int?) {
            if (!alive) return
            alive = false
            exit = code
            runCatching { stdoutSink.close() }
            runCatching { stderrSink.close() }
        }
    }

    private class TrackingOutputStream : ByteArrayOutputStream() {
        @Volatile
        var closed = false

        override fun close() {
            closed = true
            super.close()
        }
    }
}
