import 'package:fl_clash/features/subscription_stats/subscription_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SubscriptionHeaderParser.parse', () {
    test('parses complete standard subscription-userinfo header', () {
      final parsed = SubscriptionHeaderParser.parse(
        'upload=1073741824; download=5368709120; total=107374182400; expire=1798732800',
      );
      expect(parsed.status, SnapshotStatus.ok);
      expect(parsed.uploadBytes, 1073741824);
      expect(parsed.downloadBytes, 5368709120);
      expect(parsed.totalBytes, 107374182400);
      expect(parsed.expireEpochSec, 1798732800);
      expect(parsed.missingFields, isEmpty);
      expect(parsed.invalidFields, isEmpty);
      expect(parsed.hasAnyTrafficMetric, isTrue);
    });

    test(
      'handles mixed case, extra whitespace, and float/scientific numbers',
      () {
        final parsed = SubscriptionHeaderParser.parse(
          '  Upload = 1.5e9 ; DOWNLOAD = 2048.9 ; Total = 0 ; Expire = 0 ; vendor=ok ',
        );
        expect(parsed.status, SnapshotStatus.ok);
        expect(parsed.uploadBytes, 1500000000);
        expect(parsed.downloadBytes, 2048);
        expect(parsed.totalBytes, 0);
        expect(parsed.expireEpochSec, 0);
      },
    );

    test(
      'returns missingHeader when header is null or blank without zero-fill',
      () {
        for (final input in <String?>[null, '', '   ']) {
          final parsed = SubscriptionHeaderParser.parse(input);
          expect(parsed.status, SnapshotStatus.missingHeader);
          expect(parsed.uploadBytes, isNull);
          expect(parsed.downloadBytes, isNull);
          expect(parsed.totalBytes, isNull);
          expect(parsed.expireEpochSec, isNull);
          expect(parsed.missingFields, <String>[
            'upload',
            'download',
            'total',
            'expire',
          ]);
          expect(parsed.hasAnyTrafficMetric, isFalse);
        }
      },
    );

    test(
      'returns ok when upload and download are valid even without expire',
      () {
        final parsed = SubscriptionHeaderParser.parse(
          'upload=1024; download=2048; total=10995116277760',
        );
        expect(parsed.status, SnapshotStatus.ok);
        expect(parsed.uploadBytes, 1024);
        expect(parsed.downloadBytes, 2048);
        expect(parsed.totalBytes, 10995116277760);
        expect(parsed.expireEpochSec, isNull);
        expect(parsed.missingFields, <String>['expire']);
        expect(parsed.invalidFields, isEmpty);
        expect(parsed.hasAnyTrafficMetric, isTrue);
      },
    );

    test(
      'returns ok when expire value is empty or null for permanent plans',
      () {
        for (final header in <String>[
          'upload=1024; download=2048; total=10995116277760; expire=',
          'upload=1024; download=2048; total=10995116277760; expire=null',
          'upload=1024; download=2048; total=10995116277760; expire=never',
          'upload=1024; download=2048; total=10995116277760; expire=undefined',
          'upload=1024; download=2048; total=10995116277760; expire=unlimited',
          'upload=1024; download=2048; total=10995116277760; expire=-1',
          'upload=1024; download=2048; total=10995116277760; expire',
        ]) {
          final parsed = SubscriptionHeaderParser.parse(header);
          expect(parsed.status, SnapshotStatus.ok);
          expect(parsed.uploadBytes, 1024);
          expect(parsed.downloadBytes, 2048);
          expect(parsed.expireEpochSec, isNull);
          expect(parsed.invalidFields, isEmpty);
        }
      },
    );

    test('returns partialHeader when upload or download is missing', () {
      final parsed = SubscriptionHeaderParser.parse(
        'download=4096; total=1048576',
      );
      expect(parsed.status, SnapshotStatus.partialHeader);
      expect(parsed.uploadBytes, isNull);
      expect(parsed.downloadBytes, 4096);
      expect(parsed.totalBytes, 1048576);
      expect(parsed.expireEpochSec, isNull);
      expect(parsed.missingFields, <String>['upload', 'expire']);
      expect(parsed.invalidFields, isEmpty);
      expect(parsed.hasAnyTrafficMetric, isTrue);
    });

    test(
      'rejects negative, NaN, and malformed values without guessing zero',
      () {
        final parsed = SubscriptionHeaderParser.parse(
          'upload=-10; download=NaN; total=abc; expire=Infinity',
        );
        expect(parsed.status, SnapshotStatus.invalidHeader);
        expect(parsed.uploadBytes, isNull);
        expect(parsed.downloadBytes, isNull);
        expect(parsed.totalBytes, isNull);
        expect(parsed.expireEpochSec, isNull);
        expect(parsed.invalidFields, <String>[
          'upload',
          'download',
          'total',
          'expire',
        ]);
      },
    );

    test('handles duplicate keys where later value is invalid', () {
      final parsed = SubscriptionHeaderParser.parse(
        'upload=100; upload=bad; download=200; total=500; expire=0',
      );
      expect(parsed.status, SnapshotStatus.partialHeader);
      expect(parsed.uploadBytes, isNull);
      expect(parsed.downloadBytes, 200);
      expect(parsed.invalidFields, <String>['upload']);
    });

    test('sanitizes secret URLs and tokens from error messages', () {
      const secret =
          'https://sub.example.com/api/v1/client/subscribe?token=abc123xyz';
      final sanitized = SubscriptionHeaderParser.sanitizeErrorMessage(
        'Failed GET $secret returned 502\nPlease retry',
        secretUrl: secret,
      );
      expect(sanitized.contains('abc123xyz'), isFalse);
      expect(sanitized.contains('\n'), isFalse);
      expect(sanitized, contains('[REDACTED_URL]'));

      final maskedAny = SubscriptionHeaderParser.sanitizeErrorMessage(
        'Redirected to https://user:pass@cdn.node.net:8443/secret/path?k=1',
      );
      expect(maskedAny.contains('secret'), isFalse);
      expect(maskedAny.contains('pass'), isFalse);
      expect(maskedAny, contains('https://cdn.node.net:8443/***'));

      final sqlLeaked = SubscriptionHeaderParser.sanitizeErrorMessage(
        'SqliteException(11): database disk image is malformed (code 11)\n'
        '  Causing statement: INSERT INTO tracked_subscriptions VALUES (?), '
        'parameters: https://gates.example.com/api/v1/client/subscribe?token=secret999&OwO=hidden123',
      );
      expect(sqlLeaked.contains('Causing statement'), isFalse);
      expect(sqlLeaked.contains('INSERT INTO'), isFalse);
      expect(sqlLeaked.contains('secret999'), isFalse);
      expect(sqlLeaked.contains('hidden123'), isFalse);
      expect(sqlLeaked, contains('SqliteException(11)'));

      final bareParam = SubscriptionHeaderParser.sanitizeErrorMessage(
        'Auth error on token=topsecret123 OwO=secret456',
      );
      expect(bareParam.contains('topsecret123'), isFalse);
      expect(bareParam.contains('secret456'), isFalse);
      expect(bareParam, contains('token=***'));
      expect(bareParam, contains('OwO=***'));
    });

    test(
      'extractSubscriptionNameFromHeaders resolves title, disposition, and fragment',
      () {
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            profileTitle: 'base64:UmluZ28gVm9s',
            contentDisposition: 'attachment; filename="ignored.yaml"',
          ),
          'Ringo Vol',
        );
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            profileTitle: 'Kitty%20Network',
          ),
          'Kitty Network',
        );
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            contentDisposition:
                "attachment; filename*=UTF-8''G%C3%B3i%20VIP.yaml",
          ),
          'Gói VIP',
        );
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            contentDisposition: 'attachment; filename="node_pool.yml"',
          ),
          'node_pool',
        );
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            fallbackUrl: 'https://sub.example.com/api?t=1#My%20Sub',
          ),
          'My Sub',
        );
        expect(
          SubscriptionHeaderParser.extractSubscriptionNameFromHeaders(
            fallbackUrl: 'https://sub.example.com/api?t=1',
          ),
          isNull,
        );
      },
    );
  });
}
