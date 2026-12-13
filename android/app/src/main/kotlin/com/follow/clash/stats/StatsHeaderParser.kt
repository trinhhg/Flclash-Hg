package com.follow.clash.stats

import java.net.URI
import java.net.URLEncoder

data class ParsedHeaderResult(
    val status: String,
    val rawHeader: String?,
    val uploadBytes: Long?,
    val downloadBytes: Long?,
    val totalBytes: Long?,
    val expireEpochSec: Long?,
    val missingFields: List<String>,
    val invalidFields: List<String>,
)

object StatsHeaderParser {
    val expectedFields: List<String> = listOf("upload", "download", "total", "expire")

    private val urlRegex = Regex("""https?://[^\s"'<>]+""", RegexOption.IGNORE_CASE)
    private val secretParamRegex = Regex(
        """(?i)(token|secret|password|auth|key|apikey)=([^&\s;"']+)""",
    )
    private val headerSecretRegex = Regex(
        """(?i)(authorization|subscription-userinfo)\s*:\s*[^\r\n]+""",
    )

    fun parse(rawHeader: String?): ParsedHeaderResult {
        if (rawHeader == null || rawHeader.trim().isEmpty()) {
            return ParsedHeaderResult(
                status = "missing_header",
                rawHeader = null,
                uploadBytes = null,
                downloadBytes = null,
                totalBytes = null,
                expireEpochSec = null,
                missingFields = expectedFields,
                invalidFields = emptyList(),
            )
        }

        val seenKeys = mutableSetOf<String>()
        val values = mutableMapOf<String, Long?>()
        val invalidSet = mutableSetOf<String>()

        for (rawSegment in rawHeader.split(';')) {
            val segment = rawSegment.trim()
            if (segment.isEmpty()) continue

            val eqIndex = segment.indexOf('=')
            if (eqIndex < 0) {
                val bareKey = segment.lowercase()
                if (bareKey == "expire") {
                    seenKeys.add(bareKey)
                    invalidSet.remove(bareKey)
                    values[bareKey] = null
                } else if (bareKey in expectedFields) {
                    seenKeys.add(bareKey)
                    invalidSet.add(bareKey)
                    values[bareKey] = null
                }
                continue
            }

            val key = segment.substring(0, eqIndex).trim().lowercase()
            if (key !in expectedFields) continue

            seenKeys.add(key)
            val rawValue = segment.substring(eqIndex + 1).trim()
            if (key == "expire" && isEmptyPermanentExpire(rawValue)) {
                invalidSet.remove(key)
                values[key] = null
                continue
            }
            val parsed = parseNonNegativeLong(rawValue)
            if (parsed == null) {
                invalidSet.add(key)
                values[key] = null
            } else {
                invalidSet.remove(key)
                values[key] = parsed
            }
        }

        val missingFields = mutableListOf<String>()
        val invalidFields = mutableListOf<String>()
        for (field in expectedFields) {
            if (field !in seenKeys) {
                missingFields.add(field)
            } else if (field in invalidSet) {
                invalidFields.add(field)
            }
        }

        val upload = values["upload"]
        val download = values["download"]
        val total = values["total"]
        val expire = values["expire"]
        val hasAnyValid = upload != null || download != null || total != null || expire != null
        val hasTrafficCounters = upload != null && download != null

        val status = when {
            invalidFields.isEmpty() && hasTrafficCounters -> "ok"
            hasAnyValid -> "partial_header"
            else -> "invalid_header"
        }

        return ParsedHeaderResult(
            status = status,
            rawHeader = rawHeader,
            uploadBytes = upload,
            downloadBytes = download,
            totalBytes = total,
            expireEpochSec = expire,
            missingFields = missingFields.toList(),
            invalidFields = invalidFields.toList(),
        )
    }

    fun sanitizeErrorMessage(
        message: String,
        secretUrl: String? = null,
        maxLength: Int = 300,
    ): String {
        var sanitized = message.replace(Regex("""[\r\n\t]+"""), " ").trim()
        if (!secretUrl.isNullOrBlank()) {
            val trimmed = secretUrl.trim()
            sanitized = sanitized.replace(trimmed, "[REDACTED_URL]")
            runCatching {
                val encoded = URLEncoder.encode(trimmed, "UTF-8")
                sanitized = sanitized.replace(encoded, "[REDACTED_URL]")
            }
        }
        sanitized = urlRegex.replace(sanitized) { match ->
            val raw = match.value
            val uri = runCatching { URI(raw) }.getOrNull()
            val host = uri?.host
            if (uri == null || host.isNullOrBlank()) {
                "[REDACTED_URL]"
            } else {
                val scheme = uri.scheme ?: "https"
                val portPart = if (uri.port > 0) ":${uri.port}" else ""
                "$scheme://$host$portPart/***"
            }
        }
        sanitized = headerSecretRegex.replace(sanitized) { match ->
            "${match.groupValues[1]}: [REDACTED]"
        }
        sanitized = secretParamRegex.replace(sanitized) { match ->
            "${match.groupValues[1]}=[REDACTED]"
        }
        if (sanitized.length > maxLength) {
            sanitized = sanitized.substring(0, maxLength - 3) + "..."
        }
        return sanitized
    }

    private fun isEmptyPermanentExpire(rawValue: String): Boolean {
        if (rawValue.isEmpty()) return true
        val lower = rawValue.lowercase()
        return lower == "null" ||
            lower == "none" ||
            lower == "never" ||
            lower == "-" ||
            lower == "undefined" ||
            lower == "unlimited" ||
            lower == "permanent" ||
            lower == "false" ||
            lower == "-1" ||
            lower == "∞"
    }

    private fun parseNonNegativeLong(rawValue: String): Long? {
        if (rawValue.isEmpty()) return null
        val asLong = rawValue.toLongOrNull()
        if (asLong != null) {
            return if (asLong >= 0L) asLong else null
        }
        val asDouble = rawValue.toDoubleOrNull() ?: return null
        if (!asDouble.isFinite() || asDouble.isNaN() || asDouble < 0.0 ||
            asDouble > 9223372036854774784.0
        ) {
            return null
        }
        return asDouble.toLong()
    }
}
