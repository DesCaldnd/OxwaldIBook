import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';
import 'package:oxwaldibook/ecosystem/reader_update.dart';

import '../tools/release.dart';

void main() {
  late Directory directory;
  late File apk;
  late List<int> publicKey;
  final seed = List.generate(32, (index) => index);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ibook-release-test-');
    apk = File.fromUri(directory.uri.resolve(readerApkName));
    await apk.writeAsBytes([1, 2, 3]);
    publicKey = (await (await Ed25519().newKeyPairFromSeed(
      seed,
    )).extractPublicKey()).bytes;
  });

  tearDown(() => directory.delete(recursive: true));

  test(
    'signs the binary checksum and serializes the same release metadata',
    () async {
      await signRelease(directory, seed, publicKey);
      final metadata = await verifiedMetadata(
        directory,
        publicKey,
        version: '1.2.0',
        buildNumber: 3,
        downloadUrl: Uri.parse(readerReleaseUrl('1.2.0')),
      );
      final digest = sha256.convert([1, 2, 3]);
      expect(metadata.appId, readerAppId);
      expect(metadata.buildNumber.toInt(), 3);
      expect(metadata.sha256, digest.toString());
      expect(await verifyReaderApk(apk, metadata, publicKey), isTrue);
      metadata.downloadUrl = 'https://example.test/OxwaldIBook-android.apk';
      expect(await verifyReaderApk(apk, metadata, publicKey), isFalse);
      expect(
        await Ed25519().verify(
          digest.bytes,
          signature: Signature(
            metadata.signatureEd25519,
            publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
          ),
        ),
        isTrue,
      );
    },
  );

  test('rejects a tampered APK and a signature for the wrong key', () async {
    await expectLater(
      signRelease(directory, seed, List.filled(32, 0)),
      throwsFormatException,
    );
    await signRelease(directory, seed, publicKey);
    await expectLater(
      verifyRelease(directory, List.filled(32, 0)),
      throwsFormatException,
    );
    await apk.writeAsBytes([1, 2, 4]);
    await expectLater(
      verifyRelease(directory, publicKey),
      throwsFormatException,
    );
  });
}
