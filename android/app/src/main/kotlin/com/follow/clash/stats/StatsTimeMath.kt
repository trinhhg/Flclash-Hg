package com.follow.clash.stats

import java.util.Calendar
import java.util.Locale
import java.util.TimeZone

object StatsTimeMath {
    const val DEFAULT_TZ_OFFSET_MINUTES = 480
    const val DEFAULT_DAY_START_MINUTE = 0
    const val MIN_TZ_OFFSET_MINUTES = -720
    const val MAX_TZ_OFFSET_MINUTES = 840
    const val MS_PER_MINUTE = 60_000L
    const val MS_PER_DAY = 24L * 60L * MS_PER_MINUTE

    private val utcZone: TimeZone = TimeZone.getTimeZone("UTC")

    fun dayKeyFor(
        utcEpochMs: Long,
        tzOffsetMinutes: Int = DEFAULT_TZ_OFFSET_MINUTES,
        dayStartMinute: Int = DEFAULT_DAY_START_MINUTE,
    ): String {
        val cal = shiftedCalendar(utcEpochMs, tzOffsetMinutes, dayStartMinute)
        val year = cal.get(Calendar.YEAR)
        val month = cal.get(Calendar.MONTH) + 1
        val day = cal.get(Calendar.DAY_OF_MONTH)
        return String.format(Locale.US, "%04d-%02d-%02d", year, month, day)
    }

    fun hourSlotFor(
        utcEpochMs: Long,
        tzOffsetMinutes: Int = DEFAULT_TZ_OFFSET_MINUTES,
        dayStartMinute: Int = DEFAULT_DAY_START_MINUTE,
    ): Int {
        val cal = shiftedCalendar(utcEpochMs, tzOffsetMinutes, dayStartMinute)
        return cal.get(Calendar.HOUR_OF_DAY)
    }

    private fun shiftedCalendar(
        utcEpochMs: Long,
        tzOffsetMinutes: Int,
        dayStartMinute: Int,
    ): Calendar {
        val cal = Calendar.getInstance(utcZone)
        val shiftMs = (tzOffsetMinutes - dayStartMinute).toLong() * MS_PER_MINUTE
        cal.timeInMillis = utcEpochMs + shiftMs
        return cal
    }
}
