enum SnapshotTriggerSource {
  workmanager('workmanager'),
  foreground('foreground'),
  manual('manual'),
  profileUpdate('profile_update');

  const SnapshotTriggerSource(this.storageValue);

  final String storageValue;

  static SnapshotTriggerSource fromStorageValue(String? value) {
    for (final item in SnapshotTriggerSource.values) {
      if (item.storageValue == value) {
        return item;
      }
    }
    return SnapshotTriggerSource.manual;
  }
}

enum SnapshotStatus {
  ok('ok'),
  missingHeader('missing_header'),
  partialHeader('partial_header'),
  invalidHeader('invalid_header'),
  httpError('http_error'),
  networkError('network_error'),
  timeout('timeout');

  const SnapshotStatus(this.storageValue);

  final String storageValue;

  static SnapshotStatus fromStorageValue(String? value) {
    for (final item in SnapshotStatus.values) {
      if (item.storageValue == value) {
        return item;
      }
    }
    return SnapshotStatus.networkError;
  }
}

class ParsedSubscriptionHeader {
  const ParsedSubscriptionHeader({
    required this.status,
    required this.rawHeader,
    required this.uploadBytes,
    required this.downloadBytes,
    required this.totalBytes,
    required this.expireEpochSec,
    required this.missingFields,
    required this.invalidFields,
  });

  final SnapshotStatus status;
  final String? rawHeader;
  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final int? expireEpochSec;
  final List<String> missingFields;
  final List<String> invalidFields;

  bool get hasAnyTrafficMetric =>
      uploadBytes != null || downloadBytes != null;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ParsedSubscriptionHeader &&
        other.status == status &&
        other.rawHeader == rawHeader &&
        other.uploadBytes == uploadBytes &&
        other.downloadBytes == downloadBytes &&
        other.totalBytes == totalBytes &&
        other.expireEpochSec == expireEpochSec &&
        _listEquals(other.missingFields, missingFields) &&
        _listEquals(other.invalidFields, invalidFields);
  }

  @override
  int get hashCode => Object.hash(
        status,
        rawHeader,
        uploadBytes,
        downloadBytes,
        totalBytes,
        expireEpochSec,
        Object.hashAll(missingFields),
        Object.hashAll(invalidFields),
      );
}

class HeaderSnapshot {
  const HeaderSnapshot({
    required this.subscriptionId,
    required this.requestedAtMs,
    required this.recordedAtMs,
    required this.statDayKey,
    required this.statHourSlot,
    required this.triggerSource,
    required this.status,
    this.id,
    this.httpStatus,
    this.rawHeader,
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireEpochSec,
    this.errorMessage,
  });

  factory HeaderSnapshot.fromJson(Map<String, Object?> json) {
    return HeaderSnapshot(
      id: json['id'] as int?,
      subscriptionId: json['subscriptionId'] as String,
      requestedAtMs: json['requestedAtMs'] as int,
      recordedAtMs: json['recordedAtMs'] as int,
      statDayKey: json['statDayKey'] as String,
      statHourSlot: json['statHourSlot'] as int,
      triggerSource: SnapshotTriggerSource.fromStorageValue(
        json['triggerSource'] as String?,
      ),
      status: SnapshotStatus.fromStorageValue(json['status'] as String?),
      httpStatus: json['httpStatus'] as int?,
      rawHeader: json['rawHeader'] as String?,
      uploadBytes: json['uploadBytes'] as int?,
      downloadBytes: json['downloadBytes'] as int?,
      totalBytes: json['totalBytes'] as int?,
      expireEpochSec: json['expireEpochSec'] as int?,
      errorMessage: json['errorMessage'] as String?,
    );
  }

  final int? id;
  final String subscriptionId;
  final int requestedAtMs;
  final int recordedAtMs;
  final String statDayKey;
  final int statHourSlot;
  final SnapshotTriggerSource triggerSource;
  final SnapshotStatus status;
  final int? httpStatus;
  final String? rawHeader;
  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final int? expireEpochSec;
  final String? errorMessage;

  bool get isUsableForTraffic =>
      (status == SnapshotStatus.ok || status == SnapshotStatus.partialHeader) &&
      (uploadBytes != null || downloadBytes != null);

  bool get isSuccess =>
      status == SnapshotStatus.ok || status == SnapshotStatus.partialHeader;

  HeaderSnapshot copyWith({
    int? id,
    String? subscriptionId,
    int? requestedAtMs,
    int? recordedAtMs,
    String? statDayKey,
    int? statHourSlot,
    SnapshotTriggerSource? triggerSource,
    SnapshotStatus? status,
    int? httpStatus,
    String? rawHeader,
    int? uploadBytes,
    int? downloadBytes,
    int? totalBytes,
    int? expireEpochSec,
    String? errorMessage,
  }) {
    return HeaderSnapshot(
      id: id ?? this.id,
      subscriptionId: subscriptionId ?? this.subscriptionId,
      requestedAtMs: requestedAtMs ?? this.requestedAtMs,
      recordedAtMs: recordedAtMs ?? this.recordedAtMs,
      statDayKey: statDayKey ?? this.statDayKey,
      statHourSlot: statHourSlot ?? this.statHourSlot,
      triggerSource: triggerSource ?? this.triggerSource,
      status: status ?? this.status,
      httpStatus: httpStatus ?? this.httpStatus,
      rawHeader: rawHeader ?? this.rawHeader,
      uploadBytes: uploadBytes ?? this.uploadBytes,
      downloadBytes: downloadBytes ?? this.downloadBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      expireEpochSec: expireEpochSec ?? this.expireEpochSec,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'subscriptionId': subscriptionId,
      'requestedAtMs': requestedAtMs,
      'recordedAtMs': recordedAtMs,
      'statDayKey': statDayKey,
      'statHourSlot': statHourSlot,
      'triggerSource': triggerSource.storageValue,
      'status': status.storageValue,
      'httpStatus': httpStatus,
      'rawHeader': rawHeader,
      'uploadBytes': uploadBytes,
      'downloadBytes': downloadBytes,
      'totalBytes': totalBytes,
      'expireEpochSec': expireEpochSec,
      'errorMessage': errorMessage,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is HeaderSnapshot &&
        other.id == id &&
        other.subscriptionId == subscriptionId &&
        other.requestedAtMs == requestedAtMs &&
        other.recordedAtMs == recordedAtMs &&
        other.statDayKey == statDayKey &&
        other.statHourSlot == statHourSlot &&
        other.triggerSource == triggerSource &&
        other.status == status &&
        other.httpStatus == httpStatus &&
        other.rawHeader == rawHeader &&
        other.uploadBytes == uploadBytes &&
        other.downloadBytes == downloadBytes &&
        other.totalBytes == totalBytes &&
        other.expireEpochSec == expireEpochSec &&
        other.errorMessage == errorMessage;
  }

  @override
  int get hashCode => Object.hash(
        id,
        subscriptionId,
        requestedAtMs,
        recordedAtMs,
        statDayKey,
        statHourSlot,
        triggerSource,
        status,
        httpStatus,
        rawHeader,
        uploadBytes,
        downloadBytes,
        totalBytes,
        expireEpochSec,
        errorMessage,
      );
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
