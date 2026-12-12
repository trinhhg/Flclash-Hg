import 'dart:io';

import 'package:fl_clash/common/path.dart';
import 'package:path/path.dart' as p;

class AutoBackupFileInfo {
  const AutoBackupFileInfo({
    required this.name,
    required this.path,
    required this.sizeBytes,
    required this.modifiedAtMs,
  });

  final String name;
  final String path;
  final int sizeBytes;
  final int modifiedAtMs;
}

class StatsAutoBackupService {
  StatsAutoBackupService({Future<String> Function()? directoryPathProvider})
    : _directoryPathProvider = directoryPathProvider ?? _defaultDirectoryPath;

  final Future<String> Function() _directoryPathProvider;

  static Future<String> _defaultDirectoryPath() async {
    final home = await appPath.homeDirPath;
    return p.join(home, 'auto_backups');
  }

  static String fileNameForDay(String dayKey) {
    final sanitized = dayKey.replaceAll(RegExp(r'[^0-9A-Za-z_-]'), '_');
    return 'flclash_hg_auto_$sanitized.json';
  }

  Future<AutoBackupFileInfo> writeDailyBackup(
    String jsonContent, {
    required String dayKey,
    int keepCount = 7,
  }) async {
    final dirPath = await _directoryPathProvider();
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final name = fileNameForDay(dayKey);
    final target = File(p.join(dir.path, name));
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(jsonContent, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(target.path);

    await pruneOldBackups(keepCount: keepCount);
    final stat = await target.stat();
    return AutoBackupFileInfo(
      name: name,
      path: target.path,
      sizeBytes: stat.size,
      modifiedAtMs: stat.modified.millisecondsSinceEpoch,
    );
  }

  Future<List<AutoBackupFileInfo>> listBackups() async {
    final dirPath = await _directoryPathProvider();
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      return const <AutoBackupFileInfo>[];
    }
    final entries = <AutoBackupFileInfo>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('flclash_hg_auto_') || !name.endsWith('.json')) {
        continue;
      }
      final stat = await entity.stat();
      entries.add(
        AutoBackupFileInfo(
          name: name,
          path: entity.path,
          sizeBytes: stat.size,
          modifiedAtMs: stat.modified.millisecondsSinceEpoch,
        ),
      );
    }
    entries.sort((a, b) => b.name.compareTo(a.name));
    return entries;
  }

  Future<int> pruneOldBackups({int keepCount = 7}) async {
    final safeKeep = keepCount < 1 ? 1 : keepCount;
    final backups = await listBackups();
    if (backups.length <= safeKeep) {
      return 0;
    }
    var deleted = 0;
    for (final old in backups.skip(safeKeep)) {
      try {
        final file = File(old.path);
        if (await file.exists()) {
          await file.delete();
          deleted++;
        }
      } catch (_) {}
    }
    return deleted;
  }

  Future<String> readBackup(String path) async {
    return File(path).readAsString();
  }

  Future<bool> deleteBackup(String path) async {
    final dirPath = p.normalize(await _directoryPathProvider());
    final normalized = p.normalize(path);
    final name = p.basename(normalized);
    if (p.dirname(normalized) != dirPath ||
        !name.startsWith('flclash_hg_auto_') ||
        !name.endsWith('.json')) {
      return false;
    }
    final file = File(normalized);
    if (!await file.exists()) {
      return false;
    }
    await file.delete();
    return true;
  }

  Future<int> deleteAllBackups() async {
    final backups = await listBackups();
    var deleted = 0;
    for (final backup in backups) {
      if (await deleteBackup(backup.path)) {
        deleted++;
      }
    }
    return deleted;
  }
}
