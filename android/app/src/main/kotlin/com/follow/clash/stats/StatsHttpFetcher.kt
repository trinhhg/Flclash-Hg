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
)

object StatsHttpFetcher {
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 15_000
    private const val MAX_REDIRECTS = 5
    private const val DEFAULT_USER_AGENT = "FlClash/0.9.5 clash-verge"

    fun fetchHeader(
        rawUrl: String,
        userAgent: String?,
        useLocalProxy: Boolean,
        localProxyPort: Int?,
    ): HeaderFetchResult {
        val requestedAtMs = System.currentTimeMillis()
        val effectiveUa = userAgent?.takeIf { it.isNotBlank() } ?: DEFAULT_USER_AGENT

        if (useLocalProxy && localProxyPort != null && localProxyPort > 0) {
            val proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", localProxyPort))
            val proxied = attemptRequest(rawUrl, effectiveUa, proxy, requestedAtMs)
            if (proxied.status != "network_error" && proxied.status != "timeout") {
                return proxied
            }
        }
        return attemptRequest(rawUrl, effectiveUa, Proxy.NO_PROXY, requestedAtMs)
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
                    setRequestProperty("Cache-Control", "no-cache, no-store")
                    setRequestProperty("Pragma", "no-cache")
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
                    if (code !in 200..299) {
                        return HeaderFetchResult(
                            requestedAtMs = requestedAtMs,
                            recordedAtMs = recordedAtMs,
                            status = "http_error",
                            httpStatus = code,
                            parsedHeader = null,
                            errorMessage = "HTTP $code",
                            isTransientFailure = code >= 500 || code == 429 || code == 408,
                        )
                    }

                    val rawHeader = findUserInfoHeader(conn)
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
            )
        }
    }

    private fun findUserInfoHeader(conn: HttpURLConnection): String? {
        conn.getHeaderField("subscription-userinfo")?.let { return it }
        for ((key, values) in conn.headerFields) {
            if (key != null && key.equals("subscription-userinfo", ignoreCase = true)) {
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
