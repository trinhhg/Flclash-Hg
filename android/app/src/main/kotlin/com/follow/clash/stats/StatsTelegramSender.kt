package com.follow.clash.stats

import com.google.gson.Gson
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

data class TelegramSendResult(
    val ok: Boolean,
    val statusCode: Int? = null,
    val error: String? = null,
)

object StatsTelegramSender {
    private const val CONNECT_TIMEOUT_MS = 10_000
    private const val READ_TIMEOUT_MS = 10_000
    private val gson = Gson()

    fun sanitizeTelegramError(message: String, botToken: String): String {
        var safe = message
        val trimmedToken = botToken.trim()
        if (trimmedToken.isNotEmpty()) {
            safe = safe.replace(trimmedToken, "[REDACTED_TOKEN]")
        }
        return StatsHeaderParser.sanitizeErrorMessage(safe, maxLength = 240)
    }

    fun sendMessage(
        botToken: String,
        chatId: String,
        text: String,
        transport: ((String, String) -> TelegramSendResult)? = null,
    ): TelegramSendResult {
        val token = botToken.trim()
        val chat = chatId.trim()
        if (token.isEmpty() || chat.isEmpty()) {
            return TelegramSendResult(ok = false, error = "Thiếu Bot Token hoặc Chat ID")
        }
        val payload = gson.toJson(
            mapOf(
                "chat_id" to chat,
                "text" to text,
                "disable_web_page_preview" to true,
            ),
        )
        val url = "https://api.telegram.org/bot$token/sendMessage"
        if (transport != null) {
            return runCatching { transport(url, payload) }.getOrElse { err ->
                TelegramSendResult(
                    ok = false,
                    error = sanitizeTelegramError(err.message ?: err.javaClass.simpleName, token),
                )
            }
        }
        return postJson(url, payload, token)
    }

    private fun postJson(url: String, jsonBody: String, botToken: String): TelegramSendResult {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                useCaches = false
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setRequestProperty("Connection", "close")
            }
            conn.outputStream.use { out ->
                out.write(jsonBody.toByteArray(Charsets.UTF_8))
                out.flush()
            }
            val code = conn.responseCode
            if (code in 200..299) {
                TelegramSendResult(ok = true, statusCode = code)
            } else {
                val errBody = runCatching {
                    conn.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull().orEmpty()
                val hint = if (errBody.isNotBlank()) "HTTP $code: $errBody" else "HTTP $code"
                TelegramSendResult(
                    ok = false,
                    statusCode = code,
                    error = sanitizeTelegramError(hint, botToken),
                )
            }
        } catch (e: IOException) {
            TelegramSendResult(
                ok = false,
                error = sanitizeTelegramError(e.message ?: e.javaClass.simpleName, botToken),
            )
        } catch (e: Exception) {
            TelegramSendResult(
                ok = false,
                error = sanitizeTelegramError(e.message ?: e.javaClass.simpleName, botToken),
            )
        } finally {
            conn?.disconnect()
        }
    }

    fun sendTestMessage(botToken: String, chatId: String): TelegramSendResult {
        val text = "Flclash Hg · Kết nối Telegram thành công!\nThông báo đồng bộ và cảnh báo hạn mức sẽ gửi về kênh này."
        return sendMessage(botToken = botToken, chatId = chatId, text = text)
    }
}
