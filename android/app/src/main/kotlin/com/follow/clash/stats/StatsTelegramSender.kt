package com.follow.clash.stats

import java.io.IOException
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import java.util.Locale
import javax.net.ssl.SSLException
import kotlin.math.roundToInt

data class TelegramSendResult(
    val ok: Boolean,
    val statusCode: Int? = null,
    val error: String? = null,
)

data class TelegramDailySourceLine(
    val name: String,
    val dayBytes: Long,
    val usedTotalBytes: Long?,
    val quotaTotalBytes: Long?,
    val expireEpochSec: Long?,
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

    fun buildSendMessagePayload(
        chatId: String,
        text: String,
        parseMode: String? = null,
    ): String {
        val safeChat = escapeJsonString(chatId.trim())
        val safeText = escapeJsonString(text)
        val parseModePart = if (!parseMode.isNullOrBlank()) {
            ""","parse_mode":"${escapeJsonString(parseMode.trim())}""""
        } else {
            ""
        }
        return """{"chat_id":"$safeChat","text":"$safeText","disable_web_page_preview":true$parseModePart}"""
    }

    fun escapeHtml(input: String): String {
        if (input.isEmpty()) return ""
        val sb = StringBuilder(input.length + 8)
        for (ch in input) {
            when (ch) {
                '&' -> sb.append("&amp;")
                '<' -> sb.append("&lt;")
                '>' -> sb.append("&gt;")
                else -> sb.append(ch)
            }
        }
        return sb.toString()
    }

    fun buildProgressBar(ratio: Double, width: Int = 10): String {
        val clamped = ratio.coerceIn(0.0, 1.0)
        val filled = (clamped * width).roundToInt().coerceIn(0, width)
        return "█".repeat(filled) + "░".repeat(width - filled)
    }

    fun formatUtcLabel(tzOffsetMinutes: Int): String {
        if (tzOffsetMinutes == 0) return "UTC+0"
        val sign = if (tzOffsetMinutes >= 0) "+" else "-"
        val abs = kotlin.math.abs(tzOffsetMinutes)
        val h = abs / 60
        val m = abs % 60
        return if (m == 0) "UTC$sign$h" else String.format(Locale.US, "UTC%s%d:%02d", sign, h, m)
    }

    fun formatAutoSyncMessage(
        subscriptionName: String,
        deltaBytes: Long,
        upDeltaBytes: Long,
        downDeltaBytes: Long,
        prevMs: Long,
        currMs: Long,
        todayTotalBytes: Long,
        usedTotalBytes: Long?,
        quotaTotalBytes: Long?,
        expireEpochSec: Long?,
        resetDetected: Boolean,
        tzOffsetMinutes: Int,
        dayStartMinute: Int = 0,
        unitSystem: String = "binary1024",
        displayMode: String = "hybrid",
    ): String {
        val safeName = escapeHtml(subscriptionName)
        val safeDelta = deltaBytes.coerceAtLeast(0L)
        val deltaStr = StatsNotifier.formatTraffic(safeDelta, unitSystem, displayMode)
        val signedDelta = if (safeDelta > 0L) "+$deltaStr" else deltaStr
        val elapsedMs = (currMs - prevMs).coerceAtLeast(0L)
        val elapsedText = StatsNotifier.formatElapsedVi(elapsedMs)
        val prevClock = StatsNotifier.formatClock(prevMs, tzOffsetMinutes)
        val currClock = StatsNotifier.formatClock(currMs, tzOffsetMinutes)
        val step = if (unitSystem == "decimal1000") 1000.0 else 1024.0
        val bytesPerGb = step * step * step
        val rateGbH = if (elapsedMs > 0L && safeDelta > 0L) {
            (safeDelta.toDouble() / bytesPerGb) / (elapsedMs.toDouble() / 3_600_000.0)
        } else {
            0.0
        }
        val rateStr = String.format(Locale.US, "%.2f GB/h", rateGbH)
        val downStr = StatsNotifier.formatTraffic(downDeltaBytes.coerceAtLeast(0L), unitSystem, displayMode)
        val upStr = StatsNotifier.formatTraffic(upDeltaBytes.coerceAtLeast(0L), unitSystem, displayMode)
        val todayStr = StatsNotifier.formatTraffic(todayTotalBytes.coerceAtLeast(0L), unitSystem, displayMode)

        val sb = StringBuilder()
        sb.append("📡 <b>").append(safeName).append("</b>\n")
        sb.append("🕒 <code>").append(prevClock).append(" → ").append(currClock).append("</code>")
        sb.append(" · ").append(elapsedText).append("\n")
        sb.append("━━━━━━━━━━━━━━\n")
        sb.append("📈 Kỳ này: <b>").append(signedDelta).append("</b> (").append(rateStr).append(")\n")
        if (safeDelta > 0L) {
            sb.append("   ↓ ").append(downStr).append("  ·  ↑ ").append(upStr).append("\n")
        }
        sb.append("🔥 Hôm nay: <b>").append(todayStr).append("</b>\n")

        if (usedTotalBytes != null && quotaTotalBytes != null && quotaTotalBytes > 0L) {
            val ratio = (usedTotalBytes.toDouble() / quotaTotalBytes.toDouble()).coerceIn(0.0, 1.0)
            val pct = String.format(Locale.US, "%.1f%%", ratio * 100.0)
            val usedStr = StatsNotifier.formatTraffic(usedTotalBytes, unitSystem, displayMode)
            val totalStr = StatsNotifier.formatTraffic(quotaTotalBytes, unitSystem, if (displayMode == "gbOnly") "gbOnly" else "auto")
            val remain = (quotaTotalBytes - usedTotalBytes).coerceAtLeast(0L)
            val remainStr = StatsNotifier.formatTraffic(remain, unitSystem, displayMode)
            sb.append("📦 Hạn mức: <b>").append(usedStr).append(" / ").append(totalStr).append("</b>\n")
            sb.append("<code>").append(buildProgressBar(ratio)).append("</code> ").append(pct)
            sb.append(" · Còn <b>").append(remainStr).append("</b>\n")
        }

        if (expireEpochSec != null && expireEpochSec > 0L) {
            val expDay = StatsTimeMath.dayKeyFor(expireEpochSec * 1000L, tzOffsetMinutes, dayStartMinute)
            val daysLeft = ((expireEpochSec * 1000L) - currMs).toDouble() / StatsTimeMath.MS_PER_DAY.toDouble()
            val expLabel = if (daysLeft <= 0.0) {
                "$expDay (Đã hết hạn)"
            } else {
                "$expDay (còn ~${kotlin.math.ceil(daysLeft).toInt()} ngày)"
            }
            sb.append("📅 HSD: ").append(expLabel)
        } else {
            sb.append("♾️ Hạn dùng: Vĩnh viễn")
        }

        if (resetDetected) {
            sb.append("\n🔄 <i>Phát hiện nhà cung cấp vừa reset bộ đếm</i>")
        }
        return sb.toString().trimEnd()
    }

    fun formatDailySummaryMessage(
        dayKey: String,
        sources: List<TelegramDailySourceLine>,
        tzOffsetMinutes: Int,
        dayStartMinute: Int = 0,
        unitSystem: String = "binary1024",
        displayMode: String = "hybrid",
    ): String {
        val sorted = sources.sortedWith(
            compareByDescending<TelegramDailySourceLine> { it.dayBytes }
                .thenBy { it.name.lowercase(Locale.US) },
        )
        val totalDayBytes = sorted.sumOf { it.dayBytes.coerceAtLeast(0L) }
        val totalStr = StatsNotifier.formatTraffic(totalDayBytes, unitSystem, displayMode)
        val utcLabel = formatUtcLabel(tzOffsetMinutes)

        val sb = StringBuilder()
        sb.append("🌙 <b>Tổng kết ngày ").append(escapeHtml(dayKey)).append("</b>\n")
        sb.append("🔥 Tổng tiêu thụ: <b>").append(totalStr).append("</b> (").append(sorted.size).append(" nguồn)\n")
        sb.append("━━━━━━━━━━━━━━\n")

        for ((idx, item) in sorted.withIndex()) {
            val dayStr = StatsNotifier.formatTraffic(item.dayBytes.coerceAtLeast(0L), unitSystem, displayMode)
            sb.append(idx + 1).append(". <b>").append(escapeHtml(item.name)).append("</b> — <b>").append(dayStr).append("</b>\n")
            val details = mutableListOf<String>()
            if (item.usedTotalBytes != null && item.quotaTotalBytes != null && item.quotaTotalBytes > 0L) {
                val remain = (item.quotaTotalBytes - item.usedTotalBytes).coerceAtLeast(0L)
                val ratio = (item.usedTotalBytes.toDouble() / item.quotaTotalBytes.toDouble()).coerceIn(0.0, 1.0)
                val pct = String.format(Locale.US, "%.0f%%", ratio * 100.0)
                val remainStr = StatsNotifier.formatTraffic(remain, unitSystem, displayMode)
                details.add("Còn $remainStr ($pct)")
            }
            if (item.expireEpochSec != null && item.expireEpochSec > 0L) {
                val expDay = StatsTimeMath.dayKeyFor(item.expireEpochSec * 1000L, tzOffsetMinutes, dayStartMinute)
                details.add("HSD $expDay")
            } else {
                details.add("Vĩnh viễn")
            }
            if (details.isNotEmpty()) {
                sb.append("   ").append(details.joinToString(" · ")).append("\n")
            }
        }
        sb.append("🕒 Múi giờ chốt ngày: ").append(utcLabel)
        return sb.toString().trimEnd()
    }

    fun formatSmartAlertMessage(
        subscriptionName: String,
        alert: SmartAlertEvent,
        currMs: Long,
        tzOffsetMinutes: Int,
        dayStartMinute: Int = 0,
    ): String {
        val icon = when (alert.kind) {
            SmartAlertKind.QUOTA_THRESHOLD -> if (alert.isCritical) "🚨" else "⚠️"
            SmartAlertKind.EXPIRY_SOON -> "⏳"
            SmartAlertKind.TRAFFIC_SPIKE -> "⚡"
            SmartAlertKind.SUB_REVOKED -> "❌"
        }
        val dayKey = StatsTimeMath.dayKeyFor(currMs, tzOffsetMinutes, dayStartMinute)
        val clock = StatsNotifier.formatClock(currMs, tzOffsetMinutes)
        val header = if (subscriptionName.isNotBlank() && !alert.title.contains(subscriptionName)) {
            "$subscriptionName · ${alert.title}"
        } else {
            alert.title
        }
        return buildString {
            append(icon).append(" <b>").append(escapeHtml(header)).append("</b>\n")
            append("━━━━━━━━━━━━━━\n")
            append(escapeHtml(alert.body)).append("\n")
            append("🕒 ").append(dayKey).append(" ").append(clock).append(" (").append(formatUtcLabel(tzOffsetMinutes)).append(")")
        }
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
        parseMode: String? = null,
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
        val payload = buildSendMessagePayload(chat, text, parseMode)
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
        val text = buildString {
            append("✅ <b>Flclash Hg · Kết nối Telegram thành công</b>\n")
            append("━━━━━━━━━━━━━━\n")
            append("Thông báo đồng bộ chu kỳ, cảnh báo hạn mức và tổng kết ngày sẽ gửi về kênh này.")
        }
        return sendMessage(
            botToken = botToken,
            chatId = chatId,
            text = text,
            apiBaseUrl = apiBaseUrl,
            parseMode = "HTML",
        )
    }
}
