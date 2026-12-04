import 'dart:io';

import 'package:flutter/services.dart';
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';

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
  providerFailure,
}

final class ReaderCredentialException implements Exception {
  const ReaderCredentialException(this.issue);

  final ReaderCredentialIssue issue;
}

class ReaderCredentials {
  ReaderCredentials({
    required String relyingPartyId,
    PasskeyAuthenticatorInterface? authenticator,
  }) : _relyingPartyId = relyingPartyId,
       _authenticator = authenticator ?? PasskeyAuthenticator();

  final String _relyingPartyId;
  final PasskeyAuthenticatorInterface _authenticator;

  bool get supported => Platform.isAndroid;

  Future<Map<String, dynamic>> assertion(
    Map<String, dynamic> publicKey, {
    required bool immediatelyAvailable,
  }) async {
    if (_relyingPartyId.isEmpty || publicKey['rpId'] != _relyingPartyId) {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    }
    late final AuthenticateRequestType request;
    try {
      request = AuthenticateRequestType.fromJson(
        publicKey,
        preferImmediatelyAvailableCredentials: immediatelyAvailable,
      );
    } on TypeError {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    } on FormatException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    }
    if (request.challenge.isEmpty) {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.invalidRequest,
      );
    }
    try {
      final result = await _authenticator.authenticate(request);
      if ([
        result.id,
        result.rawId,
        result.clientDataJSON,
        result.authenticatorData,
        result.signature,
      ].any((value) => value.isEmpty)) {
        throw const ReaderCredentialException(
          ReaderCredentialIssue.emptyAssertion,
        );
      }
      final json = result.toJson();
      // Android's JSONObject.optString may represent a JSON null as "null".
      if (result.userHandle.isEmpty || result.userHandle == 'null') {
        (json['response'] as Map<String, dynamic>).remove('userHandle');
      }
      return json;
    } on CredentialNotAuthenticatedException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.notAuthenticated,
      );
    } on PasskeyAuthCancelledException {
      throw const ReaderCredentialException(ReaderCredentialIssue.cancelled);
    } on NoCredentialsAvailableException {
      throw const ReaderCredentialException(ReaderCredentialIssue.unavailable);
    } on DeviceNotSupportedException {
      throw const ReaderCredentialException(ReaderCredentialIssue.unavailable);
    } on PasskeyUnsupportedException {
      throw const ReaderCredentialException(ReaderCredentialIssue.unavailable);
    } on DomainNotAssociatedException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.notConfigured,
      );
    } on TimeoutException {
      throw const ReaderCredentialException(ReaderCredentialIssue.timedOut);
    } on SyncAccountNotAvailableException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.syncUnavailable,
      );
    } on UnhandledAuthenticatorException {
      throw const ReaderCredentialException(
        ReaderCredentialIssue.providerFailure,
      );
    } on PlatformException catch (error) {
      if (error.code == 'android-sync-account-not-available') {
        throw const ReaderCredentialException(
          ReaderCredentialIssue.syncUnavailable,
        );
      }
      rethrow;
    }
  }

  Future<void> cancel() async {
    if (_authenticator case final PasskeyAuthenticator authenticator) {
      await authenticator.cancelCurrentAuthenticatorOperation();
    }
  }
}
