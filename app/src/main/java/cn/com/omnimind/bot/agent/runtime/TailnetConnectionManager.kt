package cn.com.omnimind.bot.agent.runtime

import android.content.Context
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

internal enum class TailnetConnectionState(val wireValue: String) {
    STOPPED("stopped"),
    STARTING("starting"),
    LOGIN("login"),
    READY("ready"),
    ERROR("error");

    companion object {
        fun fromWire(raw: String?): TailnetConnectionState =
            entries.firstOrNull { it.wireValue == raw?.trim()?.lowercase() } ?: STOPPED
    }
}

internal data class TailnetConnectionSnapshot(
    val state: TailnetConnectionState = TailnetConnectionState.STOPPED,
    val loginUrl: String? = null,
    val ip: String? = null,
    val port: Int? = null,
    val error: String? = null,
    val target: String? = null,
) {
    val isRunning: Boolean
        get() = state == TailnetConnectionState.STARTING ||
            state == TailnetConnectionState.LOGIN ||
            state == TailnetConnectionState.READY

    fun toPayload(): Map<String, Any?> = linkedMapOf(
        "state" to state.wireValue,
        "running" to isRunning,
        "loginUrl" to loginUrl,
        "ip" to ip,
        "port" to port,
        "error" to error,
        "target" to target,
    )
}

internal interface TailnetProcessHandle {
    fun outputStream(): OutputStream
    fun inputStream(): InputStream
    fun errorStream(): InputStream
    fun isAlive(): Boolean
    fun exitCode(): Int?
    fun destroy()
    fun destroyForcibly()
    fun waitFor(timeoutMs: Long): Boolean
}

internal typealias TailnetProcessStarter =
    (List<String>, File) -> TailnetProcessHandle

internal fun defaultTailnetProcessStarter(
    args: List<String>,
    workingDir: File,
): TailnetProcessHandle {
    val builder = ProcessBuilder(args)
    builder.directory(workingDir)
    // Leave stdin as a pipe. The session keeps the stream open for the whole
    // process lifetime so the Go helper never observes EOF.
    val process = builder.start()
    return object : TailnetProcessHandle {
        override fun outputStream(): OutputStream = process.outputStream
        override fun inputStream(): InputStream = process.inputStream
        override fun errorStream(): InputStream = process.errorStream
        override fun isAlive(): Boolean = process.isAlive
        override fun exitCode(): Int? = if (process.isAlive) null else runCatching {
            process.exitValue()
        }.getOrNull()
        override fun destroy() {
            process.destroy()
        }
        override fun destroyForcibly() {
            process.destroyForcibly()
        }
        override fun waitFor(timeoutMs: Long): Boolean =
            process.waitFor(timeoutMs, TimeUnit.MILLISECONDS)
    }
}

internal class TailnetProcessSession(
    private val processStarter: TailnetProcessStarter = ::defaultTailnetProcessStarter,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val onReadyChanged: (TailnetReadyEndpoint?) -> Unit = {
        TailnetTunnelRegistry.updateReady(it)
    },
    private val onSnapshot: (TailnetConnectionSnapshot) -> Unit = {},
) {
    private val lock = Any()
    private var runGeneration = 0L
    private var process: TailnetProcessHandle? = null
    private var stdin: OutputStream? = null
    private var target: TailnetTarget? = null
    private var readerJobs: List<Job> = emptyList()

    @Volatile
    private var currentSnapshot = TailnetConnectionSnapshot()

    fun snapshot(): TailnetConnectionSnapshot = currentSnapshot

    fun hasLiveProcess(): Boolean = synchronized(lock) {
        process?.isAlive() == true
    }

    fun connect(
        executable: File,
        stateDir: File,
        target: TailnetTarget,
        forceRestart: Boolean = false,
    ): TailnetConnectionSnapshot {
        var published: TailnetConnectionSnapshot? = null
        val result = synchronized(lock) {
            if (
                !forceRestart &&
                currentSnapshot.isRunning &&
                this.target == target &&
                process?.isAlive() == true
            ) {
                return@synchronized currentSnapshot
            }
            stopLocked()
            val run = ++runGeneration
            this.target = target
            val starting = TailnetConnectionSnapshot(
                state = TailnetConnectionState.STARTING,
                target = target.address,
            )
            applyLocked(starting)
            published = starting

            if (!stateDir.exists() && !stateDir.mkdirs()) {
                val failed = starting.copy(
                    state = TailnetConnectionState.ERROR,
                    error = "无法创建内置 Tailscale 状态目录。",
                )
                applyLocked(failed)
                published = failed
                return@synchronized failed
            }
            if (!executable.isFile || !executable.canExecute()) {
                val failed = starting.copy(
                    state = TailnetConnectionState.ERROR,
                    error = "内置 Tailscale 组件不可用，请重新安装应用。",
                )
                applyLocked(failed)
                published = failed
                return@synchronized failed
            }

            val started = try {
                processStarter(
                    buildTailnetProcessArgs(executable, stateDir, target),
                    stateDir,
                )
            } catch (error: Throwable) {
                val failed = starting.copy(
                    state = TailnetConnectionState.ERROR,
                    error = error.message?.takeIf { it.isNotBlank() }
                        ?: "无法启动内置 Tailscale。",
                )
                applyLocked(failed)
                published = failed
                return@synchronized failed
            }

            process = started
            // The Go helper reads commands from stdin. Keep this pipe open; do
            // not redirect stdin from /dev/null or close it while running.
            stdin = started.outputStream()
            readerJobs = listOf(
                scope.launch { readStdout(started, run) },
                scope.launch { drainStderr(started) },
                scope.launch { watchExit(started, run) },
            )
            starting
        }
        published?.let(::dispatch)
        return result
    }

    fun disconnect(): TailnetConnectionSnapshot {
        var next = TailnetConnectionSnapshot(state = TailnetConnectionState.STOPPED)
        synchronized(lock) {
            stopLocked()
            target = null
            next = TailnetConnectionSnapshot(state = TailnetConnectionState.STOPPED)
            applyLocked(next)
        }
        dispatch(next)
        return next
    }

    fun fail(message: String): TailnetConnectionSnapshot {
        var next = TailnetConnectionSnapshot(
            state = TailnetConnectionState.ERROR,
            error = message,
        )
        synchronized(lock) {
            val previousTarget = currentSnapshot.target ?: target?.address
            stopLocked()
            target = null
            next = TailnetConnectionSnapshot(
                state = TailnetConnectionState.ERROR,
                error = message,
                target = previousTarget,
            )
            applyLocked(next)
        }
        dispatch(next)
        return next
    }

    fun close() {
        disconnect()
        scope.cancel()
    }

    private fun stopLocked() {
        runGeneration += 1
        val jobs = readerJobs
        readerJobs = emptyList()
        jobs.forEach { it.cancel() }
        val currentStdin = stdin
        stdin = null
        runCatching { currentStdin?.close() }
        val currentProcess = process
        process = null
        if (currentProcess != null) {
            runCatching { currentProcess.destroy() }
            val exited = runCatching { currentProcess.waitFor(500) }.getOrDefault(true)
            if (!exited) {
                runCatching { currentProcess.destroyForcibly() }
            }
        }
        target = null
    }

    private fun applyLocked(next: TailnetConnectionSnapshot) {
        currentSnapshot = next
        val activeTarget = target
        val endpoint = if (
            next.state == TailnetConnectionState.READY &&
            activeTarget != null
        ) {
            val ip = next.ip?.takeIf { it.isNotBlank() }
            val port = next.port?.takeIf { it in 1..65535 }
            if (ip != null && port != null) {
                TailnetReadyEndpoint(target = activeTarget, ip = ip, port = port)
            } else {
                null
            }
        } else {
            null
        }
        onReadyChanged(endpoint)
    }

    private fun dispatch(snapshot: TailnetConnectionSnapshot) {
        runCatching { onSnapshot(snapshot) }
    }

    private fun handleStdoutLine(run: Long, line: String) {
        val event = parseTailnetProcessLine(line) ?: return
        var published: TailnetConnectionSnapshot? = null
        synchronized(lock) {
            if (run != runGeneration) return@synchronized
            val current = currentSnapshot
            val next = when (event) {
                is TailnetProcessEvent.Login -> current.copy(
                    state = TailnetConnectionState.LOGIN,
                    loginUrl = event.url,
                    ip = null,
                    port = null,
                    error = null,
                )
                is TailnetProcessEvent.Ready -> current.copy(
                    state = TailnetConnectionState.READY,
                    loginUrl = null,
                    ip = event.ip,
                    port = event.port,
                    error = null,
                )
                is TailnetProcessEvent.Error -> current.copy(
                    state = TailnetConnectionState.ERROR,
                    loginUrl = null,
                    ip = null,
                    port = null,
                    error = event.message,
                )
            }
            applyLocked(next)
            published = next
        }
        published?.let(::dispatch)
    }

    private suspend fun readStdout(proc: TailnetProcessHandle, run: Long) {
        try {
            proc.inputStream().bufferedReader(Charsets.UTF_8).use { reader ->
                while (true) {
                    val line = reader.readLine() ?: break
                    currentCoroutineContext().ensureActive()
                    handleStdoutLine(run, line)
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Throwable) {
            // Process teardown closes the stream; watchExit owns the failure state.
        }
    }

    private suspend fun drainStderr(proc: TailnetProcessHandle) {
        try {
            proc.errorStream().bufferedReader(Charsets.UTF_8).use { reader ->
                while (true) {
                    reader.readLine() ?: break
                    currentCoroutineContext().ensureActive()
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Throwable) {
            // Best-effort drain only.
        }
    }

    private suspend fun watchExit(proc: TailnetProcessHandle, run: Long) {
        try {
            while (currentCoroutineContext().isActive && proc.isAlive()) {
                delay(50)
            }
        } catch (error: CancellationException) {
            throw error
        }
        val exitCode = runCatching { proc.exitCode() }.getOrNull()
        var published: TailnetConnectionSnapshot? = null
        synchronized(lock) {
            if (run != runGeneration || process !== proc) return@synchronized
            process = null
            stdin = null
            val current = currentSnapshot
            val next = if (current.state == TailnetConnectionState.ERROR) {
                current.copy(loginUrl = null, ip = null, port = null)
            } else {
                current.copy(
                    state = TailnetConnectionState.ERROR,
                    loginUrl = null,
                    ip = null,
                    port = null,
                    error = if (exitCode != null) {
                        "内置 Tailscale 已退出（代码 $exitCode）"
                    } else {
                        "内置 Tailscale 已退出"
                    },
                )
            }
            applyLocked(next)
            published = next
        }
        published?.let(::dispatch)
    }
}

internal class TailnetConnectionManager private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val listeners =
        CopyOnWriteArrayList<(TailnetConnectionSnapshot) -> Unit>()
    private val serviceLeaseSequence = AtomicLong(0L)

    @Volatile
    private var activeServiceLeaseId: String? = null

    private val session = TailnetProcessSession(
        onSnapshot = ::handleSnapshot,
    )

    fun snapshot(): TailnetConnectionSnapshot = session.snapshot()

    fun addListener(listener: (TailnetConnectionSnapshot) -> Unit) {
        listeners += listener
    }

    fun removeListener(listener: (TailnetConnectionSnapshot) -> Unit) {
        listeners -= listener
    }

    fun connect(rawBridgeUrl: String): TailnetConnectionSnapshot {
        val target = parseTailnetTarget(rawBridgeUrl)
        val leaseId = beginServiceLease()
        val snapshot = session.connect(
            executable = tailnetExecutable(appContext),
            stateDir = tailnetStateDir(appContext),
            target = target,
        )
        if (snapshot.isRunning || session.hasLiveProcess()) {
            OmniTailnetService.start(appContext, leaseId)
        } else {
            clearServiceLease(leaseId)
            OmniTailnetService.stop(appContext)
        }
        return snapshot
    }

    fun reconnect(rawBridgeUrl: String): TailnetConnectionSnapshot {
        val target = parseTailnetTarget(rawBridgeUrl)
        val leaseId = beginServiceLease()
        val snapshot = session.connect(
            executable = tailnetExecutable(appContext),
            stateDir = tailnetStateDir(appContext),
            target = target,
            forceRestart = true,
        )
        if (snapshot.isRunning || session.hasLiveProcess()) {
            OmniTailnetService.start(appContext, leaseId)
        } else {
            clearServiceLease(leaseId)
            OmniTailnetService.stop(appContext)
        }
        return snapshot
    }

    fun disconnect(): TailnetConnectionSnapshot {
        activeServiceLeaseId = null
        val snapshot = session.disconnect()
        OmniTailnetService.stop(appContext)
        return snapshot
    }

    fun handleServiceDestroyed(leaseId: String?) {
        if (leaseId == null || leaseId != activeServiceLeaseId) return
        activeServiceLeaseId = null
        val snapshot = session.snapshot()
        if (snapshot.isRunning || session.hasLiveProcess()) {
            session.fail("内置 Tailscale 前台服务已停止，请重新连接。")
        }
    }

    fun handleServiceTimeout(leaseId: String?) {
        if (leaseId == null || leaseId != activeServiceLeaseId) return
        activeServiceLeaseId = null
        val snapshot = session.snapshot()
        if (snapshot.isRunning || session.hasLiveProcess()) {
            session.fail("内置 Tailscale 后台运行受限，请重新连接。")
        }
        OmniTailnetService.stop(appContext)
    }

    private fun beginServiceLease(): String {
        val leaseId = "omni-tailnet-${serviceLeaseSequence.incrementAndGet()}"
        activeServiceLeaseId = leaseId
        return leaseId
    }

    private fun clearServiceLease(leaseId: String) {
        if (activeServiceLeaseId == leaseId) {
            activeServiceLeaseId = null
        }
    }

    private fun handleSnapshot(snapshot: TailnetConnectionSnapshot) {
        if (!snapshot.isRunning && !session.hasLiveProcess()) {
            activeServiceLeaseId = null
            OmniTailnetService.stop(appContext)
        }
        listeners.forEach { listener -> runCatching { listener(snapshot) } }
    }

    companion object {
        @Volatile
        private var INSTANCE: TailnetConnectionManager? = null

        fun getInstance(context: Context): TailnetConnectionManager =
            INSTANCE ?: synchronized(this) {
                INSTANCE ?: TailnetConnectionManager(context.applicationContext).also {
                    INSTANCE = it
                }
            }

        fun getIfInitialized(): TailnetConnectionManager? = INSTANCE

        internal fun tailnetExecutable(context: Context): File {
            val nativeDir = context.applicationInfo.nativeLibraryDir
                ?.takeIf { it.isNotBlank() }
                ?: context.applicationInfo.dataDir
            return File(nativeDir, TAILNET_EXECUTABLE_NAME)
        }

        internal fun tailnetStateDir(context: Context): File =
            File(context.noBackupFilesDir, TAILNET_STATE_DIR_NAME)
    }
}
