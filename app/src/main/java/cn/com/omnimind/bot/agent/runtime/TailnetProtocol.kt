package cn.com.omnimind.bot.agent.runtime

import com.google.gson.JsonElement
import com.google.gson.JsonParser
import java.io.File

internal const val TAILNET_HOSTNAME = "omnibot-phone"
internal const val TAILNET_MODE_DIAL = "dial"
internal const val TAILNET_STATE_DIR_NAME = "omni_tailnet"
internal const val TAILNET_EXECUTABLE_NAME = "libomni_tailnet.so"
internal const val TAILNET_DEFAULT_PORT = 17321
internal const val TAILNET_TUNNEL_HOST = "127.0.0.1"

internal data class TailnetTarget(
    val host: String,
    val port: Int,
) {
    val address: String
        get() = "$host:$port"
}

internal data class TailnetReadyEndpoint(
    /** Dial target host:port (the Mac side); ip is this phone's own tailnet IP. */
    val target: TailnetTarget,
    val ip: String,
    val port: Int,
)

internal sealed interface TailnetProcessEvent {
    data class Login(val url: String) : TailnetProcessEvent
    data class Ready(val ip: String, val port: Int) : TailnetProcessEvent
    data class Error(val message: String) : TailnetProcessEvent
}

/**
 * The Go helper owns Tailscale itself. Android only passes the dial target and
 * consumes the three documented NDJSON event shapes.
 */
internal fun parseTailnetProcessLine(line: String): TailnetProcessEvent? {
    val trimmed = line.trim()
    if (trimmed.isEmpty() || !trimmed.startsWith("{")) return null
    val obj = runCatching { JsonParser.parseString(trimmed).asJsonObject }.getOrNull()
        ?: return null
    return when (obj.get("state")?.jsonStringOrNull()) {
        "login" -> {
            val url = obj.get("url")?.jsonStringOrNull()?.trim().orEmpty()
            if (url.startsWith("https://") || url.startsWith("http://")) {
                TailnetProcessEvent.Login(url)
            } else {
                null
            }
        }
        "ready" -> {
            val ip = obj.get("ip")?.jsonStringOrNull()?.trim().orEmpty()
            val port = obj.get("port")?.jsonIntOrNull()
            if (ip.isNotEmpty() && port != null && port in 1..65535) {
                TailnetProcessEvent.Ready(ip = ip, port = port)
            } else {
                null
            }
        }
        "error" -> {
            val message = obj.get("message")?.jsonStringOrNull()?.trim().orEmpty()
            TailnetProcessEvent.Error(message.ifEmpty { "Tailscale connection failed." })
        }
        else -> null
    }
}

internal fun buildTailnetProcessArgs(
    executable: File,
    stateDir: File,
    target: TailnetTarget,
): List<String> = listOf(
    executable.absolutePath,
    "--mode", TAILNET_MODE_DIAL,
    "--state-dir", stateDir.absolutePath,
    "--hostname", TAILNET_HOSTNAME,
    "--target", target.address,
)

internal fun parseTailnetTarget(rawBridgeUrl: String): TailnetTarget {
    val parsed = parseBridgeUri(rawBridgeUrl)
    val host = parsed.host.trim()
    require(isTailnetIpv4(host)) {
        "Built-in Tailscale requires a 100.x.x.x Tailscale IP bridge URL."
    }
    val port = if (parsed.port > 0) parsed.port else TAILNET_DEFAULT_PORT
    require(port == TAILNET_DEFAULT_PORT) {
        "Built-in Tailscale target must use port $TAILNET_DEFAULT_PORT."
    }
    return TailnetTarget(host = host, port = port)
}

internal fun isTailnetIpv4(host: String): Boolean {
    val parts = host.trim().split('.')
    if (parts.size != 4) return false
    val octets = parts.map { part ->
        if (part.isEmpty() || part.length > 3 || !part.all(Char::isDigit)) return false
        part.toIntOrNull()?.takeIf { it in 0..255 } ?: return false
    }
    return octets[0] == 100 && octets[1] in 64..127
}

internal fun rewriteBridgeUrlThroughTunnel(rawBridgeUrl: String, localPort: Int): String {
    require(localPort in 1..65535) { "Local tunnel port is invalid." }
    val parsed = parseBridgeUri(rawBridgeUrl)
    val path = parsed.path.takeIf { it.isNotBlank() } ?: ""
    val query = parsed.query?.takeIf { it.isNotBlank() }?.let { "?$it" }.orEmpty()
    return "${parsed.scheme}://$TAILNET_TUNNEL_HOST:$localPort$path$query"
}

internal object TailnetTunnelRegistry {
    @Volatile
    private var readyEndpoint: TailnetReadyEndpoint? = null

    fun updateReady(endpoint: TailnetReadyEndpoint?) {
        readyEndpoint = endpoint
    }

    fun readyEndpoint(): TailnetReadyEndpoint? = readyEndpoint

    fun clear() {
        readyEndpoint = null
    }
}

internal class TailnetNotReadyException(message: String) : IllegalStateException(message)

/**
 * Resolves the real transport config for every WebSocket/HTTP call. When the
 * built-in tunnel is enabled this never falls back to the configured host: a
 * missing tunnel or a non-Tailscale target is an error.
 */
internal fun resolveBridgeTransportConfig(
    config: CodexRemoteBridgeConfig,
    ready: TailnetReadyEndpoint? = TailnetTunnelRegistry.readyEndpoint(),
): CodexRemoteBridgeConfig {
    if (!config.useTailnet) return config
    val target = parseTailnetTarget(config.bridgeUrl)
    val endpoint = ready ?: throw TailnetNotReadyException(
        "Built-in Tailscale is not connected. Open Remote PC Bridge settings and connect it first."
    )
    if (endpoint.target != target) {
        throw TailnetNotReadyException(
            "Built-in Tailscale tunnel is connected to ${endpoint.target.address}, not ${target.address}. Reconnect Tailscale."
        )
    }
    if (endpoint.port !in 1..65535) {
        throw TailnetNotReadyException("Built-in Tailscale local tunnel port is invalid.")
    }
    return config.copy(
        bridgeUrl = rewriteBridgeUrlThroughTunnel(config.bridgeUrl, endpoint.port),
        useTailnet = false,
    )
}

private fun JsonElement.jsonStringOrNull(): String? = runCatching {
    if (isJsonNull) null else asString
}.getOrNull()

private fun JsonElement.jsonIntOrNull(): Int? = runCatching {
    if (isJsonNull) null else asInt
}.getOrNull()
