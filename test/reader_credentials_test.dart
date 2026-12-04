import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/platform/reader_credentials.dart';
import 'package:passkeys/types.dart';

class _Authenticator implements PasskeyAuthenticatorInterface {
  AuthenticateRequestType? lastRequest;
  Exception? error;

  @override
  Future<AuthenticateResponseType> authenticate(
    AuthenticateRequestType request,
  ) async {
    lastRequest = request;
    if (error case final failure?) throw failure;
    return const AuthenticateResponseType(
      id: 'aWQ',
      rawId: 'aWQ',
      clientDataJSON: 'Y2xpZW50',
      authenticatorData: 'YXV0aA',
      signature: 'c2ln',
      userHandle: 'dXNlcg',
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
    'reports cancellation and missing saved credentials independently',
    () async {
      final authenticator = _Authenticator();
      final credentials = ReaderCredentials(
        relyingPartyId: 'oxwald.ru',
        authenticator: authenticator,
      );
      for (final (error, issue) in [
        (PasskeyAuthCancelledException(), ReaderCredentialIssue.cancelled),
        (NoCredentialsAvailableException(), ReaderCredentialIssue.unavailable),
        (
          DomainNotAssociatedException(null),
          ReaderCredentialIssue.notConfigured,
        ),
      ]) {
        authenticator.error = error;
        await expectLater(
          credentials.assertion(options, immediatelyAvailable: false),
          throwsA(
            isA<ReaderCredentialException>().having(
              (error) => error.issue,
              'issue',
              issue,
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
