import 'dart:io';

const String _upstreamUrl = 'https://github.com/concord-net/FlClash.git';
final RegExp _stableTagPattern = RegExp(r'^v\d+\.\d+\.\d+$');

Future<void> main(List<String> args) async {
  String? requestedTag;
  var dryRun = false;
  var includePre = false;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--dry-run') {
      dryRun = true;
    } else if (arg == '--include-pre') {
      includePre = true;
    } else if (arg == '--tag' && i + 1 < args.length) {
      requestedTag = args[++i];
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(
        'Usage: dart run tool/sync_upstream.dart [--tag vX.Y.Z] '
        '[--include-pre] [--dry-run]',
      );
      return;
    }
  }

  final dirty = _git(<String>['status', '--porcelain']);
  if (!dryRun && dirty.isNotEmpty) {
    stderr.writeln(
      'Working tree has uncommitted changes. Commit or stash first.',
    );
    exitCode = 1;
    return;
  }

  final remotes = _git(<String>['remote']).split(RegExp(r'\s+')).toSet();
  if (!remotes.contains('upstream')) {
    _gitOrFail(<String>['remote', 'add', 'upstream', _upstreamUrl]);
  }
  _gitOrFail(<String>['fetch', 'upstream', '--tags']);

  final tags = _git(<String>[
    'tag',
    '--list',
    'v*',
    '--sort=-v:refname',
  ]).split('\n').map((t) => t.trim()).where((t) => t.isNotEmpty).toList();

  final targetTag =
      requestedTag ??
      tags.firstWhere(
        (tag) => includePre || _stableTagPattern.hasMatch(tag),
        orElse: () => '',
      );
  if (targetTag.isEmpty) {
    stderr.writeln('No matching upstream tag found.');
    exitCode = 1;
    return;
  }

  final currentBase = _git(<String>[
    'merge-base',
    'upstream/main',
    'mod/traffic-stats',
  ]);
  final commits = _git(<String>[
    'log',
    '--oneline',
    '$currentBase..mod/traffic-stats',
  ]);
  final touched = _git(<String>[
    'diff',
    '--name-only',
    '$currentBase..mod/traffic-stats',
  ]);

  stdout
    ..writeln('Target upstream tag : $targetTag')
    ..writeln('Current mod base    : $currentBase')
    ..writeln('Mod commits:')
    ..writeln(commits.isEmpty ? '  (none)' : commits)
    ..writeln('Files touched vs base:')
    ..writeln(touched.isEmpty ? '  (none)' : touched);

  if (dryRun) {
    stdout.writeln('Dry run only; no branches were modified.');
    return;
  }

  final upgradeBranch = 'mod/upgrade-$targetTag';
  _gitOrFail(<String>['checkout', '-B', upgradeBranch, 'mod/traffic-stats']);
  final rebase = Process.runSync('git', <String>[
    'rebase',
    '--onto',
    targetTag,
    currentBase,
    upgradeBranch,
  ]);
  stdout.write(rebase.stdout);
  stderr.write(rebase.stderr);

  if (rebase.exitCode != 0) {
    final conflicts = _git(<String>['diff', '--name-only', '--diff-filter=U']);
    stderr
      ..writeln('\nRebase paused due to conflicts in:')
      ..writeln(conflicts)
      ..writeln(
        'Resolve conflicts, run `flutter gen-l10n` if arb/*.arb changed, '
        'then `git rebase --continue`.',
      );
    exitCode = 2;
    return;
  }

  stdout
    ..writeln('\nRebase succeeded onto $targetTag ($upgradeBranch).')
    ..writeln('Next steps:')
    ..writeln('  1. flutter gen-l10n')
    ..writeln('  2. flutter analyze --no-fatal-infos')
    ..writeln('  3. flutter test test/features/subscription_stats')
    ..writeln(
      '  4. git checkout mod/traffic-stats && git reset --hard $upgradeBranch',
    );
}

String _git(List<String> args) {
  final result = Process.runSync('git', args);
  return (result.stdout as String).trim();
}

void _gitOrFail(List<String> args) {
  final result = Process.runSync('git', args);
  if (result.exitCode != 0) {
    stderr.writeln('git ${args.join(' ')} failed: ${result.stderr}');
    exit(result.exitCode);
  }
}
