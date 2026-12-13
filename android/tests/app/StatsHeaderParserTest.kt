package com.follow.clash.stats

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class StatsHeaderParserTest {

    @Test
    fun `parses complete subscription-userinfo header`() {
        val parsed = StatsHeaderParser.parse(
            "upload=1073741824; download=5368709120; total=107374182400; expire=1798732800",
        )
        assertEquals("ok", parsed.status)
        assertEquals(1073741824L, parsed.uploadBytes)
        assertEquals(5368709120L, parsed.downloadBytes)
        assertEquals(107374182400L, parsed.totalBytes)
        assertEquals(1798732800L, parsed.expireEpochSec)
        assertTrue(parsed.missingFields.isEmpty())
        assertTrue(parsed.invalidFields.isEmpty())
    }

    @Test
    fun `handles missing or blank header without zero-fill`() {
        for (input in listOf(null, "", "   ")) {
            val parsed = StatsHeaderParser.parse(input)
            assertEquals("missing_header", parsed.status)
            assertNull(parsed.uploadBytes)
            assertNull(parsed.downloadBytes)
            assertNull(parsed.totalBytes)
            assertNull(parsed.expireEpochSec)
            assertEquals(listOf("upload", "download", "total", "expire"), parsed.missingFields)
        }
    }

    @Test
    fun `treats omitted expire as ok when traffic counters are valid`() {
        val noExpire = StatsHeaderParser.parse("upload=1024; download=2048; total=10995116277760")
        assertEquals("ok", noExpire.status)
        assertEquals(1024L, noExpire.uploadBytes)
        assertEquals(2048L, noExpire.downloadBytes)
        assertEquals(10995116277760L, noExpire.totalBytes)
        assertNull(noExpire.expireEpochSec)
        assertEquals(listOf("expire"), noExpire.missingFields)
    }

    @Test
    fun `treats empty or null expire as ok for permanent plans`() {
        for (raw in listOf(
            "upload=1024; download=2048; total=10995116277760; expire=",
            "upload=1024; download=2048; total=10995116277760; expire=null",
            "upload=1024; download=2048; total=10995116277760; expire=never",
            "upload=1024; download=2048; total=10995116277760; expire=undefined",
            "upload=1024; download=2048; total=10995116277760; expire=unlimited",
            "upload=1024; download=2048; total=10995116277760; expire=-1",
            "upload=1024; download=2048; total=10995116277760; expire",
        )) {
            val parsed = StatsHeaderParser.parse(raw)
            assertEquals("ok", parsed.status)
            assertEquals(1024L, parsed.uploadBytes)
            assertEquals(2048L, parsed.downloadBytes)
            assertNull(parsed.expireEpochSec)
            assertTrue(parsed.invalidFields.isEmpty())
        }
    }

    @Test
    fun `handles partial header and malformed fields`() {
        val partial = StatsHeaderParser.parse("Download = 2048.9 ; total = 1.5e9")
        assertEquals("partial_header", partial.status)
        assertNull(partial.uploadBytes)
        assertEquals(2048L, partial.downloadBytes)
        assertEquals(1500000000L, partial.totalBytes)
        assertNull(partial.expireEpochSec)
        assertEquals(listOf("upload", "expire"), partial.missingFields)

        val invalid = StatsHeaderParser.parse("upload=-5; download=NaN; total=abc; expire=Infinity")
        assertEquals("invalid_header", invalid.status)
        assertNull(invalid.uploadBytes)
        assertNull(invalid.downloadBytes)
        assertNull(invalid.totalBytes)
        assertNull(invalid.expireEpochSec)
        assertEquals(listOf("upload", "download", "total", "expire"), invalid.invalidFields)
    }

    @Test
    fun `sanitizes secret URLs and tokens from error messages`() {
        val secret = "https://sub.example.com/api/v1/subscribe?token=secret999"
        val sanitized = StatsHeaderParser.sanitizeErrorMessage(
            "Timeout fetching $secret\nplease retry",
            secretUrl = secret,
        )
        assertFalse(sanitized.contains("secret999"))
        assertFalse(sanitized.contains("\n"))
        assertTrue(sanitized.contains("[REDACTED_URL]"))

        val anyUrl = StatsHeaderParser.sanitizeErrorMessage(
            "Redirected to https://user:pass@cdn.node.net:8443/hidden/path?k=1",
        )
        assertFalse(anyUrl.contains("hidden"))
        assertFalse(anyUrl.contains("pass"))
        assertTrue(anyUrl.contains("https://cdn.node.net:8443/***"))
    }

    @Test
    fun `computes UTC+8 and custom UTC day boundaries accurately`() {
        val utcCal = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            clear()
            set(2026, Calendar.DECEMBER, 8, 15, 59, 59)
        }
        val beforeMidnightUtc8 = utcCal.timeInMillis
        val atMidnightUtc8 = beforeMidnightUtc8 + 1000L

        assertEquals("2026-12-08", StatsTimeMath.dayKeyFor(beforeMidnightUtc8, tzOffsetMinutes = 480))
        assertEquals(23, StatsTimeMath.hourSlotFor(beforeMidnightUtc8, tzOffsetMinutes = 480))

        assertEquals("2026-12-09", StatsTimeMath.dayKeyFor(atMidnightUtc8, tzOffsetMinutes = 480))
        assertEquals(0, StatsTimeMath.hourSlotFor(atMidnightUtc8, tzOffsetMinutes = 480))

        // Under UTC+7, 16:00:00 UTC is 23:00:00 on 2026-12-08.
        assertEquals("2026-12-08", StatsTimeMath.dayKeyFor(atMidnightUtc8, tzOffsetMinutes = 420))
        assertEquals(23, StatsTimeMath.hourSlotFor(atMidnightUtc8, tzOffsetMinutes = 420))
    }
}
