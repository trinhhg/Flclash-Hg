package com.follow.clash.stats

import java.io.IOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import javax.net.ssl.SSLException

data class TelegramSendResult(
    val ok: Boolean,
    val statusCode: Int? = null,
    val error: String? = null,
)

object StatsTelegramSender {
    const val DEFAULT_API_BASE_URL = "https://api.telegram.org"
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 15_000
    private val botPrefixRegex = Regex("""^bot(\d+:.*)$""", RegexOption.IGNORE_CASE)
    private val descriptionRegex = Regex("\"description\"\\s*:\\s*\"((?:\\\\.|[^\"\\\\])*)\"")
    private val okFalseRegex = Regex("\"ok\"\\s*:\\s*false")

    fun normalizeBotToken(rawToken: String): String {
        val trimmed = rawToken.trim()
        val match = botPrefixRegex.matchEntire(trimmed)
        return match?.groupValues?.getOrNull(1) ?: trimmed
    }

    fun normalizeApiBaseUrl(rawBaseUrl: String?): String {
        val trimmed = rawBaseUrl?.trim().orEmpty().trimEnd('/')
        if (trimmed.isEmpty()) {
            return DEFAULT_API_BASE_URL
        }
        if (trimmed.startsWith("https://", ignoreCase = true) ||
            trimmed.startsWith("http://", ignoreCase = true)
        ) {
            return trimmed
        }
        return "https://$trimmed"
    }

    fun buildEndpointUrl(botToken: String, apiBaseUrl: String? = null): String {
        val token = normalizeBotToken(botToken)
        val base = normalizeApiBaseUrl(apiBaseUrl)
        return "$base/bot$token/sendMessage"
    }

    fun buildSendMessagePayload(chatId: String, text: String): String {
        val safeChat = escapeJsonString(chatId.trim())
        val safeText = escapeJsonString(text)
        return """{"chat_id":"$safeChat","text":"$safeText","disable_web_page_preview":true}"""
    }

    private fun escapeJsonString(input: String): String {
        val sb = StringBuilder(input.length + 16)
        for (ch in input) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        return sb.toString()
    }

    fun sanitizeTelegramError(message: String, botToken: String): String {
        var safe = message
        val trimmedToken = normalizeBotToken(botToken)
        if (trimmedToken.isNotEmpty()) {
            safe = safe.replace(trimmedToken, "[REDACTED_TOKEN]")
        }
        val rawTrimmed = botToken.trim()
        if (rawTrimmed.isNotEmpty() && rawTrimmed != trimmedToken) {
            safe = safe.replace(rawTrimmed, "[REDACTED_TOKEN]")
        }
        return StatsHeaderParser.sanitizeErrorMessage(safe, maxLength = 240)
    }

    fun sendMessage(
        botToken: String,
        chatId: String,
        text: String,
        apiBaseUrl: String? = null,
        transport: ((String, String) -> TelegramSendResult)? = null,
    ): TelegramSendResult {
        val token = normalizeBotToken(botToken)
        val chat = chatId.trim()
        if (token.isEmpty() || chat.isEmpty()) {
            return TelegramSendResult(ok = false, error = "Thiếu Bot Token hoặc Chat ID")
        }
        if (!token.contains(':')) {
            return TelegramSendResult(
                ok = false,
                error = "Bot Token không đúng định dạng (cần dạng 123456:ABC...)",
            )
        }
        val base = normalizeApiBaseUrl(apiBaseUrl)
        val payload = buildSendMessagePayload(chat, text)
        val url = "$base/bot$token/sendMessage"
        if (transport != null) {
            return runCatching { transport(url, payload) }.getOrElse { err ->
                TelegramSendResult(
                    ok = false,
                    error = sanitizeTelegramError(err.message ?: err.javaClass.simpleName, token),
                )
            }
        }
        return postJson(url, payload, token, base)
    }

    private fun extractDescription(body: String): String? {
        val match = descriptionRegex.find(body) ?: return null
        val raw = match.groupValues.getOrNull(1) ?: return null
        return raw.replace("\\\"", "\"").replace("\\\\", "\\").trim().takeIf { it.isNotEmpty() }
    }

    private fun formatHttpFailure(code: Int, body: String): String {
        val desc = extractDescription(body)
        return when {
            code == 401 -> "HTTP 401 Unauthorized (kiểm tra lại Bot Token)"
            code == 400 && desc?.contains("chat not found", ignoreCase = true) == true ->
                "HTTP 400: Không tìm thấy Chat ID (hãy nhắn /start cho bot trước)"
            !desc.isNullOrEmpty() -> "HTTP $code: $desc"
            body.isNotBlank() -> "HTTP $code: $body"
            else -> "HTTP $code"
        }
    }

    private fun formatNetworkFailure(e: Throwable, baseUrl: String): String {
        val baseMsg = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName
        val isDefaultHost = baseUrl.contains("api.telegram.org", ignoreCase = true)
        val isBlockedHint = isDefaultHost && (
            e is SocketTimeoutException ||
                e is ConnectException ||
                e is UnknownHostException ||
                e is SSLException
            )
        return if (isBlockedHint) {
            "$baseMsg (nhà mạng có thể đang chặn api.telegram.org — hãy bật VPN hoặc đặt Telegram API Proxy URL)"
        } else {
            baseMsg
        }
    }

    private fun postJson(
        url: String,
        jsonBody: String,
        botToken: String,
        baseUrl: String,
    ): TelegramSendResult {
        var conn: HttpURLConnection? = null
        return try {
            val bodyBytes = jsonBody.toByteArray(Charsets.UTF_8)
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                useCaches = false
                setFixedLengthStreamingMode(bodyBytes.size)
                setRequestProperty("User-Agent", "FlClash-Hg/1.0")
                setRequestProperty("Accept", "application/json")
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setRequestProperty("Connection", "close")
            }
            conn.outputStream.use { out ->
                out.write(bodyBytes)
                out.flush()
            }
            val code = conn.responseCode
            if (code in 200..299) {
                val okBody = runCatching {
                    conn.inputStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull().orEmpty()
                if (okFalseRegex.containsMatchIn(okBody)) {
                    TelegramSendResult(
                        ok = false,
                        statusCode = code,
                        error = sanitizeTelegramError(formatHttpFailure(code, okBody), botToken),
                    )
                } else {
                    TelegramSendResult(ok = true, statusCode = code)
                }
            } else {
                val errBody = runCatching {
                    conn.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull().orEmpty()
                TelegramSendResult(
                    ok = false,
                    statusCode = code,
                    error = sanitizeTelegramError(formatHttpFailure(code, errBody), botToken),
                )
            }
        } catch (e: IOException) {
            TelegramSendResult(
                ok = false,
                error = sanitizeTelegramError(formatNetworkFailure(e, baseUrl), botToken),
            )
        } catch (e: Exception) {
            TelegramSendResult(
                ok = false,
                error = sanitizeTelegramError(formatNetworkFailure(e, baseUrl), botToken),
            )
        } finally {
            conn?.disconnect()
        }
    }

    fun sendTestMessage(
        botToken: String,
        chatId: String,
        apiBaseUrl: String? = null,
    ): TelegramSendResult {
        val text = "Flclash Hg · Kết nối Telegram thành công!\nThông báo đồng bộ và cảnh báo hạn mức sẽ gửi về kênh này."
        return sendMessage(
            botToken = botToken,
            chatId = chatId,
            text = text,
            apiBaseUrl = apiBaseUrl,
        )
    }
}
