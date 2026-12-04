import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';

const signatureName = '$readerApkName.sig';

Future<void> main(List<String> args) async {
  try {
    if (args.length == 2 && (args[0] == 'sign' || args[0] == 'verify')) {
      final directory = Directory(args[1]);
      if (args[0] == 'sign') {
        await signRelease(
          directory,
          _keyFromEnvironment('OXWALD_RELEASE_SIGNING_SEED'),
          _keyFromEnvironment('OXWALD_RELEASE_PUBLIC_KEY'),
        );
      } else {
        await verifyRelease(
          directory,
          _keyFromEnvironment('OXWALD_RELEASE_PUBLIC_KEY'),
        );
      }
    } else if (args.length == 5 &&
        (args[0] == 'preflight' || args[0] == 'publish')) {
      final release = await verifiedMetadata(
        Directory(args[1]),
        _keyFromEnvironment('OXWALD_RELEASE_PUBLIC_KEY'),
        version: args[2],
        buildNumber: int.parse(args[3]),
        downloadUrl: Uri.parse(args[4]),
      );
      await _useAppsService(_requiredVariable('OXWALD_PASS_RELEASE_TOKEN'), (
        service,
      ) async {
        final registered = await checkPublishAccess(service, release);
        if (args[0] == 'publish' && !registered) {
          await publishRelease(service, release);
        }
      });
    } else {
      throw const FormatException(
        'Use release.dart sign|verify <directory> or '
        'preflight|publish <directory> <version> <build-number> <download-url>.',
      );
    }
  } on GrpcError catch (error) {
    stderr.writeln(
      'OxwaldPass rejected the release (gRPC status ${error.code}).',
    );
    exitCode = 1;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  }
}

Future<void> signRelease(
  Directory directory,
  List<int> seed,
  List<int> publicKey,
) async {
  final algorithm = Ed25519();
  final keyPair = await algorithm.newKeyPairFromSeed(seed);
  final digest = await _apkDigest(directory);
  final signature = await algorithm.sign(digest.bytes, keyPair: keyPair);
  if (!await _verify(digest, signature.bytes, publicKey)) {
    throw const FormatException(
      'Release signing seed does not match the public key.',
    );
  }
  await _asset(directory, 'SHA256SUMS').writeAsString(_checksumLine(digest));
  await _asset(directory, signatureName).writeAsBytes(signature.bytes);
}

Future<(Digest, List<int>)> verifyRelease(
  Directory directory,
  List<int> publicKey,
) async {
  final digest = await _apkDigest(directory);
  final expectedLine = await _asset(directory, 'SHA256SUMS').readAsString();
  if (_checksumLine(digest) != expectedLine) {
    throw const FormatException('Release checksum does not match the APK.');
  }
  final signature = await _asset(directory, signatureName).readAsBytes();
  if (!await _verify(digest, signature, publicKey)) {
    throw const FormatException('Release signature does not match the APK.');
  }
  return (digest, signature);
}

Future<AppRelease> verifiedMetadata(
  Directory directory,
  List<int> publicKey, {
  required String version,
  required int buildNumber,
  required Uri downloadUrl,
}) async {
  if (!validReaderReleaseVersion(version) ||
      buildNumber <= 3 ||
      buildNumber > 2100000000 ||
      downloadUrl.toString() != readerReleaseUrl(version)) {
    throw const FormatException(
      'Invalid Android release version or download URL.',
    );
  }
  final (digest, signature) = await verifyRelease(directory, publicKey);
  return AppRelease(
    appId: readerAppId,
    platform: DevicePlatform.DEVICE_PLATFORM_ANDROID,
    version: version,
    buildNumber: Int64(buildNumber),
    downloadUrl: downloadUrl.toString(),
    sha256: digest.toString(),
    signatureEd25519: signature,
  );
}

Future<bool> checkPublishAccess(
  AppsServiceClient service,
  AppRelease release,
) async {
  final entry = await service.getAppManifest(
    GetAppManifestRequest(appId: readerAppId),
  );
  if (entry.manifest.appId != readerAppId ||
      entry.manifest.tier != AppTier.APP_TIER_ECOSYSTEM ||
      entry.manifest.androidPackage != readerAndroidPackage ||
      !entry.manifest.platforms.contains(release.platform)) {
    throw const FormatException(
      'Register the full OxwaldIBook ecosystem manifest before publishing.',
    );
  }
  final updates = await _discoverRelease(service, release);
  if (updates.isEmpty) return false;
  if (updates.length == 1 && _matches(updates.single, release)) return true;
  throw const FormatException(
    'OxwaldPass already offers a different APK at this build number or newer.',
  );
}

Future<void> publishRelease(
  AppsServiceClient service,
  AppRelease release,
) async {
  try {
    await service.publishRelease(PublishReleaseRequest(release: release));
  } on GrpcError catch (error) {
    if (error.code != StatusCode.alreadyExists) rethrow;
  }
  final updates = await _discoverRelease(service, release);
  if (updates.length != 1 || !_matches(updates.single, release)) {
    throw const FormatException(
      'OxwaldPass CheckUpdates did not return this exact Android release.',
    );
  }
}

Future<List<AppRelease>> _discoverRelease(
  AppsServiceClient service,
  AppRelease release,
) async {
  final result = await service.checkUpdates(
    CheckUpdatesRequest(
      installed: [
        InstalledAppVersion(
          appId: release.appId,
          platform: release.platform,
          currentBuildNumber: release.buildNumber - Int64.ONE,
        ),
      ],
    ),
  );
  return result.availableUpdates;
}

Future<void> _useAppsService(
  String token,
  Future<void> Function(AppsServiceClient) operation,
) async {
  final channel = ClientChannel(
    'oxwald.ru',
    port: 443,
    options: const ChannelOptions(credentials: ChannelCredentials.secure()),
  );
  try {
    final service = AppsServiceClient(
      channel,
      options: CallOptions(
        metadata: {'authorization': 'Bearer $token'},
        timeout: const Duration(seconds: 30),
      ),
    );
    await operation(service);
  } finally {
    await channel.shutdown();
  }
}

bool _matches(AppRelease first, AppRelease second) =>
    first.appId == second.appId &&
    first.platform == second.platform &&
    first.version == second.version &&
    first.buildNumber == second.buildNumber &&
    first.downloadUrl == second.downloadUrl &&
    first.sha256 == second.sha256 &&
    base64Encode(first.signatureEd25519) ==
        base64Encode(second.signatureEd25519);

Future<bool> _verify(Digest digest, List<int> signature, List<int> publicKey) =>
    signature.length == 64 && publicKey.length == 32
    ? Ed25519().verify(
        digest.bytes,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      )
    : Future.value(false);

File _asset(Directory directory, String name) =>
    File.fromUri(directory.uri.resolve(name));

Future<Digest> _apkDigest(Directory directory) =>
    sha256.bind(_asset(directory, readerApkName).openRead()).first;

String _checksumLine(Digest digest) => '$digest  $readerApkName\n';

String _requiredVariable(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) throw FormatException('Missing $name.');
  return value;
}

List<int> _keyFromEnvironment(String name) {
  try {
    final key = base64Decode(_requiredVariable(name));
    if (key.length == 32) return key;
  } on FormatException {
    // Error messages should identify the variable without printing its value.
  }
  throw FormatException('$name must contain 32 base64-encoded bytes.');
}
