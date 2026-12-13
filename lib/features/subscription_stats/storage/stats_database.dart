import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fl_clash/common/path.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' show join;

import '../models/header_snapshot.dart';
import '../models/stats_global_settings.dart';
import '../models/stats_time_config.dart';
import '../models/sync_log_entry.dart';
import '../models/tracked_subscription.dart';
import '../parser/subscription_header_parser.dart';

class StatsDatabase extends GeneratedDatabase {
  StatsDatabase([QueryExecutor? executor]) : super(executor ?? _openDefault());

  @visibleForTesting
  StatsDatabase.onFile(File file) : super(_openLazyFile(file));

  @visibleForTesting
  StatsDatabase.memory()
    : super(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('PRAGMA foreign_keys = ON');
          },
        ),
      );

  static const String databaseFileName = 'subscription_stats.sqlite';
  static const int maxSyncLogs = 300;

  static QueryExecutor _openDefault() {
    return LazyDatabase(() async {
      final dirPath = await appPath.homeDirPath;
      final file = File(join(dirPath, databaseFileName));
      await _recoverIfCorrupt(file);
      return _openFile(file);
    });
  }

  static QueryExecutor _openLazyFile(File file) {
    return LazyDatabase(() async {
      await _recoverIfCorrupt(file);
      return _openFile(file);
    });
  }

  static Future<void> _recoverIfCorrupt(File file) async {
    if (!await file.exists()) {
      return;
    }
    QueryExecutor? probe;
    try {
      probe = NativeDatabase(
        file,
        setup: (raw) {
          final rows = raw.select('PRAGMA quick_check(1)');
          final ok = rows.isNotEmpty && rows.first.values.first == 'ok';
          if (!ok) {
            throw const FormatException('Corrupt subscription stats database');
          }
        },
      );
      await probe.ensureOpen(const _IntegrityProbeUser());
      await probe.runSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' LIMIT 1",
        const <Object?>[],
      );
      await probe.close();
      probe = null;
    } catch (error) {
      try {
        await probe?.close();
      } catch (_) {}
      if (!_isCorruptionError(error)) {
        return;
      }
      for (final suffix in const <String>['', '-wal', '-shm']) {
        final candidate = File('${file.path}$suffix');
        try {
          if (await candidate.exists()) {
            await candidate.delete();
          }
        } catch (_) {}
      }
    }
  }

  static bool _isCorruptionError(Object error) {
    if (error is FormatException) {
      return true;
    }
    final text = error.toString().toLowerCase();
    return text.contains('database disk image is malformed') ||
        text.contains('file is not a database') ||
        text.contains('(code 11)') ||
        text.contains('(code 26)') ||
        text.contains('sqliteexception(11)') ||
        text.contains('sqliteexception(26)');
  }

  static QueryExecutor _openFile(File file) {
    return NativeDatabase.createInBackground(
      file,
      setup: (raw) {
        raw.execute('PRAGMA journal_mode = WAL');
        raw.execute('PRAGMA busy_timeout = 5000');
        raw.execute('PRAGMA foreign_keys = ON');
      },
    );
  }

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      const <TableInfo<Table, Object?>>[];

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (_) async {
        await customStatement(
          'CREATE TABLE IF NOT EXISTS stats_settings ('
          'key TEXT PRIMARY KEY, '
          'value TEXT NOT NULL'
          ')',
        );
        await customStatement(
          'CREATE TABLE IF NOT EXISTS tracked_subscriptions ('
          'id TEXT PRIMARY KEY, '
          'source TEXT NOT NULL, '
          'profile_id INTEGER NULL, '
          'name TEXT NOT NULL, '
          'url TEXT NOT NULL, '
          'user_agent TEXT NULL, '
          'use_local_proxy INTEGER NOT NULL DEFAULT 0, '
          'enabled INTEGER NOT NULL DEFAULT 1, '
          'notify_on_auto_sync INTEGER NOT NULL DEFAULT 0, '
          'interval_minutes INTEGER NOT NULL DEFAULT 60, '
          'tz_offset_minutes_override INTEGER NULL, '
          'day_start_minute_override INTEGER NULL, '
          'retention_days INTEGER NOT NULL DEFAULT 180, '
          'created_at_ms INTEGER NOT NULL, '
          'updated_at_ms INTEGER NOT NULL, '
          'provider_name TEXT NULL, '
          'cost_amount REAL NULL, '
          'cost_currency TEXT NULL, '
          'billing_cycle_months INTEGER NULL, '
          'monthly_reset_day INTEGER NULL, '
          'notes TEXT NULL, '
          'telegram_enabled INTEGER NOT NULL DEFAULT 1, '
          'smart_alerts_enabled INTEGER NOT NULL DEFAULT 1, '
          'quota_alert_thresholds TEXT NULL, '
          'spike_alert_gb_per_hour REAL NULL'
          ')',
        );
        await customStatement(
          'CREATE TABLE IF NOT EXISTS header_snapshots ('
          'id INTEGER PRIMARY KEY AUTOINCREMENT, '
          'subscription_id TEXT NOT NULL '
          'REFERENCES tracked_subscriptions(id) ON DELETE CASCADE, '
          'requested_at_ms INTEGER NOT NULL, '
          'recorded_at_ms INTEGER NOT NULL, '
          'stat_day_key TEXT NOT NULL, '
          'stat_hour_slot INTEGER NOT NULL, '
          'trigger_source TEXT NOT NULL, '
          'status TEXT NOT NULL, '
          'http_status INTEGER NULL, '
          'raw_header TEXT NULL, '
          'upload_bytes INTEGER NULL, '
          'download_bytes INTEGER NULL, '
          'total_bytes INTEGER NULL, '
          'expire_epoch_sec INTEGER NULL, '
          'error_message TEXT NULL'
          ')',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_snapshots_sub_time '
          'ON header_snapshots(subscription_id, recorded_at_ms DESC)',
        );
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_snapshots_sub_day '
          'ON header_snapshots(subscription_id, stat_day_key, recorded_at_ms ASC)',
        );
        await _ensureSyncLogsSchema();
      },
      beforeOpen: (_) async {
        await customStatement('PRAGMA foreign_keys = ON');
        await _ensureSyncLogsSchema();
      },
    );
  }

  Future<void> _ensureSyncLogsSchema() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS sync_logs ('
      'id TEXT PRIMARY KEY, '
      'timestamp_ms INTEGER NOT NULL, '
      'event_type TEXT NOT NULL, '
      'level TEXT NOT NULL, '
      'source TEXT NOT NULL, '
      'subscription_id TEXT NULL, '
      'subscription_name TEXT NULL, '
      'message TEXT NOT NULL, '
      'details TEXT NULL, '
      'duration_ms INTEGER NULL'
      ')',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_sync_logs_time '
      'ON sync_logs(timestamp_ms DESC, id DESC)',
    );
    final cols = await customSelect(
      'PRAGMA table_info(tracked_subscriptions)',
    ).get();
    final existingCols = <String>{
      for (final row in cols) row.read<String>('name'),
    };
    const migrations = <String, String>{
      'notify_on_auto_sync': 'INTEGER NOT NULL DEFAULT 0',
      'provider_name': 'TEXT NULL',
      'cost_amount': 'REAL NULL',
      'cost_currency': 'TEXT NULL',
      'billing_cycle_months': 'INTEGER NULL',
      'monthly_reset_day': 'INTEGER NULL',
      'notes': 'TEXT NULL',
      'telegram_enabled': 'INTEGER NOT NULL DEFAULT 1',
      'smart_alerts_enabled': 'INTEGER NOT NULL DEFAULT 1',
      'quota_alert_thresholds': 'TEXT NULL',
      'spike_alert_gb_per_hour': 'REAL NULL',
    };
    for (final entry in migrations.entries) {
      if (!existingCols.contains(entry.key)) {
        await customStatement(
          'ALTER TABLE tracked_subscriptions '
          'ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
  }

  Future<StatsGlobalSettings> getGlobalSettings() async {
    final rows = await customSelect(
      'SELECT key, value FROM stats_settings',
    ).get();
    if (rows.isEmpty) {
      return const StatsGlobalSettings();
    }
    final map = <String, String>{};
    for (final row in rows) {
      map[row.read<String>('key')] = row.read<String>('value');
    }

    const defaults = StatsGlobalSettings();
    final autoSync = map['auto_sync_enabled'] == null
        ? defaults.autoSyncEnabled
        : map['auto_sync_enabled'] == '1';
    final exactAlarm = map['exact_alarm_enabled'] == null
        ? defaults.exactAlarmEnabled
        : map['exact_alarm_enabled'] == '1';
    final interval =
        int.tryParse(map['default_interval_minutes'] ?? '') ??
        defaults.defaultIntervalMinutes;
    final tz =
        int.tryParse(map['tz_offset_minutes'] ?? '') ??
        defaults.tzOffsetMinutes;
    final dayStart =
        int.tryParse(map['day_start_minute'] ?? '') ?? defaults.dayStartMinute;
    final unit = TrafficUnitSystem.fromStorageValue(map['unit_system']);
    final displayMode = map['display_mode'] == null
        ? defaults.displayMode
        : TrafficDisplayMode.fromStorageValue(map['display_mode']);
    final retention =
        int.tryParse(map['default_retention_days'] ?? '') ??
        defaults.defaultRetentionDays;
    final logRetentionHours =
        int.tryParse(map['sync_log_retention_hours'] ?? '') ??
        defaults.syncLogRetentionHours;

    bool readBool(String key, bool fallback) {
      final raw = map[key];
      if (raw == null) return fallback;
      return raw == '1' || raw == 'true';
    }

    return defaults.copyWith(
      autoSyncEnabled: autoSync,
      exactAlarmEnabled: exactAlarm,
      defaultIntervalMinutes: interval,
      tzOffsetMinutes: tz,
      dayStartMinute: dayStart,
      unitSystem: unit,
      displayMode: displayMode,
      defaultRetentionDays: retention,
      syncLogRetentionHours: logRetentionHours,
      defaultUserAgent: map['default_user_agent'] ?? defaults.defaultUserAgent,
      retry403WithFallbackUa: readBool(
        'retry_403_fallback_ua',
        defaults.retry403WithFallbackUa,
      ),
      interRequestDelayMs:
          int.tryParse(map['inter_request_delay_ms'] ?? '') ??
          defaults.interRequestDelayMs,
      showPortfolioForecast: readBool(
        'show_portfolio_forecast',
        defaults.showPortfolioForecast,
      ),
      forecastWindowDays:
          int.tryParse(map['forecast_window_days'] ?? '') ??
          defaults.forecastWindowDays,
      portfolioSortMode: PortfolioSortMode.fromStorageValue(
        map['portfolio_sort_mode'],
      ),
      showMiniBarChart: readBool(
        'show_mini_bar_chart',
        defaults.showMiniBarChart,
      ),
      showCostInfo: readBool('show_cost_info', defaults.showCostInfo),
      defaultCurrency: map['default_currency'] ?? defaults.defaultCurrency,
      smartAlertsEnabled: readBool(
        'smart_alerts_enabled',
        defaults.smartAlertsEnabled,
      ),
      quotaAlertEnabled: readBool(
        'quota_alert_enabled',
        defaults.quotaAlertEnabled,
      ),
      quotaAlertThresholds: StatsGlobalSettings.parseThresholds(
        map['quota_alert_thresholds'],
      ),
      expiryAlertEnabled: readBool(
        'expiry_alert_enabled',
        defaults.expiryAlertEnabled,
      ),
      expiryAlertDays:
          int.tryParse(map['expiry_alert_days'] ?? '') ??
          defaults.expiryAlertDays,
      spikeAlertEnabled: readBool(
        'spike_alert_enabled',
        defaults.spikeAlertEnabled,
      ),
      spikeAlertGbPerHour:
          double.tryParse(map['spike_alert_gb_per_hour'] ?? '') ??
          defaults.spikeAlertGbPerHour,
      revokedAlertEnabled: readBool(
        'revoked_alert_enabled',
        defaults.revokedAlertEnabled,
      ),
      quietHoursEnabled: readBool(
        'quiet_hours_enabled',
        defaults.quietHoursEnabled,
      ),
      quietHoursStartMinute:
          int.tryParse(map['quiet_hours_start_minute'] ?? '') ??
          defaults.quietHoursStartMinute,
      quietHoursEndMinute:
          int.tryParse(map['quiet_hours_end_minute'] ?? '') ??
          defaults.quietHoursEndMinute,
      quietHoursAllowCritical: readBool(
        'quiet_hours_allow_critical',
        defaults.quietHoursAllowCritical,
      ),
      telegramEnabled: readBool('telegram_enabled', defaults.telegramEnabled),
      telegramBotToken: map['telegram_bot_token'] ?? defaults.telegramBotToken,
      telegramChatId: map['telegram_chat_id'] ?? defaults.telegramChatId,
      telegramApiBaseUrl:
          map['telegram_api_base_url'] ?? defaults.telegramApiBaseUrl,
      telegramOnAutoSync: readBool(
        'telegram_on_auto_sync',
        defaults.telegramOnAutoSync,
      ),
      telegramOnSmartAlert: readBool(
        'telegram_on_smart_alert',
        defaults.telegramOnSmartAlert,
      ),
      telegramDailySummaryEnabled: readBool(
        'telegram_daily_summary_enabled',
        defaults.telegramDailySummaryEnabled,
      ),
      autoBackupEnabled: readBool(
        'auto_backup_enabled',
        defaults.autoBackupEnabled,
      ),
      autoBackupKeepCount:
          int.tryParse(map['auto_backup_keep_count'] ?? '') ??
          defaults.autoBackupKeepCount,
    );
  }

  Future<void> saveGlobalSettings(StatsGlobalSettings settings) {
    return transaction(() => _saveGlobalSettingsInternal(settings));
  }

  Future<void> _saveGlobalSettingsInternal(StatsGlobalSettings settings) async {
    final entries = <String, String>{
      'auto_sync_enabled': settings.autoSyncEnabled ? '1' : '0',
      'exact_alarm_enabled': settings.exactAlarmEnabled ? '1' : '0',
      'default_interval_minutes': '${settings.defaultIntervalMinutes}',
      'tz_offset_minutes': '${settings.tzOffsetMinutes}',
      'day_start_minute': '${settings.dayStartMinute}',
      'unit_system': settings.unitSystem.storageValue,
      'display_mode': settings.displayMode.storageValue,
      'default_retention_days': '${settings.defaultRetentionDays}',
      'sync_log_retention_hours': '${settings.syncLogRetentionHours}',
      'default_user_agent': settings.defaultUserAgent,
      'retry_403_fallback_ua': settings.retry403WithFallbackUa ? '1' : '0',
      'inter_request_delay_ms': '${settings.interRequestDelayMs}',
      'show_portfolio_forecast': settings.showPortfolioForecast ? '1' : '0',
      'forecast_window_days': '${settings.forecastWindowDays}',
      'portfolio_sort_mode': settings.portfolioSortMode.storageValue,
      'show_mini_bar_chart': settings.showMiniBarChart ? '1' : '0',
      'show_cost_info': settings.showCostInfo ? '1' : '0',
      'default_currency': settings.defaultCurrency,
      'smart_alerts_enabled': settings.smartAlertsEnabled ? '1' : '0',
      'quota_alert_enabled': settings.quotaAlertEnabled ? '1' : '0',
      'quota_alert_thresholds': settings.quotaAlertThresholds.join(','),
      'expiry_alert_enabled': settings.expiryAlertEnabled ? '1' : '0',
      'expiry_alert_days': '${settings.expiryAlertDays}',
      'spike_alert_enabled': settings.spikeAlertEnabled ? '1' : '0',
      'spike_alert_gb_per_hour': '${settings.spikeAlertGbPerHour}',
      'revoked_alert_enabled': settings.revokedAlertEnabled ? '1' : '0',
      'quiet_hours_enabled': settings.quietHoursEnabled ? '1' : '0',
      'quiet_hours_start_minute': '${settings.quietHoursStartMinute}',
      'quiet_hours_end_minute': '${settings.quietHoursEndMinute}',
      'quiet_hours_allow_critical': settings.quietHoursAllowCritical
          ? '1'
          : '0',
      'telegram_enabled': settings.telegramEnabled ? '1' : '0',
      'telegram_bot_token': settings.telegramBotToken,
      'telegram_chat_id': settings.telegramChatId,
      'telegram_api_base_url': settings.telegramApiBaseUrl,
      'telegram_on_auto_sync': settings.telegramOnAutoSync ? '1' : '0',
      'telegram_on_smart_alert': settings.telegramOnSmartAlert ? '1' : '0',
      'telegram_daily_summary_enabled': settings.telegramDailySummaryEnabled
          ? '1'
          : '0',
      'auto_backup_enabled': settings.autoBackupEnabled ? '1' : '0',
      'auto_backup_keep_count': '${settings.autoBackupKeepCount}',
    };
    for (final entry in entries.entries) {
      await customStatement(
        'INSERT INTO stats_settings(key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        <Object?>[entry.key, entry.value],
      );
    }
  }

  Future<void> upsertSubscription(TrackedSubscription subscription) async {
    final serializedThresholds = subscription.quotaAlertThresholdsOverride
        ?.join(',');
    await customStatement(
      'INSERT INTO tracked_subscriptions ('
      'id, source, profile_id, name, url, user_agent, use_local_proxy, '
      'enabled, notify_on_auto_sync, interval_minutes, '
      'tz_offset_minutes_override, day_start_minute_override, '
      'retention_days, created_at_ms, updated_at_ms, '
      'provider_name, cost_amount, cost_currency, billing_cycle_months, '
      'monthly_reset_day, notes, '
      'telegram_enabled, smart_alerts_enabled, '
      'quota_alert_thresholds, spike_alert_gb_per_hour'
      ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'source = excluded.source, '
      'profile_id = excluded.profile_id, '
      'name = excluded.name, '
      'url = excluded.url, '
      'user_agent = excluded.user_agent, '
      'use_local_proxy = excluded.use_local_proxy, '
      'enabled = excluded.enabled, '
      'notify_on_auto_sync = excluded.notify_on_auto_sync, '
      'interval_minutes = excluded.interval_minutes, '
      'tz_offset_minutes_override = excluded.tz_offset_minutes_override, '
      'day_start_minute_override = excluded.day_start_minute_override, '
      'retention_days = excluded.retention_days, '
      'updated_at_ms = excluded.updated_at_ms, '
      'provider_name = excluded.provider_name, '
      'cost_amount = excluded.cost_amount, '
      'cost_currency = excluded.cost_currency, '
      'billing_cycle_months = excluded.billing_cycle_months, '
      'monthly_reset_day = excluded.monthly_reset_day, '
      'notes = excluded.notes, '
      'telegram_enabled = excluded.telegram_enabled, '
      'smart_alerts_enabled = excluded.smart_alerts_enabled, '
      'quota_alert_thresholds = excluded.quota_alert_thresholds, '
      'spike_alert_gb_per_hour = excluded.spike_alert_gb_per_hour',
      <Object?>[
        subscription.id,
        subscription.source.storageValue,
        subscription.profileId,
        subscription.name,
        subscription.url,
        subscription.userAgent,
        subscription.useLocalProxy ? 1 : 0,
        subscription.enabled ? 1 : 0,
        subscription.notifyOnAutoSync ? 1 : 0,
        subscription.intervalMinutes,
        subscription.tzOffsetMinutesOverride,
        subscription.dayStartMinuteOverride,
        subscription.retentionDays,
        subscription.createdAtMs,
        subscription.updatedAtMs,
        subscription.providerName,
        subscription.costAmount,
        subscription.costCurrency,
        subscription.billingCycleMonths,
        subscription.monthlyResetDay,
        subscription.notes,
        subscription.telegramEnabled ? 1 : 0,
        subscription.smartAlertsEnabled ? 1 : 0,
        serializedThresholds,
        subscription.spikeAlertGbPerHourOverride,
      ],
    );
  }

  Future<TrackedSubscription?> getSubscription(String id) async {
    final rows = await customSelect(
      'SELECT * FROM tracked_subscriptions WHERE id = ? LIMIT 1',
      variables: <Variable<Object>>[Variable.withString(id)],
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return _mapSubscription(rows.first);
  }

  Future<List<TrackedSubscription>> getAllSubscriptions() async {
    final rows = await customSelect(
      'SELECT * FROM tracked_subscriptions '
      'ORDER BY created_at_ms ASC, id ASC',
    ).get();
    return rows.map(_mapSubscription).toList(growable: false);
  }

  Future<List<TrackedSubscription>> getEnabledSubscriptions() async {
    final rows = await customSelect(
      'SELECT * FROM tracked_subscriptions WHERE enabled = 1 '
      'ORDER BY created_at_ms ASC, id ASC',
    ).get();
    return rows.map(_mapSubscription).toList(growable: false);
  }

  Future<void> deleteSubscription(String id) async {
    await customStatement(
      'DELETE FROM tracked_subscriptions WHERE id = ?',
      <Object?>[id],
    );
  }

  Future<int> insertPendingSnapshots(List<HeaderSnapshot> snapshots) {
    if (snapshots.isEmpty) {
      return Future<int>.value(0);
    }
    return transaction(() async {
      final subRows = await customSelect(
        'SELECT id FROM tracked_subscriptions',
      ).get();
      final existingSubIds = <String>{
        for (final row in subRows) row.read<String>('id'),
      };
      var insertedCount = 0;
      for (final snap in snapshots) {
        if (!existingSubIds.contains(snap.subscriptionId)) {
          continue;
        }
        final existing = await customSelect(
          'SELECT 1 FROM header_snapshots '
          'WHERE subscription_id = ? '
          'AND recorded_at_ms = ? '
          'AND trigger_source = ? '
          'LIMIT 1',
          variables: <Variable<Object>>[
            Variable.withString(snap.subscriptionId),
            Variable.withInt(snap.recordedAtMs),
            Variable.withString(snap.triggerSource.storageValue),
          ],
        ).get();
        if (existing.isEmpty) {
          await _insertSnapshotInternal(snap);
          insertedCount += 1;
        }
      }
      return insertedCount;
    });
  }

  Future<int?> getLastPruneAtMs() async {
    final rows = await customSelect(
      "SELECT value FROM stats_settings WHERE key = 'last_prune_at_ms' LIMIT 1",
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return int.tryParse(rows.first.read<String>('value'));
  }

  Future<void> setLastPruneAtMs(int ms) async {
    await customStatement(
      'INSERT INTO stats_settings(key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>['last_prune_at_ms', '$ms'],
    );
  }

  Future<String?> getLastAutoBackupDayKey() async {
    final rows = await customSelect(
      "SELECT value FROM stats_settings WHERE key = 'last_auto_backup_day' LIMIT 1",
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return rows.first.read<String>('value');
  }

  Future<void> setLastAutoBackupDayKey(String dayKey) async {
    await customStatement(
      'INSERT INTO stats_settings(key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>['last_auto_backup_day', dayKey],
    );
  }

  Future<int> insertSnapshot(HeaderSnapshot snapshot) {
    return transaction(() => _insertSnapshotInternal(snapshot));
  }

  Future<int> _insertSnapshotInternal(HeaderSnapshot snapshot) async {
    await customStatement(
      'INSERT INTO header_snapshots ('
      'subscription_id, requested_at_ms, recorded_at_ms, stat_day_key, '
      'stat_hour_slot, trigger_source, status, http_status, raw_header, '
      'upload_bytes, download_bytes, total_bytes, expire_epoch_sec, '
      'error_message'
      ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[
        snapshot.subscriptionId,
        snapshot.requestedAtMs,
        snapshot.recordedAtMs,
        snapshot.statDayKey,
        snapshot.statHourSlot,
        snapshot.triggerSource.storageValue,
        snapshot.status.storageValue,
        snapshot.httpStatus,
        snapshot.rawHeader,
        snapshot.uploadBytes,
        snapshot.downloadBytes,
        snapshot.totalBytes,
        snapshot.expireEpochSec,
        snapshot.errorMessage,
      ],
    );
    final row = await customSelect(
      'SELECT last_insert_rowid() AS id',
    ).getSingle();
    return row.read<int>('id');
  }

  Future<List<HeaderSnapshot>> getSnapshots(
    String subscriptionId, {
    int? fromMs,
    int? toMs,
    int? limit,
    bool descending = false,
  }) async {
    final conditions = <String>['subscription_id = ?'];
    final variables = <Variable<Object>>[Variable.withString(subscriptionId)];

    if (fromMs != null) {
      conditions.add('recorded_at_ms >= ?');
      variables.add(Variable.withInt(fromMs));
    }
    if (toMs != null) {
      conditions.add('recorded_at_ms <= ?');
      variables.add(Variable.withInt(toMs));
    }

    final order = descending ? 'DESC' : 'ASC';
    final limitClause = limit != null ? ' LIMIT ?' : '';
    if (limit != null) {
      variables.add(Variable.withInt(limit));
    }

    final sql =
        'SELECT * FROM header_snapshots WHERE ${conditions.join(' AND ')} '
        'ORDER BY recorded_at_ms $order, id $order$limitClause';
    final rows = await customSelect(sql, variables: variables).get();
    return rows.map(_mapSnapshot).toList(growable: false);
  }

  Future<HeaderSnapshot?> getLatestSnapshot(String subscriptionId) async {
    final rows = await getSnapshots(subscriptionId, limit: 1, descending: true);
    return rows.isEmpty ? null : rows.first;
  }

  Future<int?> getLatestHttpSuccessAtMs() async {
    final rows = await customSelect(
      'SELECT recorded_at_ms FROM header_snapshots '
      'WHERE http_status >= 200 AND http_status < 300 '
      'ORDER BY recorded_at_ms DESC, id DESC LIMIT 1',
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return rows.first.read<int>('recorded_at_ms');
  }

  Future<int?> getLatestAttemptAtMs() async {
    final rows = await customSelect(
      'SELECT recorded_at_ms FROM header_snapshots '
      'ORDER BY recorded_at_ms DESC, id DESC LIMIT 1',
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return rows.first.read<int>('recorded_at_ms');
  }

  Future<void> insertSyncLog(SyncLogEntry entry, {String? secretUrl}) {
    return insertSyncLogsBatch(<SyncLogEntry>[entry], secretUrl: secretUrl);
  }

  Future<void> insertSyncLogsBatch(
    List<SyncLogEntry> entries, {
    String? secretUrl,
  }) async {
    if (entries.isEmpty) {
      return;
    }
    try {
      await transaction(() async {
        for (final entry in entries) {
          final safeMessage = SubscriptionHeaderParser.sanitizeErrorMessage(
            entry.message,
            secretUrl: secretUrl,
            maxLength: 260,
          );
          final safeDetails = entry.details == null
              ? null
              : SubscriptionHeaderParser.sanitizeErrorMessage(
                  entry.details!,
                  secretUrl: secretUrl,
                  maxLength: 400,
                );
          await customStatement(
            'INSERT OR IGNORE INTO sync_logs ('
            'id, timestamp_ms, event_type, level, source, '
            'subscription_id, subscription_name, message, details, duration_ms'
            ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            <Object?>[
              entry.id,
              entry.timestampMs,
              entry.eventType.storageValue,
              entry.level.storageValue,
              entry.source,
              entry.subscriptionId,
              entry.subscriptionName,
              safeMessage,
              safeDetails,
              entry.durationMs,
            ],
          );
        }
        await _pruneSyncLogsInternal();
      });
    } catch (_) {}
  }

  Future<int> pruneSyncLogs({int? nowMs, int? retentionHours}) async {
    final currentMs = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final effectiveHours =
        retentionHours ?? (await getGlobalSettings()).syncLogRetentionHours;
    final cutoffMs =
        currentMs -
        (effectiveHours < 1 ? 1 : effectiveHours) * StatsTimeConfig.msPerHour;
    await customStatement(
      'DELETE FROM sync_logs WHERE timestamp_ms < ?',
      <Object?>[cutoffMs],
    );
    await _pruneSyncLogsInternal();
    final row = await customSelect('SELECT changes() AS count').getSingle();
    return row.read<int>('count');
  }

  Future<void> _pruneSyncLogsInternal() async {
    await customStatement(
      'DELETE FROM sync_logs WHERE id NOT IN ('
      'SELECT id FROM sync_logs ORDER BY timestamp_ms DESC, id DESC LIMIT ?'
      ')',
      <Object?>[maxSyncLogs],
    );
  }

  Future<List<SyncLogEntry>> getSyncLogs({
    SyncLogLevel? level,
    int limit = maxSyncLogs,
  }) async {
    final variables = <Variable<Object>>[];
    final whereClause = level == null ? '' : 'WHERE level = ? ';
    if (level != null) {
      variables.add(Variable.withString(level.storageValue));
    }
    variables.add(Variable.withInt(limit));
    final rows = await customSelect(
      'SELECT * FROM sync_logs $whereClause'
      'ORDER BY timestamp_ms DESC, id DESC LIMIT ?',
      variables: variables,
    ).get();
    return rows.map(_mapSyncLog).toList(growable: false);
  }

  Future<void> clearSyncLogs({String? subscriptionId}) async {
    if (subscriptionId != null && subscriptionId.isNotEmpty) {
      await customStatement(
        'DELETE FROM sync_logs WHERE subscription_id = ?',
        <Object?>[subscriptionId],
      );
      return;
    }
    await customStatement('DELETE FROM sync_logs');
  }

  Future<TrackedSubscription?> findSubscriptionByNormalizedUrl(
    String url,
  ) async {
    final normalized = normalizeSubscriptionUrl(url);
    if (normalized.isEmpty) {
      return null;
    }
    final subs = await getAllSubscriptions();
    for (final sub in subs) {
      if (normalizeSubscriptionUrl(sub.url) == normalized) {
        return sub;
      }
    }
    return null;
  }

  SyncLogEntry _mapSyncLog(QueryRow row) {
    return SyncLogEntry(
      id: row.read<String>('id'),
      timestampMs: row.read<int>('timestamp_ms'),
      eventType: SyncLogEventType.fromStorageValue(
        row.read<String>('event_type'),
      ),
      level: SyncLogLevel.fromStorageValue(row.read<String>('level')),
      source: row.read<String>('source'),
      subscriptionId: row.readNullable<String>('subscription_id'),
      subscriptionName: row.readNullable<String>('subscription_name'),
      message: row.read<String>('message'),
      details: row.readNullable<String>('details'),
      durationMs: row.readNullable<int>('duration_ms'),
    );
  }

  Future<HeaderSnapshot?> getLatestValidSnapshot(String subscriptionId) async {
    final rows = await customSelect(
      'SELECT * FROM header_snapshots '
      'WHERE subscription_id = ? '
      "AND status IN ('ok', 'partial_header') "
      'AND (upload_bytes IS NOT NULL OR download_bytes IS NOT NULL) '
      'ORDER BY recorded_at_ms DESC, id DESC LIMIT 1',
      variables: <Variable<Object>>[Variable.withString(subscriptionId)],
    ).get();
    if (rows.isEmpty) {
      return null;
    }
    return _mapSnapshot(rows.first);
  }

  Future<bool> hasRecentOkSnapshot(
    String subscriptionId, {
    int withinMs = 30000,
    int? nowMs,
  }) async {
    final currentMs = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final cutoffMs = currentMs - withinMs;
    final rows = await customSelect(
      'SELECT 1 AS found FROM header_snapshots '
      'WHERE subscription_id = ? '
      "AND status IN ('ok', 'partial_header') "
      'AND recorded_at_ms >= ? '
      'LIMIT 1',
      variables: <Variable<Object>>[
        Variable.withString(subscriptionId),
        Variable.withInt(cutoffMs),
      ],
    ).get();
    return rows.isNotEmpty;
  }

  Future<int> recomputeStatKeys(
    String subscriptionId,
    StatsTimeConfig timeConfig,
  ) {
    return transaction(() async {
      final rows = await customSelect(
        'SELECT id, recorded_at_ms, stat_day_key, stat_hour_slot '
        'FROM header_snapshots WHERE subscription_id = ?',
        variables: <Variable<Object>>[Variable.withString(subscriptionId)],
      ).get();

      var updatedCount = 0;
      for (final row in rows) {
        final id = row.read<int>('id');
        final recordedAtMs = row.read<int>('recorded_at_ms');
        final currentDay = row.read<String>('stat_day_key');
        final currentHour = row.read<int>('stat_hour_slot');
        final nextDay = timeConfig.dayKeyFor(recordedAtMs);
        final nextHour = timeConfig.hourSlotFor(recordedAtMs);
        if (nextDay != currentDay || nextHour != currentHour) {
          await customStatement(
            'UPDATE header_snapshots '
            'SET stat_day_key = ?, stat_hour_slot = ? WHERE id = ?',
            <Object?>[nextDay, nextHour, id],
          );
          updatedCount += 1;
        }
      }
      return updatedCount;
    });
  }

  Future<int> recomputeAllStatKeys(StatsGlobalSettings settings) async {
    final subscriptions = await getAllSubscriptions();
    var totalUpdated = 0;
    for (final subscription in subscriptions) {
      final config = subscription.resolveTimeConfig(settings);
      totalUpdated += await recomputeStatKeys(subscription.id, config);
    }
    return totalUpdated;
  }

  Future<int> pruneOldSnapshots({int? nowMs, int errorRetentionDays = 30}) {
    final currentMs = nowMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final errorCutoffMs =
        currentMs - errorRetentionDays * StatsTimeConfig.msPerDay;

    return transaction(() async {
      final subscriptions = await getAllSubscriptions();
      var deletedCount = 0;
      for (final subscription in subscriptions) {
        final anchor = await getLatestValidSnapshot(subscription.id);
        final retentionCutoffMs =
            currentMs - subscription.retentionDays * StatsTimeConfig.msPerDay;

        if (anchor != null && anchor.id != null) {
          await customStatement(
            'DELETE FROM header_snapshots '
            'WHERE subscription_id = ? '
            'AND id != ? '
            'AND ('
            'recorded_at_ms < ? '
            "OR (status NOT IN ('ok', 'partial_header') AND recorded_at_ms < ?)"
            ')',
            <Object?>[
              subscription.id,
              anchor.id,
              retentionCutoffMs,
              errorCutoffMs,
            ],
          );
        } else {
          await customStatement(
            'DELETE FROM header_snapshots '
            'WHERE subscription_id = ? '
            'AND ('
            'recorded_at_ms < ? '
            "OR (status NOT IN ('ok', 'partial_header') AND recorded_at_ms < ?)"
            ')',
            <Object?>[subscription.id, retentionCutoffMs, errorCutoffMs],
          );
        }

        final row = await customSelect('SELECT changes() AS count').getSingle();
        deletedCount += row.read<int>('count');
      }
      return deletedCount;
    });
  }

  Future<Map<String, Object?>> exportToJson() async {
    final settings = await getGlobalSettings();
    final subscriptions = await getAllSubscriptions();
    final allSnapshots = <Map<String, Object?>>[];
    for (final subscription in subscriptions) {
      final snapshots = await getSnapshots(subscription.id);
      for (final snapshot in snapshots) {
        allSnapshots.add(snapshot.toJson());
      }
    }
    return <String, Object?>{
      'version': 1,
      'exportedAtMs': DateTime.now().toUtc().millisecondsSinceEpoch,
      'settings': settings.toJson(),
      'subscriptions': subscriptions
          .map((s) => s.toJson())
          .toList(growable: false),
      'snapshots': allSnapshots,
    };
  }

  Future<int> importFromJson(Map<String, Object?> payload) {
    final rawSettings = payload['settings'];
    final rawSubs = payload['subscriptions'];
    final rawSnapshots = payload['snapshots'];

    return transaction(() async {
      if (rawSettings is Map<String, Object?>) {
        await _saveGlobalSettingsInternal(
          StatsGlobalSettings.fromJson(rawSettings),
        );
      } else if (rawSettings is Map) {
        await _saveGlobalSettingsInternal(
          StatsGlobalSettings.fromJson(Map<String, Object?>.from(rawSettings)),
        );
      }

      final existingSubs = await getAllSubscriptions();
      final existingByUrl = <String, TrackedSubscription>{};
      final existingIds = <String>{};
      for (final sub in existingSubs) {
        existingIds.add(sub.id);
        final normUrl = normalizeSubscriptionUrl(sub.url);
        if (normUrl.isNotEmpty) {
          existingByUrl.putIfAbsent(normUrl, () => sub);
        }
      }
      final idRemap = <String, String>{};

      if (rawSubs is List) {
        for (final item in rawSubs) {
          if (item is Map) {
            final sub = TrackedSubscription.fromJson(
              Map<String, Object?>.from(item),
            );
            final normUrl = normalizeSubscriptionUrl(sub.url);
            final match = normUrl.isNotEmpty ? existingByUrl[normUrl] : null;
            if (match != null && match.id != sub.id) {
              idRemap[sub.id] = match.id;
              final merged = match.copyWith(
                name: sub.name.trim().isNotEmpty ? sub.name : match.name,
                userAgent: sub.userAgent ?? match.userAgent,
                useLocalProxy: sub.useLocalProxy,
                enabled: sub.enabled,
                notifyOnAutoSync: sub.notifyOnAutoSync,
                intervalMinutes: sub.intervalMinutes,
                tzOffsetMinutesOverride: sub.tzOffsetMinutesOverride,
                dayStartMinuteOverride: sub.dayStartMinuteOverride,
                retentionDays: sub.retentionDays,
                providerName: sub.providerName ?? match.providerName,
                costAmount: sub.costAmount ?? match.costAmount,
                costCurrency: sub.costCurrency ?? match.costCurrency,
                billingCycleMonths:
                    sub.billingCycleMonths ?? match.billingCycleMonths,
                monthlyResetDay: sub.monthlyResetDay ?? match.monthlyResetDay,
                notes: sub.notes ?? match.notes,
                telegramEnabled: sub.telegramEnabled,
                smartAlertsEnabled: sub.smartAlertsEnabled,
                quotaAlertThresholdsOverride:
                    sub.quotaAlertThresholdsOverride ??
                    match.quotaAlertThresholdsOverride,
                spikeAlertGbPerHourOverride:
                    sub.spikeAlertGbPerHourOverride ??
                    match.spikeAlertGbPerHourOverride,
                updatedAtMs: sub.updatedAtMs > match.updatedAtMs
                    ? sub.updatedAtMs
                    : match.updatedAtMs,
              );
              await upsertSubscription(merged);
              existingByUrl[normUrl] = merged;
            } else {
              await upsertSubscription(sub);
              existingIds.add(sub.id);
              if (normUrl.isNotEmpty) {
                existingByUrl[normUrl] = sub;
              }
            }
          }
        }
      }

      var importedSnapshots = 0;
      if (rawSnapshots is List) {
        for (final item in rawSnapshots) {
          if (item is Map) {
            final rawSnap = HeaderSnapshot.fromJson(
              Map<String, Object?>.from(item),
            );
            final targetSubId =
                idRemap[rawSnap.subscriptionId] ?? rawSnap.subscriptionId;
            if (!existingIds.contains(targetSubId)) {
              continue;
            }
            final snap = targetSubId == rawSnap.subscriptionId
                ? rawSnap
                : rawSnap.copyWith(subscriptionId: targetSubId);
            final existing = await customSelect(
              'SELECT 1 FROM header_snapshots '
              'WHERE subscription_id = ? '
              'AND recorded_at_ms = ? '
              'AND trigger_source = ? '
              'LIMIT 1',
              variables: <Variable<Object>>[
                Variable.withString(snap.subscriptionId),
                Variable.withInt(snap.recordedAtMs),
                Variable.withString(snap.triggerSource.storageValue),
              ],
            ).get();
            if (existing.isEmpty) {
              await _insertSnapshotInternal(snap);
              importedSnapshots += 1;
            }
          }
        }
      }
      return importedSnapshots;
    });
  }

  TrackedSubscription _mapSubscription(QueryRow row) {
    final rawThresholds = row.readNullable<String>('quota_alert_thresholds');
    return TrackedSubscription(
      id: row.read<String>('id'),
      source: TrackedSubscriptionSource.fromStorageValue(
        row.read<String>('source'),
      ),
      profileId: row.readNullable<int>('profile_id'),
      name: row.read<String>('name'),
      url: row.read<String>('url'),
      userAgent: row.readNullable<String>('user_agent'),
      useLocalProxy: row.read<int>('use_local_proxy') == 1,
      enabled: row.read<int>('enabled') == 1,
      notifyOnAutoSync: row.read<int>('notify_on_auto_sync') == 1,
      intervalMinutes: row.read<int>('interval_minutes'),
      tzOffsetMinutesOverride: row.readNullable<int>(
        'tz_offset_minutes_override',
      ),
      dayStartMinuteOverride: row.readNullable<int>(
        'day_start_minute_override',
      ),
      retentionDays: row.read<int>('retention_days'),
      createdAtMs: row.read<int>('created_at_ms'),
      updatedAtMs: row.read<int>('updated_at_ms'),
      providerName: row.readNullable<String>('provider_name'),
      costAmount: row.readNullable<double>('cost_amount'),
      costCurrency: row.readNullable<String>('cost_currency'),
      billingCycleMonths: row.readNullable<int>('billing_cycle_months'),
      monthlyResetDay: row.readNullable<int>('monthly_reset_day'),
      notes: row.readNullable<String>('notes'),
      telegramEnabled: row.read<int>('telegram_enabled') == 1,
      smartAlertsEnabled: row.read<int>('smart_alerts_enabled') == 1,
      quotaAlertThresholdsOverride: rawThresholds == null
          ? null
          : StatsGlobalSettings.parseThresholds(rawThresholds),
      spikeAlertGbPerHourOverride: row.readNullable<double>(
        'spike_alert_gb_per_hour',
      ),
    );
  }

  HeaderSnapshot _mapSnapshot(QueryRow row) {
    return HeaderSnapshot(
      id: row.read<int>('id'),
      subscriptionId: row.read<String>('subscription_id'),
      requestedAtMs: row.read<int>('requested_at_ms'),
      recordedAtMs: row.read<int>('recorded_at_ms'),
      statDayKey: row.read<String>('stat_day_key'),
      statHourSlot: row.read<int>('stat_hour_slot'),
      triggerSource: SnapshotTriggerSource.fromStorageValue(
        row.read<String>('trigger_source'),
      ),
      status: SnapshotStatus.fromStorageValue(row.read<String>('status')),
      httpStatus: row.readNullable<int>('http_status'),
      rawHeader: row.readNullable<String>('raw_header'),
      uploadBytes: row.readNullable<int>('upload_bytes'),
      downloadBytes: row.readNullable<int>('download_bytes'),
      totalBytes: row.readNullable<int>('total_bytes'),
      expireEpochSec: row.readNullable<int>('expire_epoch_sec'),
      errorMessage: row.readNullable<String>('error_message'),
    );
  }
}

class _IntegrityProbeUser implements QueryExecutorUser {
  const _IntegrityProbeUser();

  @override
  int get schemaVersion => 1;

  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
