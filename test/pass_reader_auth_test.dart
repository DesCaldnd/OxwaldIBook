import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oxwald_auth/oxwald_auth.dart';
import 'package:oxwald_proto/oxwald_proto.dart' as proto;
import 'package:oxwaldibook/ecosystem/pass_reader_auth.dart';
import 'package:oxwaldibook/ecosystem/reader_account.dart';
import 'package:oxwaldibook/platform/reader_credentials.dart';
import 'package:oxwaldibook/ui/app.dart';

String _base64(List<int> data) => base64UrlEncode(data).replaceAll('=', '');

void main() {
  final issuer = Uri.parse('https://pass.example.test/pass');
  final now = DateTime.utc(2026, 12, 4, 12);
  final ed25519 = Ed25519();
  late SimpleKeyPair pair;
  late Map<String, Object> jwks;
  late InMemorySecureStorage storage;
  late ClientChannel channel;

  setUp(() async {
    pair = await ed25519.newKeyPair();
    jwks = {
      'keys': [
        {
          'kid': 'test-key',
          'kty': 'OKP',
          'crv': 'Ed25519',
          'x': _base64((await pair.extractPublicKey()).bytes),
        },
      ],
    };
    storage = InMemorySecureStorage();
    channel = ClientChannel(issuer.host);
  });

  tearDown(() => channel.shutdown());

  PassReaderAuth auth([
    Future<http.Response> Function(http.Request)? handler,
  ]) => PassReaderAuth(
    issuer: issuer,
    channel: channel,
    storage: storage,
    clock: () => now,
    client: MockClient((request) async {
      if (request.url.path == '/pass/.well-known/jwks.json') {
        return http.Response(jsonEncode(jwks), 200);
      }
      return handler == null ? http.Response('{}', 500) : handler(request);
    }),
  );

  Future<String> jwt({String audience = 'oxwald.ibook'}) async {
    final header = _base64(
      utf8.encode(jsonEncode({'alg': 'EdDSA', 'kid': 'test-key'})),
    );
    final claims = _base64(
      utf8.encode(
        jsonEncode({
          'iss': issuer.toString(),
          'aud': audience,
          'azp': 'oxwald.ibook',
          'app_tier': 'ECOSYSTEM',
          'iat': now.millisecondsSinceEpoch ~/ 1000,
          'exp': now.millisecondsSinceEpoch ~/ 1000 + 300,
          'sub': 'test-account',
          'email': 'reader@example.test',
          'scope': 'openid profile email',
        }),
      ),
    );
    final signature = await ed25519.sign(
      ascii.encode('$header.$claims'),
      keyPair: pair,
    );
    return '$header.$claims.${_base64(signature.bytes)}';
  }

  test('standard OAuth token response uses signed access claims and rejects another app', () async {
    final access = await jwt();
    final transport = auth((request) async {
      expect(request.url.path, '/pass/token');
      expect(request.bodyFields, {
        'grant_type': 'authorization_code',
        'client_id': 'oxwald.ibook',
        'code': 'code',
        'code_verifier': 'test-verifier',
        'redirect_uri': 'oxwald-sso://android',
      });
      return http.Response(
        jsonEncode({
          'access_token': access,
          'refresh_token': 'refresh',
          'expires_in': 300,
        }),
        200,
      );
    });
    addTearDown(transport.close);
    final response = await transport.exchange(
      'code',
      'test-verifier',
      'oxwald-sso://android',
    );
    expect(transport.refreshToken(response), 'refresh');
    final principal = await transport.principal(
      transport.accessToken(response),
      'local-device',
      online: true,
    );
    expect(principal.userId, 'test-account');
    expect(principal.deviceId, 'local-device');
    expect(principal.isEcosystemTier, isTrue);
    await expectLater(
      transport.principal(
        await jwt(audience: 'other-app'),
        'local-device',
        online: true,
      ),
      throwsA(isA<PassAuthFailure>()),
    );
    await expectLater(
      transport.principal(
        '${access.substring(0, access.lastIndexOf('.') + 1)}${_base64(List.filled(64, 0))}',
        'local-device',
        online: false,
      ),
      throwsA(isA<PassAuthFailure>()),
    );
  });

  test(
    'signed protobuf passport restores offline only for its account and device',
    () async {
      final transport = auth();
      addTearDown(transport.close);
      final passport = proto.OfflinePassport(
        passportId: 'passport',
        userId: 'test-account',
        deviceId: 'local-device',
        email: 'reader@example.test',
        appTier: proto.AppTier.APP_TIER_ECOSYSTEM,
        issuedAt: proto.Timestamp.fromDateTime(now),
        expiresAt: proto.Timestamp.fromDateTime(
          now.add(const Duration(days: 30)),
        ),
      );
      final payload = passport.writeToBuffer();
      final signature = await ed25519.sign(payload, keyPair: pair);
      final envelope = proto.OfflinePassport(
        payload: payload,
        serverSignatureEd25519: signature.bytes,
        signingKeyId: 'test-key',
      );
      final online = await transport.verifyPassport(
        envelope,
        deviceId: 'local-device',
        userId: 'test-account',
        online: true,
      );
      expect(online?.email, 'reader@example.test');
      expect(
        await transport.verifyPassport(
          envelope,
          deviceId: 'another-device',
          userId: 'test-account',
          online: false,
        ),
        isNull,
      );
      expect(
        await transport.verifyPassport(
          envelope,
          deviceId: 'local-device',
          userId: 'another-account',
          online: false,
        ),
        isNull,
      );
      final offline = await transport.verifyPassport(
        envelope,
        deviceId: 'local-device',
        userId: 'test-account',
        online: false,
      );
      expect(offline, online);
      envelope.payload = [...payload]..[0] = 0;
      expect(
        await transport.verifyPassport(
          envelope,
          deviceId: 'local-device',
          userId: 'test-account',
          online: false,
        ),
        isNull,
      );
    },
  );

  test(
    'device login accepts only verification links on its own issuer',
    () async {
      final transport = auth((request) async {
        expect(request.url.path, '/pass/device/authorize');
        expect(request.bodyFields['client_id'], 'oxwald.ibook');
        return http.Response(
          jsonEncode({
            'device_code': 'private-code',
            'user_code': 'ABCD-EFGH',
            'expires_in': 600,
            'interval': 5,
            'verification_uri_complete':
                'https://other.example.test/pass/device?user_code=ABCD-EFGH',
          }),
          200,
        );
      });
      addTearDown(transport.close);
      await expectLater(
        transport.authorizeDevice(),
        throwsA(isA<PassAuthFailure>()),
      );
    },
  );

  ReaderDeviceGrant availableGrant() => ReaderDeviceGrant(
    code: 'test-grant-code',
    userCode: 'TEST-CODE',
    url: issuer.replace(path: '/pass/device'),
    expiresAt: now.add(const Duration(minutes: 5)),
    interval: const Duration(seconds: 5),
  );

  test(
    'native passkey uses a single scoped grant and rejects a different rpId',
    () async {
      final requests = <(String, Map<String, dynamic>)>[];
      var validRpId = true;
      final transport = auth((request) async {
        expect(request.headers.containsKey('Authorization'), isFalse);
        expect(request.headers.containsKey('Cookie'), isFalse);
        final body =
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
        requests.add((request.url.path, body));
        if (request.url.path.endsWith('/start')) {
          return http.Response(
            jsonEncode({
              'session_id': 'ceremony',
              'publicKey': {
                'rpId': validRpId ? issuer.host : 'unrelated.example.test',
                'challenge': 'sample',
                'userVerification': 'required',
              },
            }),
            200,
          );
        }
        return http.Response('{"approved":true}', 200);
      });
      addTearDown(transport.close);
      final grant = availableGrant();
      final challenge = await transport.beginDevicePasskey(grant);
      expect(challenge.publicKey['rpId'], issuer.host);
      final credential = {
        'id': 'test-assertion',
        'response': {'authenticatorData': 'example'},
      };
      await transport.approveDeviceWithPasskey(grant, challenge, credential);
      expect(requests.map((request) => request.$1), [
        '/pass/api/v1/auth/device/passkey/start',
        '/pass/api/v1/auth/device/passkey/finish',
      ]);
      expect(requests.map((request) => request.$2), [
        {'client_id': 'oxwald.ibook', 'device_code': 'test-grant-code'},
        {
          'client_id': 'oxwald.ibook',
          'device_code': 'test-grant-code',
          'session_id': 'ceremony',
          'credential': credential,
        },
      ]);
      validRpId = false;
      await expectLater(
        transport.beginDevicePasskey(grant),
        throwsA(isA<PassAuthFailure>()),
      );
    },
  );

  test('native password keeps TOTP within the grant and refuses a hub token response', () async {
    final requests = <Map<String, dynamic>>[];
    final transport = auth((request) async {
      expect(request.url.path, '/pass/api/v1/auth/device/password');
      expect(request.headers.containsKey('Authorization'), isFalse);
      requests.add(
        jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
      );
      return requests.length == 1
          ? http.Response('{"error":{"code":"totp_required"}}', 401)
          : http.Response('{"access_token":"wrong-protocol"}', 200);
    });
    addTearDown(transport.close);
    final grant = availableGrant();
    await expectLater(
      transport.approveDeviceWithPassword(
        grant,
        identifier: 'reader',
        password: ' test-password ',
      ),
      throwsA(
        isA<PassAuthFailure>().having(
          (error) => error.code,
          'code',
          'totp_required',
        ),
      ),
    );
    await expectLater(
      transport.approveDeviceWithPassword(
        grant,
        identifier: 'reader',
        password: ' test-password ',
        totp: '123456',
      ),
      throwsA(
        isA<PassAuthFailure>().having(
          (error) => error.code,
          'code',
          'authorization_pending',
        ),
      ),
    );
    expect(requests.first['client_id'], 'oxwald.ibook');
    expect(requests.first['password'], ' test-password ');
    expect(requests.first.containsKey('totp_code'), isFalse);
    expect(requests.last['totp_code'], '123456');
    expect(requests.map((request) => request['device_code']), [
      'test-grant-code',
      'test-grant-code',
    ]);
  });

  test(
    'old server missing the native endpoint yields an actionable error',
    () async {
      final transport = auth(
        (request) async => http.Response('<html>Not found</html>', 404),
      );
      addTearDown(transport.close);
      await expectLater(
        transport.beginDevicePasskey(availableGrant()),
        throwsA(
          isA<PassAuthFailure>().having(
            (error) => error.code,
            'code',
            'native_auth_unavailable',
          ),
        ),
      );
    },
  );

  testWidgets('production shell starts at the login wall without an account', (
    tester,
  ) async {
    final transport = auth();
    final account = ReaderAccount(auth: transport, storage: storage);
    addTearDown(account.dispose);
    await tester.pumpWidget(OxwaldIBookApp(account: account));
    await tester.pumpAndSettle();
    expect(find.text('Войти через OxwaldPass'), findsOneWidget);
    expect(find.text('Библиотека'), findsNothing);
  });

  test('saved credential is attempted once and explicit sign-out suppresses it across restore', () async {
    final transport = _SavedPasskeyAuth(
      issuer: issuer,
      channel: channel,
      storage: storage,
    );
    final credentials = _ImmediateCredential(relyingPartyId: issuer.host);
    final account = ReaderAccount(
      auth: transport,
      storage: storage,
      credentials: credentials,
    );
    addTearDown(account.dispose);
    await account.restore();
    expect(account.canOfferSavedCredential, isTrue);
    await account.tryAvailableCredential();
    await account.tryAvailableCredential();
    expect(credentials.immediateAttempts, [true]);
    expect(transport.grantCount, 1);
    expect(account.error, isNull);

    await account.signOut();
    final restored = ReaderAccount(
      auth: transport,
      storage: storage,
      credentials: credentials,
    );
    addTearDown(restored.dispose);
    await restored.restore();
    expect(restored.canOfferSavedCredential, isFalse);
    await restored.tryAvailableCredential();
    expect(transport.grantCount, 1);
  });

  testWidgets(
    'offline refresh retries only while foreground with a saved session',
    (tester) async {
      const storedKey = 'ibook.pass.session.https://pass.example.test/pass';
      await storage.write(
        storedKey,
        jsonEncode({
          'user': 'test-account',
          'device': 'local-device',
          'access': 'test-access',
          'refresh': 'test-refresh',
          'expires': now.toIso8601String(),
        }),
      );
      final transport = _ReconnectAuth(
        issuer: issuer,
        channel: channel,
        storage: storage,
      );
      final account = ReaderAccount(auth: transport, storage: storage);
      addTearDown(account.dispose);
      account.setForeground(true);
      await account.restore();
      expect(transport.refreshCalls, 1);

      await tester.pump(const Duration(seconds: 29));
      expect(transport.refreshCalls, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(transport.refreshCalls, 2);
      await tester.pump(const Duration(minutes: 1));
      expect(
        transport.refreshCalls,
        2,
        reason: 'The current reconnect request is still in flight',
      );

      account.setForeground(false);
      transport.pendingRefresh.completeError(
        const PassAuthFailure('server_error'),
      );
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      expect(
        transport.refreshCalls,
        2,
        reason: 'Background reader does not retry',
      );

      account.setForeground(true);
      await tester.pump();
      expect(transport.refreshCalls, 3, reason: 'Resuming retries immediately');
      await account.signOut();
      expect(transport.revokeCalls, 1);
      expect(await storage.read(storedKey), isNull);
      await tester.pump(const Duration(minutes: 1));
      expect(
        transport.refreshCalls,
        3,
        reason: 'There is no session to refresh after sign-out',
      );
    },
  );

  test('manual Android cancellation is reported on the login screen', () async {
    final transport = _SavedPasskeyAuth(
      issuer: issuer,
      channel: channel,
      storage: storage,
    );
    final credentials = _ImmediateCredential(
      relyingPartyId: issuer.host,
      issue: ReaderCredentialIssue.cancelled,
    );
    final account = ReaderAccount(
      auth: transport,
      storage: storage,
      credentials: credentials,
    );
    addTearDown(account.dispose);
    await account.restore();
    await account.signInWithPasskey();
    expect(account.error, 'Выбор ключа отменён. Попробуйте ещё раз');
    expect(account.passkeyStage, isNull);
    expect(transport.approvals, 0);
  });

  testWidgets(
    'discoverable and older Pass options require a UUID even with typed login',
    (tester) async {
      final transport = _SavedPasskeyAuth(
        issuer: issuer,
        channel: channel,
        storage: storage,
      );
      final credentials = _ReturnedCredential(relyingPartyId: issuer.host);
      final account = ReaderAccount(
        auth: transport,
        storage: storage,
        credentials: credentials,
      );
      addTearDown(account.dispose);
      await account.restore();

      for (final (identifier, handle) in [
        (null, null),
        ('reader@example.test', null),
        ('reader@example.test', 'null'),
        ('reader@example.test', 'dXNlcg'),
        ('reader@example.test', '${'a' * 21}!'),
      ]) {
        credentials.userHandle = handle;
        await account.signInWithPasskey(identifier: identifier);
        expect(
          account.error,
          contains('Выберите другой ключ или войдите с паролем'),
        );
        expect(transport.identifier, identifier);
        expect(transport.approvals, 0);
      }

      credentials.userHandle = _base64(List<int>.filled(16, 5));
      final signIn = account.signInWithPasskey(
        identifier: 'reader@example.test',
      );
      await tester.pump();
      expect(transport.identifier, 'reader@example.test');
      expect(transport.approvals, 1);
      expect(account.passkeyStage, ReaderPasskeyStage.waitingForToken);
      await tester.pump(const Duration(seconds: 4));
      expect(transport.polls, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(transport.polls, 1);
      expect(account.passkeyStage, ReaderPasskeyStage.waitingForToken);
      await tester.pump(const Duration(seconds: 5));
      await signIn;
      expect(transport.polls, 2);
      expect(account.error, 'OxwaldPass не завершил выдачу сеанса');
      expect(account.passkeyStage, isNull);
    },
  );

  testWidgets(
    'named ceremony allows a missing handle only for an offered credential',
    (tester) async {
      final transport = _SavedPasskeyAuth(
        issuer: issuer,
        channel: channel,
        storage: storage,
      )..allowedCredentials = ['aWQ='];
      final credentials = _ReturnedCredential(relyingPartyId: issuer.host);
      final account = ReaderAccount(
        auth: transport,
        storage: storage,
        credentials: credentials,
      );
      addTearDown(account.dispose);
      await account.restore();

      credentials.rawId = 'bm90LW9mZmVyZWQ';
      await account.signInWithPasskey(identifier: 'reader@example.test');
      expect(account.error, contains('Выбранный ключ не подходит'));
      expect(transport.approvals, 0);

      credentials.rawId = 'aWQ';
      await account.signInWithPasskey();
      expect(account.error, contains('Ключ не вернул идентификатор аккаунта'));
      expect(transport.approvals, 0);

      credentials.userHandle = 'dXNlcg';
      await account.signInWithPasskey(identifier: 'reader@example.test');
      expect(account.error, contains('Ключ не вернул идентификатор аккаунта'));
      expect(transport.approvals, 0);

      credentials.userHandle = null;
      final signIn = account.signInWithPasskey(
        identifier: 'reader@example.test',
      );
      await tester.pump();
      expect(transport.approvals, 1);
      expect(account.passkeyStage, ReaderPasskeyStage.waitingForToken);
      account.cancelSignIn();
      await tester.pump(const Duration(seconds: 5));
      await signIn;
    },
  );
}

final class _ImmediateCredential extends ReaderCredentials {
  _ImmediateCredential({
    required super.relyingPartyId,
    this.issue = ReaderCredentialIssue.unavailable,
  });

  final ReaderCredentialIssue issue;
  final immediateAttempts = <bool>[];

  @override
  bool get supported => true;

  @override
  Future<Map<String, dynamic>> assertion(
    Map<String, dynamic> publicKey, {
    required bool immediatelyAvailable,
  }) async {
    immediateAttempts.add(immediatelyAvailable);
    throw ReaderCredentialException(issue);
  }
}

final class _ReturnedCredential extends ReaderCredentials {
  _ReturnedCredential({required super.relyingPartyId});

  String? userHandle;
  String rawId = 'aWQ';

  @override
  bool get supported => true;

  @override
  Future<Map<String, dynamic>> assertion(
    Map<String, dynamic> publicKey, {
    required bool immediatelyAvailable,
  }) async => {
    'id': 'test-credential',
    'rawId': rawId,
    'response': {
      'authenticatorData': 'dGVzdA',
      if (userHandle case final handle?) 'userHandle': handle,
    },
  };
}

final class _SavedPasskeyAuth extends PassReaderAuth {
  _SavedPasskeyAuth({
    required super.issuer,
    required super.channel,
    required super.storage,
  });

  int grantCount = 0;
  int approvals = 0;
  int polls = 0;
  String? identifier;
  List<String> allowedCredentials = const [];

  @override
  Future<ReaderDeviceGrant> authorizeDevice() async {
    grantCount++;
    return ReaderDeviceGrant(
      code: 'test-grant',
      userCode: 'TEST-CODE',
      url: endpoint('device'),
      expiresAt: DateTime.now().add(const Duration(minutes: 5)),
      interval: const Duration(seconds: 5),
    );
  }

  @override
  Future<ReaderPasskeyChallenge> beginDevicePasskey(
    ReaderDeviceGrant grant, {
    String? identifier,
  }) async {
    this.identifier = identifier;
    return ReaderPasskeyChallenge('test-ceremony', {
      'rpId': issuer.host,
      'challenge': 'example',
      'userVerification': 'required',
      if (allowedCredentials.isNotEmpty)
        'allowCredentials': [
          for (final id in allowedCredentials) {'id': id, 'type': 'public-key'},
        ],
    });
  }

  @override
  Future<void> approveDeviceWithPasskey(
    ReaderDeviceGrant grant,
    ReaderPasskeyChallenge challenge,
    Map<String, dynamic> assertion,
  ) async {
    approvals++;
  }

  @override
  Future<Map<String, dynamic>> poll(String code) async {
    polls++;
    throw PassAuthFailure(
      polls == 1 ? 'authorization_pending' : 'server_error',
    );
  }
}

final class _ReconnectAuth extends PassReaderAuth {
  _ReconnectAuth({
    required super.issuer,
    required super.channel,
    required super.storage,
  });

  final pendingRefresh = Completer<Map<String, dynamic>>();
  int refreshCalls = 0;
  int revokeCalls = 0;

  @override
  Future<Map<String, dynamic>> refresh(String refreshToken) {
    refreshCalls++;
    if (refreshCalls == 2) return pendingRefresh.future;
    return Future.error(const PassAuthFailure('server_error'));
  }

  @override
  Future<void> revoke(String refreshToken) async {
    revokeCalls++;
  }
}
