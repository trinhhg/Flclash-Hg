import 'dart:convert';
import 'dart:io';

import '../models/header_snapshot.dart';

class SubscriptionHeaderParser {
  const SubscriptionHeaderParser._();

  static const List<String> expectedFields = <String>[
    'upload',
    'download',
    'total',
    'expire',
  ];

  static final RegExp _fileExtPattern = RegExp(
    r'\.(ya?ml|txt|conf)$',
    caseSensitive: false,
  );

  static String? extractSubscriptionNameFromHeaders({
    String? contentDisposition,
    String? profileTitle,
    String? fallbackUrl,
  }) {
    final fromTitle = _parseProfileTitle(profileTitle);
    if (fromTitle != null) {
      return fromTitle;
    }
    final fromDisp = _parseContentDispositionFileName(contentDisposition);
    if (fromDisp != null) {
      return fromDisp;
    }
    return extractNameFromUrlFragment(fallbackUrl);
  }

  static String? extractNameFromUrlFragment(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) {
      return null;
    }
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || !uri.hasFragment || uri.fragment.trim().isEmpty) {
      return null;
    }
    final decoded = _safeDecodeComponent(uri.fragment.trim());
    return decoded.trim().isEmpty ? null : decoded.trim();
  }

  static String? _parseProfileTitle(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase().startsWith('base64:')) {
      final b64 = trimmed.substring(7).trim();
      final decoded = _decodeBase64Utf8(b64);
      if (decoded != null && decoded.trim().isNotEmpty) {
        return decoded.trim();
      }
      return null;
    }
    final unescaped = _safeDecodeComponent(trimmed).trim();
    return unescaped.isEmpty ? null : unescaped;
  }

  static String? _parseContentDispositionFileName(String? disposition) {
    if (disposition == null || disposition.trim().isEmpty) {
      return null;
    }
    String? rawName;
    try {
      final parsed = HeaderValue.parse(disposition);
      final params = parsed.parameters;
      final extKey = params.keys.firstWhere(
        (k) => k.toLowerCase() == 'filename*',
        orElse: () => '',
      );
      if (extKey.isNotEmpty) {
        final value = params[extKey] ?? '';
        final parts = value.split("''");
        if (parts.length >= 2) {
          rawName = _safeDecodeComponent(parts.sublist(1).join("''"));
        } else {
          rawName = _safeDecodeComponent(value);
        }
      }
      if (rawName == null || rawName.trim().isEmpty) {
        final plainKey = params.keys.firstWhere(
          (k) => k.toLowerCase() == 'filename',
          orElse: () => '',
        );
        if (plainKey.isNotEmpty) {
          rawName = _safeDecodeComponent(params[plainKey] ?? '');
        }
      }
    } catch (_) {
      final starMatch = RegExp(
        r"""filename\*\s*=\s*(?:[^']*''|\x22)?([^;\x22]+)""",
        caseSensitive: false,
      ).firstMatch(disposition);
      if (starMatch != null) {
        rawName = _safeDecodeComponent(starMatch.group(1) ?? '');
      } else {
        final plainMatch = RegExp(
          r'filename\s*=\s*(?:"([^"]+)"|([^;\s]+))',
          caseSensitive: false,
        ).firstMatch(disposition);
        rawName = _safeDecodeComponent(
          plainMatch?.group(1) ?? plainMatch?.group(2) ?? '',
        );
      }
    }
    if (rawName == null) return null;
    final cleaned = rawName.trim().replaceFirst(_fileExtPattern, '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static String? _decodeBase64Utf8(String input) {
    if (input.isEmpty) return null;
    try {
      final normalized = base64.normalize(input);
      return utf8.decode(base64.decode(normalized), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  static String _safeDecodeComponent(String input) {
    try {
      return Uri.decodeComponent(input);
    } on ArgumentError {
      return input;
    }
  }

  static final RegExp _urlPattern = RegExp(
    r'https?://[^\s\x22\x27<>]+',
    caseSensitive: false,
  );
  static final RegExp _secretParamPattern = RegExp(
    r'\b(token|owo|key|apikey|auth|password|secret)=([^&\s,;)]+)',
    caseSensitive: false,
  );
  static final RegExp _headerSecretPattern = RegExp(
    r'(authorization|subscription-userinfo)\s*:\s*[^\r\n]+',
    caseSensitive: false,
  );
  static final RegExp _sqlDumpPattern = RegExp(
    r'\s*Causing statement:.*$',
    caseSensitive: false,
  );

  static bool _isEmptyPermanentExpire(String rawValue) {
    if (rawValue.isEmpty) {
      return true;
    }
    final lower = rawValue.toLowerCase();
    return lower == 'null' ||
        lower == 'none' ||
        lower == 'never' ||
        lower == '-' ||
        lower == 'undefined' ||
        lower == 'unlimited' ||
        lower == 'permanent' ||
        lower == 'false' ||
        lower == '-1' ||
        lower == '∞';
  }

  static ParsedSubscriptionHeader parse(String? rawHeader) {
    if (rawHeader == null || rawHeader.trim().isEmpty) {
      return const ParsedSubscriptionHeader(
        status: SnapshotStatus.missingHeader,
        rawHeader: null,
        uploadBytes: null,
        downloadBytes: null,
        totalBytes: null,
        expireEpochSec: null,
        missingFields: expectedFields,
        invalidFields: <String>[],
      );
    }

    final seenKeys = <String>{};
    final values = <String, int?>{};
    final invalidSet = <String>{};

    for (final rawSegment in rawHeader.split(';')) {
      final segment = rawSegment.trim();
      if (segment.isEmpty) {
        continue;
      }
      final eqIndex = segment.indexOf('=');
      if (eqIndex < 0) {
        final bareKey = segment.toLowerCase();
        if (bareKey == 'expire') {
          seenKeys.add(bareKey);
          invalidSet.remove(bareKey);
          values[bareKey] = null;
        } else if (expectedFields.contains(bareKey)) {
          seenKeys.add(bareKey);
          invalidSet.add(bareKey);
          values[bareKey] = null;
        }
        continue;
      }

      final key = segment.substring(0, eqIndex).trim().toLowerCase();
      if (!expectedFields.contains(key)) {
        continue;
      }

      seenKeys.add(key);
      final rawValue = segment.substring(eqIndex + 1).trim();
      if (key == 'expire' && _isEmptyPermanentExpire(rawValue)) {
        invalidSet.remove(key);
        values[key] = null;
        continue;
      }
      final parsed = _parseNonNegativeInt(rawValue);
      if (parsed == null) {
        invalidSet.add(key);
        values[key] = null;
      } else {
        invalidSet.remove(key);
        values[key] = parsed;
      }
    }

    final missingFields = <String>[];
    final invalidFields = <String>[];
    for (final field in expectedFields) {
      if (!seenKeys.contains(field)) {
        missingFields.add(field);
      } else if (invalidSet.contains(field)) {
        invalidFields.add(field);
      }
    }

    final upload = values['upload'];
    final download = values['download'];
    final total = values['total'];
    final expire = values['expire'];
    final hasAnyValid =
        upload != null || download != null || total != null || expire != null;
    final hasTrafficCounters = upload != null && download != null;

    final SnapshotStatus status;
    if (invalidFields.isEmpty && hasTrafficCounters) {
      status = SnapshotStatus.ok;
    } else if (hasAnyValid) {
      status = SnapshotStatus.partialHeader;
    } else {
      status = SnapshotStatus.invalidHeader;
    }

    return ParsedSubscriptionHeader(
      status: status,
      rawHeader: rawHeader,
      uploadBytes: upload,
      downloadBytes: download,
      totalBytes: total,
      expireEpochSec: expire,
      missingFields: List<String>.unmodifiable(missingFields),
      invalidFields: List<String>.unmodifiable(invalidFields),
    );
  }

  static String sanitizeErrorMessage(
    String message, {
    String? secretUrl,
    int maxLength = 200,
  }) {
    var sanitized = message
        .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
        .replaceAll(_sqlDumpPattern, '')
        .trim();
    if (secretUrl != null && secretUrl.trim().isNotEmpty) {
      final trimmedSecret = secretUrl.trim();
      sanitized = sanitized.replaceAll(trimmedSecret, '[REDACTED_URL]');
      final encodedSecret = Uri.encodeFull(trimmedSecret);
      sanitized = sanitized.replaceAll(encodedSecret, '[REDACTED_URL]');
    }
    sanitized = sanitized.replaceAllMapped(_urlPattern, (match) {
      final raw = match.group(0) ?? '';
      final uri = Uri.tryParse(raw);
      if (uri == null || !uri.hasAuthority) {
        return '[REDACTED_URL]';
      }
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$portPart/***';
    });
    sanitized = sanitized.replaceAllMapped(
      _headerSecretPattern,
      (match) => '${match.group(1)}: [REDACTED]',
    );
    sanitized = sanitized.replaceAllMapped(
      _secretParamPattern,
      (match) => '${match.group(1)}=***',
    );
    if (sanitized.length > maxLength) {
      sanitized = '${sanitized.substring(0, maxLength - 3)}...';
    }
    return sanitized;
  }

  static int? _parseNonNegativeInt(String rawValue) {
    if (rawValue.isEmpty) {
      return null;
    }
    final asInt = int.tryParse(rawValue);
    if (asInt != null) {
      return asInt >= 0 ? asInt : null;
    }
    final asDouble = double.tryParse(rawValue);
    if (asDouble == null ||
        !asDouble.isFinite ||
        asDouble.isNaN ||
        asDouble < 0 ||
        asDouble > 9223372036854774784.0) {
      return null;
    }
    return asDouble.truncate();
  }
}
