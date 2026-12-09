package com.follow.clash.stats

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StatsWorkerStoreTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun `persists and reads worker config JSON atomically`() {
        val store = StatsWorkerStore(tempFolder.root)
        val payload = WorkerConfigPayload(
            autoSyncEnabled = true,
            defaultIntervalMinutes = 30,
            tzOffsetMinutes = 480,
            dayStartMinute = 0,
            defaultUserAgent = "FlclashHg/0.9.5",
            localProxyPort = 7890,
            subscriptions = listOf(
                WorkerSubConfig(
                    id = "url:1",
                    name = "Origin",
                    url = "https://example.com/sub?token=abc",
                    intervalMinutes = 60,
                    lastAttemptAtMs = 100_000L,
                ),
            ),
        )
        store.writeConfig(payload)

        val read = store.readConfig()
        assertEquals(payload, read)
        assertEquals(100_000L, store.getEffectiveLastAttemptMs(read.subscriptions.first()))
    }

    @Test
    fun `handles two-phase pending snapshot drain and crash replay cleanly`() {
        val store = StatsWorkerStore(tempFolder.root)
        val r1 = PendingSnapshotRecord(
            subscriptionId = "sub-1",
            requestedAtMs = 1000L,
            recordedAtMs = 2000L,
            statDayKey = "2026-12-09",
            statHourSlot = 20,
            triggerSource = "workmanager",
            status = "ok",
            httpStatus = 200,
            uploadBytes = 100L,
            downloadBytes = 200L,
            totalBytes = 1000L,
            expireEpochSec = 0L,
        )
        store.appendPendingSnapshot(r1)

        assertTrue(store.hasRecentOkSnapshot("sub-1", withinMs = 30_000L, nowMs = 10_000L))
        assertFalse(store.hasRecentOkSnapshot("sub-1", withinMs = 30_000L, nowMs = 40_000L))

        val firstTake = store.takePendingSnapshots()
        assertEquals(1, firstTake.size)
        assertEquals("sub-1", firstTake.first()["subscriptionId"])
        assertEquals(100L, firstTake.first()["uploadBytes"])

        // Simulate Flutter crashing before ackPendingSnapshots while worker appends a 2nd record.
        val r2 = r1.copy(recordedAtMs = 3000L, downloadBytes = 500L)
        store.appendPendingSnapshot(r2)

        val secondTake = store.takePendingSnapshots()
        assertEquals(2, secondTake.size)
        assertEquals(200L, secondTake[0]["downloadBytes"])
        assertEquals(500L, secondTake[1]["downloadBytes"])

        store.ackPendingSnapshots()
        assertTrue(store.takePendingSnapshots().isEmpty())

        assertEquals(3000L, store.getEffectiveLastAttemptMs(WorkerSubConfig(id = "sub-1")))
        assertNull(store.getEffectiveLastAttemptMs(WorkerSubConfig(id = "sub-2")))
    }
}
