import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

const _readerChannel = MethodChannel('ru.oxwald.oxwaldibook/reader');

enum ReaderCredentialIssue {
  cancelled,
  unavailable,
  notConfigured,
  invalidRequest,
  emptyAssertion,
  invalidUserHandle,
  credentialMismatch,
  notAuthenticated,
  timedOut,
  syncUnavailable,
  domData,
  domNotAllowed,
  domInvalidState,
  domUnknown,
  providerFailure,
}

final class ReaderCredentialException implements Exception {
  const ReaderCredentialException(this.issue);

  final ReaderCredentialIssue issue;
}

class ReaderCredentials {
  ReaderCredentials({
    required String relyingPartyId,
    MethodChannel channel = _readerChannel,
  }) : _relyingPartyId = relyingPartyId,
       _channel = channel;

  final String _relyingPartyId;
  final MethodChannel _channel;
  static final _base64Url = RegExp(r'^[A-Za-z0-9_-]+={0,2}$');

  bool get supported => Platform.isAndroid;

  Future<Map<String, dynamic>> assertion(
    Map<String, dynamic> publicKey, {
    required bool immediatelyAvailable,
  }) async {
    final challenge = publicKey['challenge'];
    if (_relyingPartyId.isEmpty ||
        publicKey['rpId'] != _relyingPartyId ||
        publicKey['userVerification'] != 'required' ||
        challenge is! String ||
        challenge.length > 4096 ||
        !_base64Url.hasMatch(challenge)) {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    }
    final String? encoded;
    try {
      base64Url.decode(base64Url.normalize(challenge));
      encoded = await _channel.invokeMethod<String>('authenticatePasskey', {
        'options': jsonEncode(publicKey),
        'immediate': immediatelyAvailable,
      });
    } on PlatformException catch (error) {
      throw ReaderCredentialException(switch (error.code) {
        'cancelled' => ReaderCredentialIssue.cancelled,
        'unavailable' => ReaderCredentialIssue.unavailable,
        'dom_security' => ReaderCredentialIssue.notConfigured,
        'invalid_request' => ReaderCredentialIssue.invalidRequest,
        'empty_assertion' => ReaderCredentialIssue.emptyAssertion,
        'not_authenticated' => ReaderCredentialIssue.notAuthenticated,
        'dom_timeout' => ReaderCredentialIssue.timedOut,
        'sync_unavailable' => ReaderCredentialIssue.syncUnavailable,
        'dom_data' => ReaderCredentialIssue.domData,
        'dom_not_allowed' => ReaderCredentialIssue.domNotAllowed,
        'dom_invalid_state' => ReaderCredentialIssue.domInvalidState,
        'dom_unknown' => ReaderCredentialIssue.domUnknown,
        _ => ReaderCredentialIssue.providerFailure,
      });
    } on MissingPluginException {
      throw const ReaderCredentialException(ReaderCredentialIssue.unavailable);
    } on FormatException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    }
    try {
      final result = encoded == null ? null : jsonDecode(encoded);
      if (result is! Map<String, dynamic> ||
          result['type'] != 'public-key' ||
          !_present(result['id']) ||
          !_present(result['rawId'])) {
        throw const ReaderCredentialException(
          ReaderCredentialIssue.emptyAssertion,
        );
      }
      final response = result['response'];
      if (response is! Map<String, dynamic> ||
          !_present(response['clientDataJSON']) ||
          !_present(response['authenticatorData']) ||
          !_present(response['signature'])) {
        throw const ReaderCredentialException(
          ReaderCredentialIssue.emptyAssertion,
        );
      }
      final handle = response['userHandle'];
      if (handle == null || handle == '') response.remove('userHandle');
      return result;
    } on FormatException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.emptyAssertion,
      );
    }
  }

  static bool _present(Object? field) => field is String && field.isNotEmpty;

  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelPasskey');
    } on MissingPluginException {
      // The associated Android activity may already have closed.
    }
  }
}
