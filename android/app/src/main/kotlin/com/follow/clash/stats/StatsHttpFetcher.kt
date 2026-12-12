package com.follow.clash.stats

import android.util.Base64
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLDecoder

data class HeaderFetchResult(
    val requestedAtMs: Long,
    val recordedAtMs: Long,
    val status: String,
    val httpStatus: Int?,
    val parsedHeader: ParsedHeaderResult?,
    val errorMessage: String?,
    val isTransientFailure: Boolean,
    val wafDetected: Boolean = false,
    val usedFallbackUa: Boolean = false,
    val effectiveUa: String = "",
    val serverHeader: String? = null,
)

object StatsHttpFetcher {
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 15_000
    private const val MAX_REDIRECTS = 5
    const val DEFAULT_USER_AGENT = "clash-verge/v2.0.0"
    const val FALLBACK_USER_AGENT_META = "ClashMeta/1.19.0"
    private const val FALLBACK_RETRY_DELAY_MS = 1_200L

    fun fallbackUserAgentFor(primaryUa: String): String {
        val lower = primaryUa.lowercase()
        return if (lower.contains("verge") || lower.contains("flclash")) {
            FALLBACK_USER_AGENT_META
        } else {
            DEFAULT_USER_AGENT
        }
    }

    fun fetchHeader(
        rawUrl: String,
        userAgent: String?,
        useLocalProxy: Boolean,
        localProxyPort: Int?,
        retry403WithFallbackUa: Boolean = true,
        sleepFn: (Long) -> Unit = { ms -> Thread.sleep(ms) },
    ): HeaderFetchResult {
        val requestedAtMs = System.currentTimeMillis()
        val effectiveUa = userAgent?.takeIf { it.isNotBlank() } ?: DEFAULT_USER_AGENT

        val firstResult = fetchWithOptionalProxy(
            rawUrl = rawUrl,
            ua = effectiveUa,
            useLocalProxy = useLocalProxy,
            localProxyPort = localProxyPort,
            requestedAtMs = requestedAtMs,
        )
        if (firstResult.httpStatus == 403 && retry403WithFallbackUa) {
            val fallbackUa = fallbackUserAgentFor(effectiveUa)
            if (fallbackUa != effectiveUa) {
                runCatching { sleepFn(FALLBACK_RETRY_DELAY_MS) }
                val retried = fetchWithOptionalProxy(
                    rawUrl = rawUrl,
                    ua = fallbackUa,
                    useLocalProxy = useLocalProxy,
                    localProxyPort = localProxyPort,
                    requestedAtMs = System.currentTimeMillis(),
                )
                return retried.copy(usedFallbackUa = true)
            }
        }
        return firstResult
    }

    private fun fetchWithOptionalProxy(
        rawUrl: String,
        ua: String,
        useLocalProxy: Boolean,
        localProxyPort: Int?,
        requestedAtMs: Long,
    ): HeaderFetchResult {
        if (useLocalProxy && localProxyPort != null && localProxyPort > 0) {
            val proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", localProxyPort))
            val proxied = attemptRequest(rawUrl, ua, proxy, requestedAtMs)
            if (proxied.status != "network_error" && proxied.status != "timeout") {
                return proxied
            }
        }
        return attemptRequest(rawUrl, ua, Proxy.NO_PROXY, requestedAtMs)
    }

    private fun attemptRequest(
        rawUrl: String,
        userAgent: String,
        proxy: Proxy,
        requestedAtMs: Long,
    ): HeaderFetchResult {
        try {
            val target = extractBasicAuth(rawUrl)
            var currentUri = target.first
            var authHeader = target.second
            var redirects = 0

            while (true) {
                val url = URL(currentUri.toString())
                val conn = (url.openConnection(proxy) as HttpURLConnection).apply {
                    requestMethod = "GET"
                    instanceFollowRedirects = false
                    connectTimeout = CONNECT_TIMEOUT_MS
                    readTimeout = READ_TIMEOUT_MS
                    useCaches = false
                    setRequestProperty("User-Agent", userAgent)
                    setRequestProperty("Accept", "*/*")
                    setRequestProperty("Accept-Encoding", "gzip")
                    setRequestProperty("Connection", "close")
                    if (authHeader != null) {
                        setRequestProperty("Authorization", authHeader)
                    }
                }

                try {
                    val code = conn.responseCode
                    if (code in 300..399 && redirects < MAX_REDIRECTS) {
                        val location = conn.getHeaderField("Location")
                        if (!location.isNullOrBlank()) {
                            val nextUri = currentUri.resolve(location.trim())
                            if (nextUri.host != currentUri.host || nextUri.port != currentUri.port) {
                                authHeader = null
                            }
                            currentUri = nextUri
                            redirects++
                            continue
                        }
                    }

                    val recordedAtMs = System.currentTimeMillis()
                    val serverHeader = findHeaderIgnoreCase(conn, "server")
                    val wafDetected = detectWaf(conn, serverHeader)

                    if (code !in 200..299) {
                        val isTransient = code >= 500 ||
                            code == 429 ||
                            code == 408 ||
                            (code == 403 && wafDetected)
                        return HeaderFetchResult(
                            requestedAtMs = requestedAtMs,
                            recordedAtMs = recordedAtMs,
                            status = "http_error",
                            httpStatus = code,
                            parsedHeader = null,
                            errorMessage = if (code == 403 && wafDetected) {
                                "HTTP 403 (WAF/Cloudflare)"
                            } else {
                                "HTTP $code"
                            },
                            isTransientFailure = isTransient,
                            wafDetected = wafDetected,
                            usedFallbackUa = false,
                            effectiveUa = userAgent,
                            serverHeader = serverHeader,
                        )
                    }

                    val rawHeader = findHeaderIgnoreCase(conn, "subscription-userinfo")
                    val parsed = StatsHeaderParser.parse(rawHeader)
                    val errorMsg = when (parsed.status) {
                        "missing_header" -> "Missing subscription-userinfo header"
                        "partial_header" -> "Partial header: missing=${parsed.missingFields.joinToString(",")}, invalid=${parsed.invalidFields.joinToString(",")}"
                        "invalid_header" -> "Invalid subscription-userinfo header"
                        else -> null
                    }
                    return HeaderFetchResult(
                        requestedAtMs = requestedAtMs,
                        recordedAtMs = recordedAtMs,
                        status = parsed.status,
                        httpStatus = code,
                        parsedHeader = parsed,
                        errorMessage = errorMsg,
                        isTransientFailure = false,
                        wafDetected = wafDetected,
                        usedFallbackUa = false,
                        effectiveUa = userAgent,
                        serverHeader = serverHeader,
                    )
                } finally {
                    conn.disconnect()
                }
            }
        } catch (e: SocketTimeoutException) {
            return HeaderFetchResult(
                requestedAtMs = requestedAtMs,
                recordedAtMs = System.currentTimeMillis(),
                status = "timeout",
                httpStatus = null,
                parsedHeader = null,
                errorMessage = StatsHeaderParser.sanitizeErrorMessage(
                    e.message ?: "Request timed out",
                    secretUrl = rawUrl,
                ),
                isTransientFailure = true,
                effectiveUa = userAgent,
            )
        } catch (e: IOException) {
            return HeaderFetchResult(
                requestedAtMs = requestedAtMs,
                recordedAtMs = System.currentTimeMillis(),
                status = "network_error",
                httpStatus = null,
                parsedHeader = null,
                errorMessage = StatsHeaderParser.sanitizeErrorMessage(
                    e.message ?: e.javaClass.simpleName,
                    secretUrl = rawUrl,
                ),
                isTransientFailure = true,
                effectiveUa = userAgent,
            )
        } catch (e: Exception) {
            return HeaderFetchResult(
                requestedAtMs = requestedAtMs,
                recordedAtMs = System.currentTimeMillis(),
                status = "network_error",
                httpStatus = null,
                parsedHeader = null,
                errorMessage = StatsHeaderParser.sanitizeErrorMessage(
                    e.message ?: e.javaClass.simpleName,
                    secretUrl = rawUrl,
                ),
                isTransientFailure = false,
                effectiveUa = userAgent,
            )
        }
    }

    private fun detectWaf(conn: HttpURLConnection, serverHeader: String?): Boolean {
        if (!findHeaderIgnoreCase(conn, "cf-ray").isNullOrBlank()) return true
        if (!findHeaderIgnoreCase(conn, "cf-mitigated").isNullOrBlank()) return true
        if (!findHeaderIgnoreCase(conn, "x-waf-event-info").isNullOrBlank()) return true
        val server = serverHeader?.lowercase().orEmpty()
        return server.contains("cloudflare") || server.contains("waf") || server.contains("ddos")
    }

    private fun findHeaderIgnoreCase(conn: HttpURLConnection, targetName: String): String? {
        conn.getHeaderField(targetName)?.let { return it }
        for ((key, values) in conn.headerFields) {
            if (key != null && key.equals(targetName, ignoreCase = true)) {
                return values?.firstOrNull()
            }
        }
        return null
    }

    private fun extractBasicAuth(rawUrl: String): Pair<URI, String?> {
        val uri = URI(rawUrl.trim())
        val rawUserInfo = uri.rawUserInfo
        if (rawUserInfo.isNullOrEmpty()) {
            return uri to null
        }
        val decodedCreds = rawUserInfo.split(':')
            .joinToString(":") { part ->
                runCatching { URLDecoder.decode(part, "UTF-8") }.getOrDefault(part)
            }
        val encoded = Base64.encodeToString(decodedCreds.toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
        val cleanUri = URI(
            uri.scheme,
            null,
            uri.host,
            uri.port,
            uri.rawPath,
            uri.rawQuery,
            uri.rawFragment,
        )
        return cleanUri to "Basic $encoded"
    }
}
