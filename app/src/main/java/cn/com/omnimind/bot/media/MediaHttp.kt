package cn.com.omnimind.bot.media

import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Response

internal class MediaHttpException(
    val statusCode: Int?,
    val errorCode: String?,
    message: String,
    cause: Throwable? = null,
) : IllegalStateException(message, cause)

internal data class MediaHttpError(
    val code: String?,
    val message: String?,
)

internal object MediaHttpProtocol {
    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    fun parseErrorEnvelope(bytes: ByteArray): MediaHttpError? {
        if (bytes.isEmpty()) return null
        val text = bytes.toString(Charsets.UTF_8).trim()
        if (!text.startsWith('{')) return null
        val root = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull()
            ?: return null
        val error = root["error"]
        if (error == null) {
            val success = (root["success"] as? JsonPrimitive)?.booleanOrNull
            if (success != false) return null
            return MediaHttpError(
                code = root["code"].primitiveContent(),
                message = root["message"].primitiveContent(),
            )
        }
        return when (error) {
            is JsonObject -> MediaHttpError(
                code = error["code"].primitiveContent(),
                message = error["message"].primitiveContent(),
            )
            is JsonPrimitive -> MediaHttpError(
                code = null,
                message = error.contentOrNull,
            )
            else -> MediaHttpError(code = null, message = null)
        }
    }

    fun requireSuccessfulResponse(statusCode: Int, bytes: ByteArray) {
        val error = parseErrorEnvelope(bytes)
        if (statusCode in 200..299 && error == null) {
            return
        }
        val code = error?.code?.trim()?.takeIf(String::isNotEmpty)
        val message = error?.message?.trim()?.takeIf(String::isNotEmpty) ?: when (statusCode) {
            401, 403 -> "API 鉴权失败，请检查 API Key"
            413 -> "媒体文件过大，请缩小后重试"
            429 -> "请求过于频繁，请稍后重试"
            in 400..499 -> "API 请求参数无效"
            else -> "服务暂时不可用，请稍后重试"
        }
        throw MediaHttpException(
            statusCode = statusCode,
            errorCode = code,
            message = message,
        )
    }

    fun readBodyLimited(response: Response, maxBytes: Long): ByteArray {
        require(maxBytes > 0) { "maxBytes must be positive" }
        val body = response.body ?: return ByteArray(0)
        val declared = body.contentLength()
        if (declared > maxBytes) {
            throw responseTooLarge(maxBytes)
        }
        body.byteStream().use { input ->
            val output = ByteArrayOutputStream(
                declared.takeIf { it in 1..Int.MAX_VALUE.toLong() }?.toInt() ?: 8192
            )
            val buffer = ByteArray(8192)
            var total = 0L
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > maxBytes) {
                    throw responseTooLarge(maxBytes)
                }
                output.write(buffer, 0, count)
            }
            return output.toByteArray()
        }
    }

    private fun responseTooLarge(maxBytes: Long): MediaHttpException =
        MediaHttpException(
            statusCode = null,
            errorCode = "response_too_large",
            message = "返回的文件过大（上限 ${maxBytes / (1024 * 1024)} MB）",
        )

    private fun kotlinx.serialization.json.JsonElement?.primitiveContent(): String? =
        runCatching { this?.jsonPrimitive?.contentOrNull }.getOrNull()
}

internal suspend fun Call.awaitResponse(): Response =
    suspendCancellableCoroutine { continuation ->
        continuation.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, error: IOException) {
                if (!continuation.isCompleted) {
                    continuation.resumeWithException(error)
                }
            }

            override fun onResponse(call: Call, response: Response) {
                if (continuation.isCompleted) {
                    response.close()
                } else {
                    continuation.resume(response)
                }
            }
        })
    }
