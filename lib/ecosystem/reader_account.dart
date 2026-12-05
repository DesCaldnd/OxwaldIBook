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

import '../platform/reader_credentials.dart';
import 'pass_reader_auth.dart';
import 'reader_identity.dart';

enum ReaderPasskeyStage {
  requesting,
  choosing,
  confirming,
  waitingForToken,
  openingSession,
}

const _passBrokerPackage = 'ru.oxwald.pass';
const _passBrokerAction = 'ru.oxwald.pass.ACTION_SSO_AUTH';
const _passBrokerRedirect = 'oxwald-sso://android';
const _passBrokerCertificate =
    '66a3c263bc295c3194204e1917f9c8c25b22580fa791e97932d190f248cee87e';

class ReaderAccount extends ChangeNotifier {
  ReaderAccount({
    PassReaderAuth? auth,
    SecureStorage storage = const ReaderSecureStorage(),
    AndroidSsoBridge? bridge,
    ReaderCredentials? credentials,
  }) : _storage = storage,
       _auth = auth ?? _defaultAuth(storage),
       _brokerSupported = bridge != null || Platform.isAndroid,
       _broker = AndroidSsoCoordinator(
         bridge: bridge ?? const ReaderAndroidSso(),
         packageName: _passBrokerPackage,
         trustedCertSha256: _passBrokerCertificate,
       ),
       _key = DeviceKeyManager(
         storage: storage,
         keyPrefix: 'ibook.pass.device',
       ) {
    _credentials =
        credentials ?? ReaderCredentials(relyingPartyId: _auth.issuer.host);
  }

  final SecureStorage _storage;
  final PassReaderAuth _auth;
  final AndroidSsoCoordinator _broker;
  final bool _brokerSupported;
  final DeviceKeyManager _key;
  late final ReaderCredentials _credentials;
  AuthPrincipal? _principal;
  _StoredSession? _session;
  ReaderDeviceGrant? _grant;
  ReaderDeviceGrant? _passwordGrant;
  Future<void>? _refreshing;
  Future<void> _sessionWrites = Future<void>.value();
  Timer? _reconnect;
  Timer? _passportExpiry;
  bool _restoring = true;
  bool _busy = false;
  bool _online = false;
  bool _needsTotp = false;
  bool _nativeAuthUnavailable = false;
  bool _automaticCredentialTried = false;
  bool _suppressAutomaticCredential = false;
  bool _credentialPrompt = false;
  ReaderPasskeyStage? _passkeyStage;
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
  bool get needsTotp => _needsTotp;
  bool get passkeySupported => _credentials.supported;
  ReaderPasskeyStage? get passkeyStage => _passkeyStage;
  bool get canOfferSavedCredential =>
      !_restoring &&
      !_busy &&
      !_disposed &&
      !isAuthenticated &&
      (_brokerSupported || (passkeySupported && !_nativeAuthUnavailable)) &&
      !_automaticCredentialTried &&
      !_suppressAutomaticCredential;
  String? get error => _error;
  ReaderDeviceGrant? get grant => _grant;
  Uri get issuer => _auth.issuer;
  ClientChannel get channel => _auth.channel;
  String get _sessionKey => 'ibook.pass.session.$issuer';
  String get _signedOutKey => '$_sessionKey.explicit_sign_out';

  static const _reconnectInterval = Duration(seconds: 30);
  // Pass uses a 16-byte account UUID as the WebAuthn user handle.
  static final _deviceUserHandle = RegExp(r'^[A-Za-z0-9_-]{22}(?:==)?$');
  static final _base64UrlCredential = RegExp(r'^[A-Za-z0-9_-]+={0,2}$');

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
      _suppressAutomaticCredential = await _storage.read(_signedOutKey) == '1';
      final stored = _suppressAutomaticCredential
          ? null
          : await _storage.read(_sessionKey);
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

  /// The trusted hub broker is optional. Off-device QR uses the same scoped
  /// device grant without launching an external browser from the reader.
  Future<void> signIn({bool qrOnly = false}) => _runSignIn((operation) async {
    _needsTotp = false;
    _passwordGrant = null;
    if (!qrOnly && await _tryBroker(operation)) return;
    if (!_current(operation)) return;
    final grant = await _auth.authorizeDevice();
    if (!_current(operation)) return;
    _grant = grant;
    _changed();
    await _waitForApproval(grant, operation);
  });

  Future<void> tryAvailableCredential() async {
    if (!canOfferSavedCredential) return;
    _automaticCredentialTried = true;
    if (_brokerSupported) {
      var attempted = false;
      await _runSignIn((operation) async {
        attempted = await _tryBroker(operation);
      });
      if (attempted || _error != null || _disposed || isAuthenticated) return;
    }
    if (passkeySupported && !_nativeAuthUnavailable) {
      await signInWithPasskey(immediatelyAvailable: true);
    }
  }

  Future<bool> _tryBroker(int operation) async {
    if (!_brokerSupported) return false;
    final trusted = await _broker.isTrustedSsoAvailable();
    if (!_current(operation)) return true;
    if (!trusted) return false;

    final pkce = await PkceChallenge.generate();
    if (!_current(operation)) return true;
    final result = await _broker.tryAuthorize(AndroidSsoRequest(
      clientId: readerAppId,
      codeChallenge: pkce.codeChallenge,
      scopes: readerScopes,
      state: PkceChallenge.generateState(),
      packageName: _passBrokerPackage,
      action: _passBrokerAction,
    ));
    if (!_current(operation) || result == null) return true;
    if (result.redirectUri != _passBrokerRedirect) {
      throw const PassAuthFailure('invalid_redirect');
    }
    final response = await _auth.exchange(
      result.authorizationCode,
      pkce.codeVerifier,
      result.redirectUri,
    );
    if (_current(operation)) await _accept(response, operation);
    return true;
  }

  Future<void> signInWithPasskey({
    String? identifier,
    bool immediatelyAvailable = false,
  }) => _runSignIn((operation) async {
    _needsTotp = false;
    _passwordGrant = null;
    if (!passkeySupported) {
      throw const ReaderCredentialException(ReaderCredentialIssue.unavailable);
    }
    final login = identifier?.trim();
    if (login != null && login.length > 320)
      throw const PassAuthFailure('invalid_credentials');
    _showPasskeyStage(ReaderPasskeyStage.requesting);
    final grant = await _auth.authorizeDevice();
    if (!_current(operation)) return;
    final challenge = await _auth.beginDevicePasskey(grant, identifier: login);
    if (!_current(operation)) return;
    _showPasskeyStage(ReaderPasskeyStage.choosing);
    _credentialPrompt = true;
    late final Map<String, dynamic> assertion;
    try {
      assertion = await _credentials.assertion(
        challenge.publicKey,
        immediatelyAvailable: immediatelyAvailable,
      );
    } finally {
      if (_current(operation)) _credentialPrompt = false;
    }
    if (!_current(operation)) return;
    final offered = challenge.publicKey['allowCredentials'];
    final namedCredentials =
        login?.isNotEmpty == true && offered is List && offered.isNotEmpty
        ? offered
        : null;
    if (namedCredentials != null) {
      final selected = _canonicalCredentialId(assertion['rawId']);
      if (selected == null ||
          !namedCredentials.any(
            (option) =>
                option is Map &&
                option['type'] == 'public-key' &&
                _canonicalCredentialId(option['id']) == selected,
          )) {
        throw const ReaderCredentialException(
          ReaderCredentialIssue.credentialMismatch,
        );
      }
    }
    final response = assertion['response'];
    if (response is! Map) {
      throw const ReaderCredentialException(ReaderCredentialIssue.emptyAssertion);
    }
    final userHandle = response['userHandle'];
    final handleMissing = userHandle == null || userHandle == '';
    if ((handleMissing && namedCredentials == null) ||
        (!handleMissing &&
            (userHandle is! String || !_deviceUserHandle.hasMatch(userHandle)))) {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidUserHandle,
      );
    }
    _showPasskeyStage(ReaderPasskeyStage.confirming);
    await _auth.approveDeviceWithPasskey(grant, challenge, assertion);
    if (!_current(operation)) return;
    _showPasskeyStage(ReaderPasskeyStage.waitingForToken);
    await _waitForApproval(grant, operation);
  }, quietlyIfNoCredential: immediatelyAvailable);

  static String? _canonicalCredentialId(Object? value) {
    if (value is! String ||
        value.length > 4096 ||
        !_base64UrlCredential.hasMatch(value)) {
      return null;
    }
    try {
      return base64UrlEncode(base64Url.decode(base64Url.normalize(value)));
    } on FormatException {
      return null;
    }
  }

  Future<void> signInWithPassword(
    String identifier,
    String password, {
    String? totp,
  }) => _runSignIn((operation) async {
    final login = identifier.trim();
    final secondFactor = totp?.trim();
    if (login.isEmpty ||
        login.length > 320 ||
        password.isEmpty ||
        password.length > 4096 ||
        (secondFactor?.length ?? 0) > 128) {
      throw const PassAuthFailure('invalid_credentials');
    }
    final saved = _passwordGrant;
    final grant = saved != null && DateTime.now().isBefore(saved.expiresAt)
        ? saved
        : await _auth.authorizeDevice();
    if (!_current(operation)) return;
    _passwordGrant = grant;
    await _auth.approveDeviceWithPassword(
      grant,
      identifier: login,
      password: password,
      totp: secondFactor,
    );
    if (!_current(operation)) return;
    _needsTotp = false;
    _passwordGrant = null;
    await _waitForApproval(grant, operation);
  });

  Future<void> _runSignIn(
    Future<void> Function(int) run, {
    bool quietlyIfNoCredential = false,
  }) async {
    if (_busy || isAuthenticated || _disposed) return;
    final operation = ++_operation;
    _error = null;
    _busy = true;
    _changed();
    try {
      await run(operation);
    } on Exception catch (error) {
      if (_current(operation)) {
        if (error is PassAuthFailure) {
          if (error.code == 'native_auth_unavailable')
            _nativeAuthUnavailable = true;
          if (error.code == 'totp_required') _needsTotp = true;
          if (const {'expired_token', 'invalid_grant'}.contains(error.code))
            _passwordGrant = null;
        }
        _error = switch (error) {
          PassAuthFailure(code: 'invalid_client') =>
            'OxwaldIBook ещё не зарегистрирован в OxwaldPass',
          PassAuthFailure(code: 'native_auth_unavailable') =>
            'Для входа в приложении нужно обновление сервера OxwaldPass',
          PassAuthFailure(code: 'totp_required') =>
            'Введите код двухфакторной защиты',
          PassAuthFailure(code: 'invalid_credentials')
              when _passkeyStage != null =>
            'OxwaldPass не принял ключ. Проверьте логин или выберите другой ключ',
          PassAuthFailure(code: 'invalid_credentials' || 'invalid_totp') =>
            'Проверьте логин, пароль и код двухфакторной защиты',
          PassAuthFailure(code: 'rate_limited') =>
            'Слишком много попыток. Попробуйте позже',
          PassAuthFailure(code: 'access_denied') => 'Вход отклонён',
          PassAuthFailure(code: 'expired_token') =>
            'Код истёк. Запросите новый',
          ReaderCredentialException(issue: ReaderCredentialIssue.cancelled)
              when quietlyIfNoCredential =>
            null,
          ReaderCredentialException(issue: ReaderCredentialIssue.cancelled) =>
            'Выбор ключа отменён. Попробуйте ещё раз',
          ReaderCredentialException(issue: ReaderCredentialIssue.unavailable)
              when quietlyIfNoCredential =>
            null,
          ReaderCredentialException(issue: ReaderCredentialIssue.unavailable) =>
            'На устройстве нет доступного ключа OxwaldPass',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.notConfigured,
          ) =>
            'Android не подтвердил связь приложения с OxwaldPass. Войдите с паролем или через OxwaldPass',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.emptyAssertion,
          ) =>
            'Android не вернул полный ответ ключа. Попробуйте выбрать ключ ещё раз',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.invalidUserHandle,
          ) =>
            'Ключ не вернул идентификатор аккаунта OxwaldPass. Выберите другой ключ или войдите с паролем',
          ReaderCredentialException(issue: ReaderCredentialIssue.credentialMismatch) =>
            'Выбранный ключ не подходит для указанного аккаунта. Проверьте логин или войдите с паролем',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.notAuthenticated,
          ) =>
            'Android не завершил проверку для выбранного ключа. Подтвердите её на устройстве или войдите с паролем',
          ReaderCredentialException(issue: ReaderCredentialIssue.timedOut) =>
            'Время подтверждения ключа в Android истекло. Попробуйте снова или войдите с паролем',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.syncUnavailable,
          ) =>
            'Менеджеру ключей Android не удалось открыть сохранённый ключ. Выберите другой ключ или войдите с паролем',
          ReaderCredentialException(issue: ReaderCredentialIssue.domData) =>
            'Android вернул ошибку данных ключа. Выберите другой ключ или войдите с паролем',
          ReaderCredentialException(issue: ReaderCredentialIssue.domNotAllowed) =>
            'Android не разрешил подтвердить выбранный ключ. Проверьте блокировку устройства или войдите с паролем',
          ReaderCredentialException(issue: ReaderCredentialIssue.domInvalidState) =>
            'Выбранный ключ недоступен в текущем состоянии Android. Выберите другой ключ или войдите с паролем',
          ReaderCredentialException(
            issue: ReaderCredentialIssue.providerFailure || ReaderCredentialIssue.domUnknown,
          ) =>
            'Менеджер ключей Android не смог использовать выбранный ключ. Выберите другой ключ или войдите с паролем',
          _ => _passkeyStageError(),
        };
      }
    } finally {
      if (_current(operation)) {
        _grant = null;
        _passkeyStage = null;
        _busy = false;
        _changed();
      }
    }
  }

  void _showPasskeyStage(ReaderPasskeyStage stage) {
    _passkeyStage = stage;
    _changed();
  }

  String _passkeyStageError() => switch (_passkeyStage) {
    ReaderPasskeyStage.requesting =>
      'Не удалось начать проверку ключа в OxwaldPass',
    ReaderPasskeyStage.choosing => 'Android не подтвердил выбранный ключ',
    ReaderPasskeyStage.confirming => 'Не удалось подтвердить ключ в OxwaldPass',
    ReaderPasskeyStage.waitingForToken =>
      'OxwaldPass не завершил выдачу сеанса',
    ReaderPasskeyStage.openingSession =>
      'Не удалось открыть сеанс после подтверждения ключа',
    null => 'Не удалось войти в OxwaldPass',
  };

  Future<void> _waitForApproval(ReaderDeviceGrant grant, int operation) async {
    var interval = grant.interval;
    while (DateTime.now().isBefore(grant.expiresAt)) {
      await Future<void>.delayed(interval);
      if (!_current(operation)) return;
      try {
        final response = await _auth.poll(grant.code);
        if (!_current(operation)) return;
        if (_passkeyStage != null) {
          _showPasskeyStage(ReaderPasskeyStage.openingSession);
        }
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

  void cancelSignIn() {
    _operation++;
    _passkeyStage = null;
    _grant = null;
    _passwordGrant = null;
    _needsTotp = false;
    _busy = false;
    if (_credentialPrompt) {
      _credentialPrompt = false;
      unawaited(_credentials.cancel());
    }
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
    _suppressAutomaticCredential = false;
    _nativeAuthUnavailable = false;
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

  Future<void> _clear(int operation, {bool explicitSignOut = false}) async {
    if (!_current(operation)) return;
    _passportExpiry?.cancel();
    _session = null;
    _principal = null;
    _online = false;
    _changed();
    try {
      await _writeSession(operation, null, explicitSignOut: explicitSignOut);
    } on Exception {
      if (_current(operation)) {
        _error = 'Не удалось очистить сохранённый вход на устройстве';
        _changed();
      }
    }
  }

  Future<void> _writeSession(
    int operation,
    _StoredSession? session, {
    bool explicitSignOut = false,
  }) {
    final write = _sessionWrites.then((_) async {
      if (session == null) {
        try {
          await _storage.delete(_sessionKey);
        } finally {
          if (explicitSignOut) await _storage.write(_signedOutKey, '1');
        }
      } else if (_current(operation)) {
        await _storage.write(_sessionKey, session.encode());
        if (_suppressAutomaticCredential && _current(operation)) {
          await _storage.delete(_signedOutKey);
        }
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
    _suppressAutomaticCredential = true;
    await _clear(operation, explicitSignOut: true);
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
      packageName == _passBrokerPackage &&
      (await _channel.invokeMethod<bool>('hasBroker') ?? false);

  @override
  Future<String?> getPackageSigningCertSha256(String packageName) =>
      packageName == _passBrokerPackage
          ? _channel.invokeMethod<String>('brokerCertificate')
          : Future.value();

  @override
  Future<AndroidSsoResult?> launchSsoIntent(AndroidSsoRequest request) async {
    if (request.packageName != _passBrokerPackage ||
        request.action != _passBrokerAction) return null;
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
