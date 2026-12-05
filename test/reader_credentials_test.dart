import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/platform/reader_credentials.dart';

const _channel = MethodChannel('ibook-test/passkey');
const _options = {
  'rpId': 'oxwald.ru',
  'challenge': 'dGVzdC1jaGFsbGVuZ2U',
  'userVerification': 'required',
};

const _signed = {
  'clientDataJSON': 'Y2xpZW50',
  'authenticatorData': 'YXV0aA',
  'signature': 'c2ln',
  'userHandle': 'dXNlcg',
};

Map<String, dynamic> _assertion(Map<String, Object?> response) => {
  'id': 'aWQ',
  'rawId': 'aWQ',
  'type': 'public-key',
  'response': response,
};

Matcher _issue(ReaderCredentialIssue expected) => throwsA(
  isA<ReaderCredentialException>()
      .having((error) => error.issue, 'issue', expected)
      .having(
        (error) => error.toString(),
        'message',
        isNot(contains('private platform detail')),
      ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final credentials = ReaderCredentials(
    relyingPartyId: 'oxwald.ru',
    channel: _channel,
  );
  late List<MethodCall> calls;
  late Object? nativeResponse;
  late PlatformException? nativeError;

  setUp(() {
    calls = [];
    nativeResponse = jsonEncode(_assertion(_signed));
    nativeError = null;
    platform.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'cancelPasskey') return null;
      if (nativeError case final error?) throw error;
      return nativeResponse;
    });
  });

  tearDown(() => platform.setMockMethodCallHandler(_channel, null));

  test(
    'preserves discoverable omissions and the Android immediate preference',
    () async {
      final actual = await credentials.assertion(
        _options,
        immediatelyAvailable: true,
      );
      expect(actual, _assertion(_signed));
      final call = calls.single;
      expect(call.method, 'authenticatePasskey');
      expect(call.arguments, {
        'options': jsonEncode(_options),
        'immediate': true,
      });
      expect(
        jsonDecode(call.arguments['options'] as String),
        isNot(contains('allowCredentials')),
      );
    },
  );

  test('passes named issuer options without adding transports or stripping hints and extensions', () async {
    final named = {
      ..._options,
      'allowCredentials': [
        {'type': 'public-key', 'id': 'aWQ'},
        {
          'type': 'public-key',
          'id': 'aWQy',
          'transports': ['hybrid'],
        },
      ],
      'timeout': 30000,
      'hints': ['client-device'],
      'extensions': {'appid': 'https://oxwald.ru'},
    };
    final response = {..._signed, 'userHandle': null};
    nativeResponse = jsonEncode(_assertion(response));
    final result = await credentials.assertion(
      named,
      immediatelyAvailable: false,
    );
    expect(result['response'], isNot(contains('userHandle')));
    expect(calls.single.arguments, {
      'options': jsonEncode(named),
      'immediate': false,
    });
  });

  test('rejects foreign relying party, missing verification and malformed challenge locally', () async {
    for (final modification in [
      {'rpId': 'other.invalid'},
      {'userVerification': 'preferred'},
      {'challenge': 'A'},
    ]) {
      await expectLater(
        credentials.assertion({
          ..._options,
          ...modification,
        }, immediatelyAvailable: false),
        _issue(ReaderCredentialIssue.invalidRequest),
      );
    }
    expect(calls, isEmpty);
  });

  test(
    'rejects missing or malformed assertion and preserves signed data fields',
    () async {
      for (final result in [
        null,
        '{}',
        'invalid',
        jsonEncode(_assertion({..._signed, 'signature': ''})),
      ]) {
        nativeResponse = result;
        await expectLater(
          credentials.assertion(_options, immediatelyAvailable: false),
          _issue(ReaderCredentialIssue.emptyAssertion),
        );
      }
    },
  );

  test(
    'maps native outcomes to fixed diagnostic categories without error details',
    () async {
      for (final (code, issue) in [
        ('cancelled', ReaderCredentialIssue.cancelled),
        ('unavailable', ReaderCredentialIssue.unavailable),
        ('not_authenticated', ReaderCredentialIssue.notAuthenticated),
        ('dom_timeout', ReaderCredentialIssue.timedOut),
        ('dom_security', ReaderCredentialIssue.notConfigured),
        ('dom_data', ReaderCredentialIssue.domData),
        ('dom_not_allowed', ReaderCredentialIssue.domNotAllowed),
        ('dom_invalid_state', ReaderCredentialIssue.domInvalidState),
        ('dom_unknown', ReaderCredentialIssue.domUnknown),
        ('sync_unavailable', ReaderCredentialIssue.syncUnavailable),
        ('unknown_vendor', ReaderCredentialIssue.providerFailure),
      ]) {
        nativeError = PlatformException(
          code: code,
          message: 'private platform detail',
        );
        await expectLater(
          credentials.assertion(_options, immediatelyAvailable: false),
          _issue(issue),
        );
      }
    },
  );

  test('cancels the active native request', () async {
    await credentials.cancel();
    expect(calls.single.method, 'cancelPasskey');
  });
}
