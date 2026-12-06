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

  test(
    'does not open a discoverable key picker when no Pass broker is available',
    () async {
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
      expect(account.canOfferSavedCredential, isFalse);
      await account.tryAvailableCredential();
      await account.tryAvailableCredential();
      expect(credentials.immediateAttempts, isEmpty);
      expect(transport.grantCount, 0);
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
      expect(transport.grantCount, 0);
    },
  );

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
    )..allowedCredentials = ['aWQ'];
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
    await account.signInWithPasskey(identifier: 'reader@example.test');
    expect(account.error, 'Выбор ключа отменён. Попробуйте ещё раз');
    expect(account.passkeyStage, isNull);
    expect(transport.approvals, 0);
  });

  testWidgets(
    'rejects unscoped options before Android and polls only after named approval',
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

      await account.signInWithPasskey(identifier: '  ');
      expect(transport.grantCount, 0);
      await account.signInWithPasskey(identifier: 'reader@example.test');
      expect(
        account.error,
        contains('не подготовил ключи для указанного аккаунта'),
      );
      expect(credentials.requests, 0);
      expect(transport.approvals, 0);

      transport.allowedCredentials = ['aWQ'];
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

  test(
    'trusted Pass broker uses one automatic consent and a scoped PKCE exchange',
    () async {
      final bridge = _BrokerBridgeFixture()..code = 'one-time-code';
      final credentials = _ImmediateCredential(relyingPartyId: issuer.host);
      final transport = _BrokerAuth(
        issuer: issuer,
        channel: channel,
        storage: storage,
      );
      final account = ReaderAccount(
        auth: transport,
        storage: storage,
        credentials: credentials,
        bridge: bridge,
      );
      addTearDown(account.dispose);
      await account.restore();
      await account.tryAvailableCredential();
      await account.tryAvailableCredential();

      final request = bridge.requests.single;
      expect(request.packageName, 'ru.oxwald.pass');
      expect(request.action, 'ru.oxwald.pass.ACTION_SSO_AUTH');
      expect(request.clientId, 'oxwald.ibook');
      expect(request.scopes, ['openid', 'profile', 'email']);
      expect(request.state, matches(r'^[A-Za-z0-9_-]{32}$'));
      expect(request.codeChallengeMethod, 'S256');
      final (code, verifier, redirect) = transport.exchanges.single;
      expect(code, 'one-time-code');
      expect(redirect, 'oxwald-sso://android');
      expect(
        (await PkceChallenge.fromVerifier(verifier)).codeChallenge,
        request.codeChallenge,
      );
      expect(account.userId, 'test-user');
      expect(transport.grantCount, 0);
      expect(credentials.immediateAttempts, isEmpty);

      await account.signOut();
      final restored = ReaderAccount(
        auth: transport,
        storage: storage,
        credentials: credentials,
        bridge: bridge,
      );
      addTearDown(restored.dispose);
      await restored.restore();
      await restored.tryAvailableCredential();
      expect(restored.isAuthenticated, isFalse);
      expect(bridge.requests, hasLength(1));
      await restored.signIn();
      expect(bridge.requests, hasLength(2));
      expect(restored.userId, 'test-user');
    },
  );

  test('broker cancellation and invalid state never exchange a code or start another chooser', () async {
    final bridge = _BrokerBridgeFixture();
    final transport = _BrokerAuth(
      issuer: issuer,
      channel: channel,
      storage: storage,
    );
    final credentials = _ImmediateCredential(relyingPartyId: issuer.host);
    final account = ReaderAccount(
      auth: transport,
      storage: storage,
      credentials: credentials,
      bridge: bridge,
    );
    addTearDown(account.dispose);
    await account.restore();
    await account.tryAvailableCredential();
    expect(bridge.requests, hasLength(1));
    expect(transport.exchanges, isEmpty);
    expect(credentials.immediateAttempts, isEmpty);

    bridge.code = 'one-time-code';
    bridge.invalidState = true;
    await account.signIn();
    expect(transport.exchanges, isEmpty);
    bridge.invalidState = false;
    bridge.redirect = 'https://other.invalid';
    await account.signIn();
    expect(transport.exchanges, isEmpty);
    expect(transport.grantCount, 0);
  });

  test('a new Pass approval replaces a revoked reader device key', () async {
    final bridge = _BrokerBridgeFixture()..code = 'one-time-code';
    final transport = _BrokerAuth(
      issuer: issuer,
      channel: channel,
      storage: storage,
    );
    final account = ReaderAccount(
      auth: transport,
      storage: storage,
      credentials: _ImmediateCredential(relyingPartyId: issuer.host),
      bridge: bridge,
    );
    addTearDown(account.dispose);
    await account.restore();
    await account.signIn();
    final initialKey = transport.deviceKeys.single;
    await account.signOut();
    transport.revokedKey = initialKey;

    await account.signIn();

    expect(account.userId, 'test-user');
    expect(transport.deviceKeys, hasLength(3));
    expect(transport.deviceKeys[1], initialKey);
    expect(transport.deviceKeys.last, isNot(initialKey));
  });

  test(
    'an untrusted Pass package never gets an IBook authorization request',
    () async {
      final bridge = _BrokerBridgeFixture()..certificate = 'different';
      final transport = _BrokerAuth(
        issuer: issuer,
        channel: channel,
        storage: storage,
      );
      final credentials = _ImmediateCredential(relyingPartyId: issuer.host);
      final account = ReaderAccount(
        auth: transport,
        storage: storage,
        credentials: credentials,
        bridge: bridge,
      );
      addTearDown(account.dispose);
      await account.restore();
      await account.tryAvailableCredential();
      expect(bridge.requests, isEmpty);
      expect(transport.exchanges, isEmpty);
      expect(credentials.immediateAttempts, isEmpty);
    },
  );
}

final class _BrokerBridgeFixture implements AndroidSsoBridge {
  String? certificate =
      '66a3c263bc295c3194204e1917f9c8c25b22580fa791e97932d190f248cee87e';
  String? code;
  bool invalidState = false;
  String redirect = 'oxwald-sso://android';
  final requests = <AndroidSsoRequest>[];

  @override
  Future<bool> isPackageInstalled(String packageName) async =>
      packageName == 'ru.oxwald.pass';

  @override
  Future<String?> getPackageSigningCertSha256(String packageName) async =>
      certificate;

  @override
  Future<AndroidSsoResult?> launchSsoIntent(AndroidSsoRequest request) async {
    requests.add(request);
    final accepted = code;
    if (accepted == null) return null;
    return AndroidSsoResult(
      authorizationCode: accepted,
      state: invalidState ? 'other-state' : request.state,
      redirectUri: redirect,
    );
  }
}

final class _BrokerAuth extends _SavedPasskeyAuth {
  _BrokerAuth({
    required super.issuer,
    required super.channel,
    required super.storage,
  });

  final exchanges = <(String, String, String)>[];
  final deviceKeys = <String>[];
  String? revokedKey;

  @override
  Future<Map<String, dynamic>> exchange(
    String code,
    String verifier,
    String redirectUri,
  ) async {
    exchanges.add((code, verifier, redirectUri));
    return {
      'access_token': 'test-access',
      'refresh_token': 'test-refresh',
      'expires_in': 300,
    };
  }

  @override
  Future<AuthPrincipal> principal(
    String jwt,
    String deviceId, {
    required bool online,
  }) async => AuthPrincipal.fromJson({
    'user_id': 'test-user',
    'device_id': deviceId,
    'app_id': 'oxwald.ibook',
    'app_tier': 'ECOSYSTEM',
    'email': 'reader@example.test',
  });

  @override
  Future<String> getOrRegisterDevice(
    String token,
    String userId,
    List<int> publicKey,
  ) async {
    final key = base64Encode(publicKey);
    deviceKeys.add(key);
    if (key == revokedKey) throw const PassAuthFailure('device_revoked');
    return 'test-device';
  }

  @override
  Future<proto.OfflinePassport> issuePassport(
    String token,
    String deviceId,
  ) async => throw const PassAuthFailure('server_error');

  @override
  Future<void> revoke(String refreshToken) async {}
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
  int requests = 0;

  @override
  bool get supported => true;

  @override
  Future<Map<String, dynamic>> assertion(
    Map<String, dynamic> publicKey, {
    required bool immediatelyAvailable,
  }) async {
    requests++;
    return {
      'id': 'test-credential',
      'rawId': rawId,
      'response': {
        'authenticatorData': 'dGVzdA',
        if (userHandle case final handle?) 'userHandle': handle,
      },
    };
  }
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
