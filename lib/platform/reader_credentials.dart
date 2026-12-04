import 'dart:io';

import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';

enum ReaderCredentialIssue {
  cancelled,
  unavailable,
  notConfigured,
  invalidRequest,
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
      return (await _authenticator.authenticate(request)).toJson();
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
    }
  }

  Future<void> cancel() async {
    if (_authenticator case final PasskeyAuthenticator authenticator) {
      await authenticator.cancelCurrentAuthenticatorOperation();
    }
  }
}
