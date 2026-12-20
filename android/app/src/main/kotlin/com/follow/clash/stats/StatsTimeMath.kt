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

    fun currentSlotBoundaryUtcMs(
        utcEpochMs: Long,
        intervalMinutes: Int,
        tzOffsetMinutes: Int = DEFAULT_TZ_OFFSET_MINUTES,
        dayStartMinute: Int = DEFAULT_DAY_START_MINUTE,
    ): Long {
        val intervalMs = intervalMinutes.coerceAtLeast(15).toLong() * MS_PER_MINUTE
        val shiftMs = (tzOffsetMinutes - dayStartMinute).toLong() * MS_PER_MINUTE
        val shiftedMs = utcEpochMs + shiftMs
        val dayStartShiftedMs = Math.floorDiv(shiftedMs, MS_PER_DAY) * MS_PER_DAY
        val elapsedInDayMs = shiftedMs - dayStartShiftedMs
        val slotShiftedMs = dayStartShiftedMs + (elapsedInDayMs / intervalMs) * intervalMs
        return slotShiftedMs - shiftMs
    }

    fun nextAlignedBoundaryUtcMs(
        utcEpochMs: Long,
        intervalMinutes: Int,
        tzOffsetMinutes: Int = DEFAULT_TZ_OFFSET_MINUTES,
        dayStartMinute: Int = DEFAULT_DAY_START_MINUTE,
        minLeadMs: Long = 10_000L,
    ): Long {
        val intervalMs = intervalMinutes.coerceAtLeast(15).toLong() * MS_PER_MINUTE
        val shiftMs = (tzOffsetMinutes - dayStartMinute).toLong() * MS_PER_MINUTE
        val shiftedMs = utcEpochMs + shiftMs
        val dayStartShiftedMs = Math.floorDiv(shiftedMs, MS_PER_DAY) * MS_PER_DAY
        val elapsedInDayMs = shiftedMs - dayStartShiftedMs
        val nextInDay = ((elapsedInDayMs / intervalMs) + 1L) * intervalMs
        val nextShiftedMs = if (nextInDay >= MS_PER_DAY) {
            dayStartShiftedMs + MS_PER_DAY
        } else {
            dayStartShiftedMs + nextInDay
        }
        val candidate = nextShiftedMs - shiftMs
        return if (candidate - utcEpochMs < minLeadMs) {
            nextAlignedBoundaryUtcMs(
                utcEpochMs = candidate + 1_000L,
                intervalMinutes = intervalMinutes,
                tzOffsetMinutes = tzOffsetMinutes,
                dayStartMinute = dayStartMinute,
                minLeadMs = 0L,
            )
        } else {
            candidate
        }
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
