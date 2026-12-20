import 'dart:math' as math;

enum TrafficUnitSystem {
  binary1024,
  decimal1000;

  double get step => this == TrafficUnitSystem.binary1024 ? 1024.0 : 1000.0;

  int get bytesPerKb => this == TrafficUnitSystem.binary1024 ? 1024 : 1000;

  int get bytesPerMb => bytesPerKb * bytesPerKb;

  int get bytesPerGb => bytesPerMb * bytesPerKb;

  String get storageValue => name;

  static TrafficUnitSystem fromStorageValue(String? value) {
    if (value == TrafficUnitSystem.decimal1000.name) {
      return TrafficUnitSystem.decimal1000;
    }
    return TrafficUnitSystem.binary1024;
  }
}

enum TrafficDisplayMode {
  auto,
  gbOnly,
  hybrid;

  String get storageValue => name;

  static TrafficDisplayMode fromStorageValue(String? value) {
    return switch (value) {
      'gbOnly' => TrafficDisplayMode.gbOnly,
      'hybrid' => TrafficDisplayMode.hybrid,
      _ => TrafficDisplayMode.auto,
    };
  }
}

class StatsTimeConfig {
  const StatsTimeConfig({
    this.tzOffsetMinutes = defaultTzOffsetMinutes,
    this.dayStartMinute = defaultDayStartMinute,
  });

  factory StatsTimeConfig.validated({
    int tzOffsetMinutes = defaultTzOffsetMinutes,
    int dayStartMinute = defaultDayStartMinute,
  }) {
    if (tzOffsetMinutes < minTzOffsetMinutes ||
        tzOffsetMinutes > maxTzOffsetMinutes) {
      throw RangeError.range(
        tzOffsetMinutes,
        minTzOffsetMinutes,
        maxTzOffsetMinutes,
        'tzOffsetMinutes',
      );
    }
    if (dayStartMinute < minDayStartMinute ||
        dayStartMinute > maxDayStartMinute) {
      throw RangeError.range(
        dayStartMinute,
        minDayStartMinute,
        maxDayStartMinute,
        'dayStartMinute',
      );
    }
    return StatsTimeConfig(
      tzOffsetMinutes: tzOffsetMinutes,
      dayStartMinute: dayStartMinute,
    );
  }

  factory StatsTimeConfig.fromJson(Map<String, Object?> json) {
    final tz = json['tzOffsetMinutes'];
    final dayStart = json['dayStartMinute'];
    return StatsTimeConfig.validated(
      tzOffsetMinutes: tz is int ? tz : defaultTzOffsetMinutes,
      dayStartMinute: dayStart is int ? dayStart : defaultDayStartMinute,
    );
  }

  static const int defaultTzOffsetMinutes = 480;
  static const int defaultDayStartMinute = 0;
  static const int minTzOffsetMinutes = -720;
  static const int maxTzOffsetMinutes = 840;
  static const int minDayStartMinute = 0;
  static const int maxDayStartMinute = 1439;
  static const int msPerMinute = 60 * 1000;
  static const int msPerHour = 60 * msPerMinute;
  static const int msPerDay = 24 * msPerHour;

  static const List<int> commonOffsets = <int>[
    -720,
    -660,
    -600,
    -540,
    -480,
    -420,
    -360,
    -300,
    -240,
    -180,
    -120,
    -60,
    0,
    60,
    120,
    180,
    210,
    240,
    270,
    300,
    330,
    345,
    360,
    390,
    420,
    480,
    540,
    570,
    600,
    660,
    720,
    780,
    840,
  ];

  final int tzOffsetMinutes;
  final int dayStartMinute;

  int get _effectiveShiftMs => (tzOffsetMinutes - dayStartMinute) * msPerMinute;

  DateTime shiftedUtcDateTime(int utcEpochMs) {
    return DateTime.fromMillisecondsSinceEpoch(
      utcEpochMs + _effectiveShiftMs,
      isUtc: true,
    );
  }

  String dayKeyFor(int utcEpochMs) {
    final shifted = shiftedUtcDateTime(utcEpochMs);
    return _formatDate(shifted);
  }

  int hourSlotFor(int utcEpochMs) {
    return shiftedUtcDateTime(utcEpochMs).hour;
  }

  int dayStartUtcMs(String dayKey) {
    final parsed = _parseDayKey(dayKey);
    final shiftedMidnightMs = DateTime.utc(
      parsed.year,
      parsed.month,
      parsed.day,
    ).millisecondsSinceEpoch;
    return shiftedMidnightMs - _effectiveShiftMs;
  }

  int dayEndUtcMs(String dayKey) {
    return dayStartUtcMs(dayKey) + msPerDay;
  }

  int hourSlotStartUtcMs(int utcEpochMs) {
    final shifted = shiftedUtcDateTime(utcEpochMs);
    final shiftedHourStartMs = DateTime.utc(
      shifted.year,
      shifted.month,
      shifted.day,
      shifted.hour,
    ).millisecondsSinceEpoch;
    return shiftedHourStartMs - _effectiveShiftMs;
  }

  int nextAlignedBoundaryUtcMs(
    int utcEpochMs,
    int intervalMinutes, {
    int minLeadMs = 10000,
  }) {
    final clampedInterval = intervalMinutes < 15 ? 15 : intervalMinutes;
    final intervalMs = clampedInterval * msPerMinute;
    final shiftedMs = utcEpochMs + _effectiveShiftMs;
    final dayStartShiftedMs = (shiftedMs / msPerDay).floor() * msPerDay;
    final elapsedInDayMs = shiftedMs - dayStartShiftedMs;
    final nextInDay = ((elapsedInDayMs ~/ intervalMs) + 1) * intervalMs;
    final nextShiftedMs = nextInDay >= msPerDay
        ? dayStartShiftedMs + msPerDay
        : dayStartShiftedMs + nextInDay;
    final candidate = nextShiftedMs - _effectiveShiftMs;
    if (candidate - utcEpochMs < minLeadMs) {
      return nextAlignedBoundaryUtcMs(
        candidate + 1000,
        clampedInterval,
        minLeadMs: 0,
      );
    }
    return candidate;
  }

  String isoWeekKeyForDay(String dayKey) {
    final date = _parseDayKey(dayKey);
    final thursday = date.add(Duration(days: DateTime.thursday - date.weekday));
    final isoYear = thursday.year;
    final jan4 = DateTime.utc(isoYear, 1, 4);
    final firstThursday = jan4.add(
      Duration(days: DateTime.thursday - jan4.weekday),
    );
    final weekNumber = 1 + (thursday.difference(firstThursday).inDays ~/ 7);
    final weekStr = weekNumber.toString().padLeft(2, '0');
    return '$isoYear-W$weekStr';
  }

  String monthKeyForDay(String dayKey) {
    final date = _parseDayKey(dayKey);
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$year-$month';
  }

  String formatUtcOffset() {
    if (tzOffsetMinutes == 0) {
      return 'UTC+0';
    }
    final sign = tzOffsetMinutes >= 0 ? '+' : '-';
    final absMinutes = tzOffsetMinutes.abs();
    final hours = absMinutes ~/ 60;
    final mins = absMinutes % 60;
    if (mins == 0) {
      return 'UTC$sign$hours';
    }
    return 'UTC$sign$hours:${mins.toString().padLeft(2, '0')}';
  }

  String formatDayStart() {
    final hours = (dayStartMinute ~/ 60).toString().padLeft(2, '0');
    final mins = (dayStartMinute % 60).toString().padLeft(2, '0');
    return '$hours:$mins';
  }

  StatsTimeConfig copyWith({int? tzOffsetMinutes, int? dayStartMinute}) {
    return StatsTimeConfig.validated(
      tzOffsetMinutes: tzOffsetMinutes ?? this.tzOffsetMinutes,
      dayStartMinute: dayStartMinute ?? this.dayStartMinute,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'tzOffsetMinutes': tzOffsetMinutes,
      'dayStartMinute': dayStartMinute,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is StatsTimeConfig &&
        other.tzOffsetMinutes == tzOffsetMinutes &&
        other.dayStartMinute == dayStartMinute;
  }

  @override
  int get hashCode => Object.hash(tzOffsetMinutes, dayStartMinute);

  static DateTime _parseDayKey(String dayKey) {
    final parts = dayKey.split('-');
    if (parts.length != 3) {
      throw FormatException('Invalid dayKey format: $dayKey');
    }
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    final day = int.parse(parts[2]);
    return DateTime.utc(year, month, day);
  }

  static String _formatDate(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }
}

class TrafficFormatter {
  const TrafficFormatter._();

  static const List<String> _units = <String>['B', 'KB', 'MB', 'GB', 'TB'];

  static double bytesToMb(
    int bytes, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
  }) {
    return bytes / unitSystem.bytesPerMb;
  }

  static double bytesToGb(
    int bytes, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
  }) {
    return bytes / unitSystem.bytesPerGb;
  }

  static String formatBytes(
    int bytes, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
    TrafficDisplayMode displayMode = TrafficDisplayMode.auto,
    bool isQuotaTotal = false,
    int decimals = 2,
  }) {
    if (bytes == 0) {
      return '0 B';
    }
    final isNegative = bytes < 0;
    var value = bytes.abs().toDouble();
    final step = unitSystem.step;
    final allowTb =
        displayMode == TrafficDisplayMode.auto ||
        (displayMode == TrafficDisplayMode.hybrid && isQuotaTotal);
    final maxUnitIndex = allowTb ? _units.length - 1 : 3;
    var unitIndex = 0;
    while (value >= step && unitIndex < maxUnitIndex) {
      value /= step;
      unitIndex++;
    }
    final prefix = isNegative ? '-' : '';
    if (unitIndex == 0) {
      return '$prefix${value.toInt()} ${_units[unitIndex]}';
    }
    final factor = math.pow(10, decimals);
    final rounded = (value * factor).round() / factor;
    return '$prefix${_trimFixed(rounded, decimals)} ${_units[unitIndex]}';
  }

  static String formatAsGb(
    int bytes, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
    int decimals = 2,
  }) {
    if (bytes == 0) {
      return '0 GB';
    }
    final isNegative = bytes < 0;
    final gb = bytes.abs() / unitSystem.bytesPerGb;
    final factor = math.pow(10, decimals);
    final rounded = (gb * factor).round() / factor;
    final prefix = isNegative ? '-' : '';
    return '$prefix${_trimFixed(rounded, decimals)} GB';
  }

  static String formatSignedBytes(
    int bytes, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
    TrafficDisplayMode displayMode = TrafficDisplayMode.auto,
    int decimals = 2,
  }) {
    if (bytes == 0) {
      return '+0 B';
    }
    final formatted = formatBytes(
      bytes.abs(),
      unitSystem: unitSystem,
      displayMode: displayMode,
      decimals: decimals,
    );
    return bytes > 0 ? '+$formatted' : '-$formatted';
  }

  static ({int hours, int minutes, bool lessThanOneMinute})
  elapsedDurationParts(int durationMs) {
    if (durationMs < StatsTimeConfig.msPerMinute) {
      return (hours: 0, minutes: 0, lessThanOneMinute: true);
    }
    final totalMinutes = durationMs ~/ StatsTimeConfig.msPerMinute;
    return (
      hours: totalMinutes ~/ 60,
      minutes: totalMinutes % 60,
      lessThanOneMinute: false,
    );
  }

  static String formatGbPerHour(
    double bytesPerHour, {
    TrafficUnitSystem unitSystem = TrafficUnitSystem.binary1024,
    int decimals = 2,
  }) {
    if (!bytesPerHour.isFinite || bytesPerHour <= 0) {
      return '0 GB/h';
    }
    final gbPerHour = bytesPerHour / unitSystem.bytesPerGb;
    return '${_trimFixed(gbPerHour, decimals)} GB/h';
  }

  static String formatCurrency(double amount, String currency) {
    final rawCode = currency.trim();
    final code = rawCode.isEmpty ? 'VND' : rawCode.toUpperCase();
    final isVnd = code == 'VND' || code == '₫' || code == 'VNĐ';
    final isZeroDecimal =
        isVnd || code == 'JPY' || code == 'KRW' || code == 'IDR';

    if (isZeroDecimal) {
      final suffix = isVnd ? '₫' : code;
      if (!amount.isFinite || amount <= 0) {
        return '0 $suffix';
      }
      if (amount < 1.0) {
        return '< 1 $suffix';
      }
      final sep = isVnd ? '.' : ',';
      return '${_groupDigits(amount.round(), sep)} $suffix';
    }

    if (!amount.isFinite || amount <= 0) {
      return '0 $code';
    }
    if (amount >= 100.0) {
      final intPart = amount.truncate();
      final frac = amount - intPart;
      if (frac < 0.005) {
        return '${_groupDigits(amount.round(), ',')} $code';
      }
      final fixed = _trimFixed(amount, 2);
      final dotIdx = fixed.indexOf('.');
      if (dotIdx > 0) {
        final whole = int.parse(fixed.substring(0, dotIdx));
        final dec = fixed.substring(dotIdx);
        return '${_groupDigits(whole, ',')}$dec $code';
      }
      return '${_groupDigits(int.parse(fixed), ',')} $code';
    }
    return '${amount.toStringAsFixed(2)} $code';
  }

  static String _groupDigits(int value, String sep) {
    final neg = value < 0;
    final digits = value.abs().toString();
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        buf.write(sep);
      }
      buf.write(digits[i]);
    }
    return neg ? '-${buf.toString()}' : buf.toString();
  }

  static String _trimFixed(double value, int decimals) {
    var formatted = value.toStringAsFixed(decimals);
    if (formatted.contains('.')) {
      formatted = formatted.replaceAll(RegExp(r'0+$'), '');
      if (formatted.endsWith('.')) {
        formatted = formatted.substring(0, formatted.length - 1);
      }
    }
    return formatted;
  }
}
