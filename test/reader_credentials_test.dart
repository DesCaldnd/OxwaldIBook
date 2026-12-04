import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/platform/reader_credentials.dart';
import 'package:passkeys/types.dart';

class _Authenticator implements PasskeyAuthenticatorInterface {
  AuthenticateRequestType? lastRequest;
  Exception? error;
  String userHandle = 'dXNlcg';
  String signature = 'c2ln';

  @override
  Future<AuthenticateResponseType> authenticate(
    AuthenticateRequestType request,
  ) async {
    lastRequest = request;
    if (error case final failure?) throw failure;
    return AuthenticateResponseType(
      id: 'aWQ',
      rawId: 'aWQ',
      clientDataJSON: 'Y2xpZW50',
      authenticatorData: 'YXV0aA',
      signature: signature,
      userHandle: userHandle,
    );
  }

  @override
  Future<RegisterResponseType> register(RegisterRequestType request) =>
      throw UnsupportedError('registration');

  @override
  Future<void> signalUnknownCredential(
    SignalUnknownCredentialRequestType request,
  ) => throw UnsupportedError('signal');

  @override
  Future<void> signalAllAcceptedCredentials(
    SignalAllAcceptedCredentialsRequestType request,
  ) => throw UnsupportedError('signal');
}

void main() {
  const options = {
    'rpId': 'oxwald.ru',
    'challenge': 'dGVzdC1jaGFsbGVuZ2U',
    'userVerification': 'required',
  };

  test(
    'requests the immediately available chooser and returns standard assertion',
    () async {
      final authenticator = _Authenticator();
      final credentials = ReaderCredentials(
        relyingPartyId: 'oxwald.ru',
        authenticator: authenticator,
      );
      final result = await credentials.assertion(
        options,
        immediatelyAvailable: true,
      );
      final request = authenticator.lastRequest!;
      expect(request.preferImmediatelyAvailableCredentials, isTrue);
      expect(request.relyingPartyId, 'oxwald.ru');
      expect(request.allowCredentials, isNull);
      expect(result['type'], 'public-key');
      expect(result['response'], {
        'clientDataJSON': 'Y2xpZW50',
        'authenticatorData': 'YXV0aA',
        'signature': 'c2ln',
        'userHandle': 'dXNlcg',
      });
    },
  );

  test('omits Android null handles and rejects an empty assertion', () async {
    final authenticator = _Authenticator()..userHandle = 'null';
    final credentials = ReaderCredentials(
      relyingPartyId: 'oxwald.ru',
      authenticator: authenticator,
    );
    final assertion = await credentials.assertion(
      options,
      immediatelyAvailable: false,
    );
    expect(assertion['response'], isNot(contains('userHandle')));
    authenticator.signature = '';
    await expectLater(
      credentials.assertion(options, immediatelyAvailable: false),
      throwsA(
        isA<ReaderCredentialException>().having(
          (error) => error.issue,
          'issue',
          ReaderCredentialIssue.emptyAssertion,
        ),
      ),
    );
  });

  test('rejects a foreign relying party before invoking Android', () async {
    final authenticator = _Authenticator();
    final credentials = ReaderCredentials(
      relyingPartyId: 'oxwald.ru',
      authenticator: authenticator,
    );
    await expectLater(
      credentials.assertion({
        ...options,
        'rpId': 'other.invalid',
      }, immediatelyAvailable: false),
      throwsA(
        isA<ReaderCredentialException>().having(
          (error) => error.issue,
          'issue',
          ReaderCredentialIssue.invalidRequest,
        ),
      ),
    );
    expect(authenticator.lastRequest, isNull);
  });

  test(
    'reports cancellation and provider failures without raw platform errors',
    () async {
      final authenticator = _Authenticator();
      final credentials = ReaderCredentials(
        relyingPartyId: 'oxwald.ru',
        authenticator: authenticator,
      );
      for (final (error, issue) in [
        (PasskeyAuthCancelledException(), ReaderCredentialIssue.cancelled),
        (
          CredentialNotAuthenticatedException('private platform detail'),
          ReaderCredentialIssue.notAuthenticated,
        ),
        (NoCredentialsAvailableException(), ReaderCredentialIssue.unavailable),
        (
          DomainNotAssociatedException(null),
          ReaderCredentialIssue.notConfigured,
        ),
        (
          TimeoutException('private platform detail'),
          ReaderCredentialIssue.timedOut,
        ),
        (
          SyncAccountNotAvailableException(),
          ReaderCredentialIssue.syncUnavailable,
        ),
        (
          PlatformException(
            code: 'android-sync-account-not-available',
            message: 'private platform detail',
          ),
          ReaderCredentialIssue.syncUnavailable,
        ),
        (
          UnhandledAuthenticatorException(
            'android-unhandled: test',
            'private platform detail',
            null,
          ),
          ReaderCredentialIssue.providerFailure,
        ),
      ]) {
        authenticator.error = error;
        await expectLater(
          credentials.assertion(options, immediatelyAvailable: false),
          throwsA(
            isA<ReaderCredentialException>()
                .having((error) => error.issue, 'issue', issue)
                .having(
                  (error) => error.toString(),
                  'message',
                  isNot(contains('private platform detail')),
                ),
          ),
        );
      }
      expect(
        authenticator.lastRequest?.preferImmediatelyAvailableCredentials,
        isFalse,
      );
    },
  );
}
