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
