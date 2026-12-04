import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_auth/oxwald_auth.dart';
import 'package:oxwald_proto/oxwald_proto.dart' as proto;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'pass_reader_auth.dart';
import 'reader_identity.dart';

class ReaderAccount extends ChangeNotifier {
  ReaderAccount({
    PassReaderAuth? auth,
    SecureStorage storage = const ReaderSecureStorage(),
    AndroidSsoBridge? bridge,
  }) : _storage = storage,
       _auth = auth ?? _defaultAuth(storage),
       _broker = AndroidSsoCoordinator(
         bridge: bridge ?? const ReaderAndroidSso(),
         packageName: 'ru.oxwald.pass',
         trustedCertSha256: const String.fromEnvironment(
           'OXWALD_PASS_ANDROID_CERT_SHA256',
           defaultValue: '66A3C263BC295C3194204E1917F9C8C25B22580FA791E97932D190F248CEE87E',
         ),
       ),
       _key = DeviceKeyManager(
         storage: storage,
         keyPrefix: 'ibook.pass.device',
       );

  final SecureStorage _storage;
  final PassReaderAuth _auth;
  final AndroidSsoCoordinator _broker;
  final DeviceKeyManager _key;
  AuthPrincipal? _principal;
  _StoredSession? _session;
  ReaderDeviceGrant? _grant;
  Future<void>? _refreshing;
  Future<void> _sessionWrites = Future<void>.value();
  Timer? _reconnect;
  Timer? _passportExpiry;
  bool _restoring = true;
  bool _busy = false;
  bool _online = false;
  bool _foreground = false;
  bool _disposed = false;
  int _operation = 0;
  String? _error;

  String? get userId => _principal?.userId;
  String? get deviceId => _principal?.deviceId;
  String? get email => _principal?.email;
  bool get isAuthenticated => _principal != null;
  bool get isOnline => isAuthenticated && _online;
  bool get restoring => _restoring;
  bool get busy => _busy;
  String? get error => _error;
  ReaderDeviceGrant? get grant => _grant;
  Uri get issuer => _auth.issuer;
  ClientChannel get channel => _auth.channel;
  String get _sessionKey => 'ibook.pass.session.$issuer';

  static const _reconnectInterval = Duration(seconds: 30);

  static PassReaderAuth _defaultAuth(SecureStorage storage) {
    final issuer = Uri.parse(
      const String.fromEnvironment(
        'OXWALD_PASS_ISSUER',
        defaultValue: 'https://oxwald.ru/pass',
      ),
    );
    if (issuer.scheme != 'https' ||
        issuer.host.isEmpty ||
        issuer.userInfo.isNotEmpty ||
        issuer.hasQuery ||
        issuer.hasFragment ||
        issuer.path.endsWith('/')) {
      throw ArgumentError(
        'OxwaldPass requires an HTTPS issuer without a trailing slash',
      );
    }
    return PassReaderAuth(
      issuer: issuer,
      channel: ClientChannel(
        issuer.host,
        port: issuer.port,
        options: const ChannelOptions(credentials: ChannelCredentials.secure()),
      ),
      storage: storage,
    );
  }

  Future<Directory> accountDirectory() async {
    final account = userId;
    if (account == null) throw StateError('OxwaldPass account required');
    final base = await getApplicationSupportDirectory();
    final name = sha256.convert(utf8.encode(account));
    return Directory('${base.path}/accounts/$name').create(recursive: true);
  }

  void setForeground(bool foreground) {
    if (_foreground == foreground || _disposed) return;
    _foreground = foreground;
    _scheduleReconnect();
    if (foreground && !_restoring) unawaited(refresh());
  }

  void _scheduleReconnect() {
    if (!_foreground ||
        _disposed ||
        _restoring ||
        _busy ||
        _online ||
        _session == null) {
      _reconnect?.cancel();
      _reconnect = null;
      return;
    }
    // The app may regain its connection without leaving the foreground.
    _reconnect ??= Timer.periodic(
      _reconnectInterval,
      (_) => unawaited(refresh()),
    );
  }

  Future<void> restore() async {
    if (!_restoring) return;
    try {
      final stored = await _storage.read(_sessionKey);
      if (stored != null) {
        final session = _StoredSession.decode(stored);
        _session = session;
        _useOfflinePrincipal(await _offlinePrincipal(session), session);
        if (_principal == null) {
          await refresh();
        } else {
          // A verified passport can unlock the reader immediately on startup.
          unawaited(refresh());
        }
      }
    } on Exception {
      _error = 'Не удалось восстановить вход в OxwaldPass';
    } finally {
      _restoring = false;
      _changed();
    }
  }

  /// Try the trusted installed Pass first. Browser device verification also
  /// works with different Android signing keys and supports Passkeys/password.
  Future<void> signIn({bool browserOnly = false}) async {
    if (_busy || isAuthenticated) return;
    final operation = ++_operation;
    _error = null;
    _busy = true;
    _changed();
    try {
      if (!browserOnly && Platform.isAndroid) {
        final pkce = await PkceChallenge.generate();
        final result = await _broker.tryAuthorize(
          AndroidSsoRequest(
            clientId: readerAppId,
            codeChallenge: pkce.codeChallenge,
            scopes: readerScopes,
            state: PkceChallenge.generateState(),
            packageName: 'ru.oxwald.pass',
            action: 'ru.oxwald.pass.ACTION_SSO_AUTH',
          ),
        );
        if (result != null) {
          if (result.redirectUri != 'oxwald-sso://android') {
            throw const PassAuthFailure('invalid_redirect');
          }
          final response = await _auth.exchange(
            result.authorizationCode,
            pkce.codeVerifier,
            result.redirectUri,
          );
          await _accept(response, operation);
          return;
        }
      }
      final grant = await _auth.authorizeDevice();
      if (!_current(operation)) return;
      _grant = grant;
      _changed();
      await _waitForApproval(grant, operation);
    } on Exception catch (error) {
      if (_current(operation)) {
        _error = switch (error) {
          PassAuthFailure(code: 'invalid_client') =>
            'OxwaldIBook ещё не зарегистрирован в OxwaldPass',
          PassAuthFailure(code: 'access_denied') => 'Вход отклонён',
          PassAuthFailure(code: 'expired_token') =>
            'Код истёк. Запросите новый',
          _ => 'Не удалось войти в OxwaldPass',
        };
      }
    } finally {
      if (_current(operation)) {
        _grant = null;
        _busy = false;
        _changed();
      }
    }
  }

  Future<void> _waitForApproval(ReaderDeviceGrant grant, int operation) async {
    var interval = grant.interval;
    while (DateTime.now().isBefore(grant.expiresAt)) {
      await Future<void>.delayed(interval);
      if (!_current(operation)) return;
      try {
        final response = await _auth.poll(grant.code);
        await _accept(response, operation);
        return;
      } on PassAuthFailure catch (error) {
        if (error.code == 'authorization_pending') continue;
        if (error.code != 'slow_down') rethrow;
        interval += const Duration(seconds: 5);
      }
    }
    throw const PassAuthFailure('expired_token');
  }

  Future<void> openVerification() async {
    final path = _grant?.url;
    if (path == null) return;
    try {
      if (await launchUrl(path, mode: LaunchMode.externalApplication)) return;
    } on PlatformException {
      // The verification QR remains usable on a second device.
    }
    _error = 'Не удалось открыть браузер';
    _changed();
  }

  void cancelSignIn() {
    _operation++;
    _grant = null;
    _busy = false;
    _changed();
  }

  Future<void> refresh() {
    final current = _refreshing;
    if (current != null) return current;
    final pending = _refresh();
    _refreshing = pending;
    return pending.whenComplete(() => _refreshing = null);
  }

  Future<void> _refresh() async {
    final previous = _session;
    if (previous == null || _disposed || _busy) return;
    final operation = _operation;
    try {
      final response = await _auth.refresh(previous.refresh);
      await _accept(response, operation, previous: previous);
    } on Exception catch (error) {
      if (!_current(operation)) return;
      if (error is PassAuthFailure &&
          const {
            'invalid_grant',
            'invalid_client',
            'device_revoked',
          }.contains(error.code)) {
        await _clear(operation);
        return;
      }
      // The refresh request can fail offline while the server-signed passport is still valid.
      final offline = await _offlinePrincipal(previous);
      if (!_current(operation)) return;
      _useOfflinePrincipal(offline, previous);
      _changed();
    }
  }

  Future<AuthPrincipal?> _offlinePrincipal(_StoredSession session) async {
    final passport = session.passport;
    if (passport == null) return null;
    try {
      return await _auth.verifyPassport(
        passport,
        deviceId: session.deviceId,
        userId: session.userId,
        online: false,
      );
    } on Exception {
      return null;
    }
  }

  void _useOfflinePrincipal(AuthPrincipal? principal, _StoredSession session) {
    _passportExpiry?.cancel();
    _principal = principal;
    _online = false;
    if (principal == null) return;
    final verified = proto.OfflinePassport.fromBuffer(
      session.passport!.payload,
    );
    final remaining = verified.expiresAt.toDateTime().difference(
      DateTime.now(),
    );
    _passportExpiry = Timer(remaining, () {
      _principal = null;
      _changed();
      unawaited(refresh());
    });
  }

  Future<void> _accept(
    Map<String, dynamic> response,
    int operation, {
    _StoredSession? previous,
  }) async {
    final access = _auth.accessToken(response);
    final refresh = _auth.refreshToken(response);
    final expires = _auth.accessExpiry(response);
    final confirmed = await _auth.principal(access, '', online: true);
    if (!_current(operation)) return;
    if (previous != null) {
      if (previous.userId != confirmed.userId)
        throw const PassAuthFailure('invalid_grant');
      // Refresh rotates the server token. Keep the replacement even when a
      // subsequent device or passport request fails during the same operation.
      final rotated = _StoredSession(
        confirmed.userId,
        previous.deviceId,
        access,
        refresh,
        expires,
        previous.passport,
      );
      await _writeSession(operation, rotated);
      if (!_current(operation)) return;
      _session = rotated;
    }
    final deviceId = await _auth.getOrRegisterDevice(
      access,
      confirmed.userId,
      await _key.getPublicKeyBytes(),
    );
    final principal = AuthPrincipal.fromJson({
      ...confirmed.toJson(),
      'device_id': deviceId,
    });
    var passport = previous?.deviceId == deviceId ? previous?.passport : null;
    try {
      final issued = await _auth.issuePassport(access, deviceId);
      if (await _auth.verifyPassport(
            issued,
            deviceId: deviceId,
            userId: confirmed.userId,
            online: true,
          ) !=
          null) {
        passport = issued;
      }
    } on Exception {
      // An online login can proceed while the server temporarily cannot issue a passport.
    }
    if (!_current(operation)) return;
    final stored = _StoredSession(
      confirmed.userId,
      deviceId,
      access,
      refresh,
      expires,
      passport,
    );
    await _writeSession(operation, stored);
    if (!_current(operation)) return;
    _session = stored;
    _passportExpiry?.cancel();
    _principal = principal;
    _online = true;
    _error = null;
    _changed();
  }

  Future<CallOptions> authenticatedOptions() async {
    if (_session?.expires.isBefore(
          DateTime.now().add(const Duration(seconds: 40)),
        ) ??
        false) {
      await refresh();
    }
    final current = _session;
    if (!isOnline || current == null) throw const PassAuthFailure('offline');
    return PassReaderAuth.options(current.access);
  }

  Future<void> _clear(int operation) async {
    if (!_current(operation)) return;
    _passportExpiry?.cancel();
    _session = null;
    _principal = null;
    _online = false;
    _changed();
    try {
      await _writeSession(operation, null);
    } on Exception {
      if (_current(operation)) {
        _error = 'Не удалось очистить сохранённый вход на устройстве';
        _changed();
      }
    }
  }

  Future<void> _writeSession(int operation, _StoredSession? session) {
    final write = _sessionWrites.then((_) async {
      if (session == null) {
        await _storage.delete(_sessionKey);
      } else if (_current(operation)) {
        await _storage.write(_sessionKey, session.encode());
      }
    });
    _sessionWrites = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> signOut() async {
    final refresh = _session?.refresh;
    final operation = ++_operation;
    await _clear(operation);
    if (refresh == null) return;
    try {
      await _auth.revoke(refresh);
    } on Exception {
      // Local logout succeeds without a connection.
    }
  }

  bool _current(int operation) => !_disposed && _operation == operation;

  void _changed() {
    if (_disposed) return;
    _scheduleReconnect();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _reconnect?.cancel();
    _passportExpiry?.cancel();
    _auth.close();
    unawaited(channel.shutdown());
    super.dispose();
  }
}

class _StoredSession {
  const _StoredSession(
    this.userId,
    this.deviceId,
    this.access,
    this.refresh,
    this.expires,
    this.passport,
  );

  final String userId;
  final String deviceId;
  final String access;
  final String refresh;
  final DateTime expires;
  final proto.OfflinePassport? passport;

  factory _StoredSession.decode(String stored) {
    final json = jsonDecode(stored);
    if (json is! Map<String, dynamic>)
      throw const FormatException('Invalid OxwaldPass session');
    String requiredField(String field) {
      final value = json[field];
      if (value is String && value.isNotEmpty) return value;
      throw const FormatException('Invalid OxwaldPass session');
    }

    final rawPassport = json['passport'];
    if (rawPassport != null && rawPassport is! String)
      throw const FormatException('Invalid OxwaldPass session');
    return _StoredSession(
      requiredField('user'),
      requiredField('device'),
      requiredField('access'),
      requiredField('refresh'),
      DateTime.parse(requiredField('expires')),
      rawPassport == null
          ? null
          : proto.OfflinePassport.fromBuffer(base64Decode(rawPassport)),
    );
  }

  String encode() => jsonEncode({
    'user': userId,
    'device': deviceId,
    'access': access,
    'refresh': refresh,
    'expires': expires.toUtc().toIso8601String(),
    'passport': passport == null
        ? null
        : base64Encode(passport!.writeToBuffer()),
  });
}

class ReaderSecureStorage implements SecureStorage {
  const ReaderSecureStorage();

  static const _platform = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  @override
  Future<void> delete(String key) => _platform.delete(key: key);

  @override
  Future<void> deleteAll() => _platform.deleteAll();

  @override
  Future<String?> read(String key) => _platform.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _platform.write(key: key, value: value);
}

class ReaderAndroidSso implements AndroidSsoBridge {
  const ReaderAndroidSso();

  static const _channel = MethodChannel('ru.oxwald.oxwaldibook/sso');

  @override
  Future<bool> isPackageInstalled(String packageName) async =>
      await _channel.invokeMethod<bool>('hasBroker') ?? false;

  @override
  Future<String?> getPackageSigningCertSha256(String packageName) =>
      _channel.invokeMethod<String>('brokerCertificate');

  @override
  Future<AndroidSsoResult?> launchSsoIntent(AndroidSsoRequest request) async {
    final result = await _channel.invokeMapMethod<String, String>('authorize', {
      'client_id': request.clientId,
      'code_challenge': request.codeChallenge,
      'code_challenge_method': request.codeChallengeMethod,
      'state': request.state,
      'scopes': request.scopes,
    });
    final code = result?['authorization_code'];
    final state = result?['state'];
    final redirect = result?['redirect_uri'];
    if (code == null || state == null || redirect == null) return null;
    return AndroidSsoResult(
      authorizationCode: code,
      state: state,
      redirectUri: redirect,
    );
  }
}
