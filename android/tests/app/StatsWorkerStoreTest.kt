package com.follow.clash.stats

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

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

    @Test
    fun `enforces rolling sync log cap, sanitizes secrets, and clearLogs preserves snapshots and config`() {
        val store = StatsWorkerStore(tempFolder.root)
        val config = WorkerConfigPayload(
            subscriptions = listOf(
                WorkerSubConfig(
                    id = "sub-1",
                    name = "Origin",
                    url = "https://secret.example.com/sub?token=my_secret_token",
                ),
            ),
        )
        store.writeConfig(config)
        store.appendPendingSnapshot(
            PendingSnapshotRecord(
                subscriptionId = "sub-1",
                requestedAtMs = 1000L,
                recordedAtMs = 2000L,
                statDayKey = "2026-12-10",
                statHourSlot = 10,
                status = "ok",
                httpStatus = 200,
                uploadBytes = 10L,
                downloadBytes = 20L,
            ),
        )

        for (i in 1..270) {
            store.appendLog(
                SyncLogRecord(
                    id = "log-$i",
                    timestampMs = 10_000L + i,
                    eventType = "http_failed",
                    level = "error",
                    source = "worker",
                    subscriptionId = "sub-1",
                    message = "Failed #$i https://secret.example.com/sub?token=my_secret_token",
                    details = "Authorization: Bearer super_jwt_value",
                ),
                secretUrl = "https://secret.example.com/sub?token=my_secret_token",
            )
        }

        val logs = store.readLogs()
        assertTrue(logs.size <= StatsWorkerStore.MAX_LOG_ENTRIES)
        val joined = logs.joinToString("\n")
        assertFalse(joined.contains("my_secret_token"))
        assertFalse(joined.contains("super_jwt_value"))

        val drained = store.takeLogs()
        assertEquals(logs.size, drained.size)
        store.ackLogs()
        assertTrue(store.takeLogs().isEmpty())

        store.appendLog(SyncLogRecord(id = "log-after", timestampMs = 99_999L, message = "Extra"))
        store.clearLogs()
        assertTrue(store.readLogs().isEmpty())

        // Config and pending snapshots remain completely intact after clearLogs()
        assertEquals(config, store.readConfig())
        assertEquals(1, store.takePendingSnapshots().size)
    }

    @Test
    fun `separates cache logDir and prunes logs older than configured retention hours`() {
        val cacheDir = tempFolder.newFolder("cache_logs")
        val store = StatsWorkerStore(baseDir = tempFolder.root, logDir = cacheDir)
        store.writeConfig(WorkerConfigPayload(syncLogRetentionHours = 24))

        val oldTs = 1_000_000_000L
        val recentTs = oldTs + 30 * 3_600_000L // +30 hours -> oldTs exceeds 24h retention
        store.appendLog(
            SyncLogRecord(
                id = "old-log",
                timestampMs = oldTs,
                message = "Old entry",
            ),
        )
        store.appendLog(
            SyncLogRecord(
                id = "new-log",
                timestampMs = recentTs,
                message = "New entry",
            ),
        )

        val logs = store.readLogs(nowMs = recentTs)
        assertEquals(1, logs.size)
        assertEquals("new-log", logs.first()["id"])
        assertTrue(File(cacheDir, "stats_sync_logs.jsonl").exists())
    }
}
