import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';

const signatureName = '$readerApkName.sig';
typedef ReleaseSignatureVerifier = Future<void> Function(
  File apk,
  File signature,
);

Future<void> main(List<String> args) async {
  try {
    if (args.length == 2 && args[0] == 'verify') {
      await verifyRelease(Directory(args[1]));
    } else if ((args.length == 5 ||
            (args.length == 6 && args[5] == '--token-stdin')) &&
        (args[0] == 'preflight' || args[0] == 'publish')) {
      final release = await verifiedMetadata(
        Directory(args[1]),
        version: args[2],
        buildNumber: int.parse(args[3]),
        downloadUrl: Uri.parse(args[4]),
      );
      final token = args.length == 6
          ? stdin.readLineSync()
          : _requiredVariable('OXWALD_PASS_RELEASE_TOKEN');
      if (token == null || token.isEmpty) {
        throw const FormatException('Pass release token is missing.');
      }
      await _useAppsService(token, (service) async {
        final registered = await checkPublishAccess(service, release);
        if (args[0] == 'publish' && !registered) {
          await publishRelease(service, release);
        }
      });
    } else {
      throw const FormatException(
        'Use release.dart verify <directory> or '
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

Future<Digest> verifyRelease(
  Directory directory, {
  ReleaseSignatureVerifier signatureVerifier = verifyReleaseSignature,
}) async {
  final digest = await _apkDigest(directory);
  final expectedLine = await _asset(directory, 'SHA256SUMS').readAsString();
  if (_checksumLine(digest) != expectedLine) {
    throw const FormatException('Release checksum does not match the APK.');
  }
  await signatureVerifier(
    _asset(directory, readerApkName),
    _asset(directory, signatureName),
  );
  return digest;
}

Future<void> verifyReleaseSignature(File apk, File signature) async {
  if (!await signature.exists() || await signature.length() != 512) {
    throw const FormatException('Expected a 512-byte RSA release signature.');
  }
  final javaName = Platform.isWindows ? 'java.exe' : 'java';
  final javaHome = Platform.environment['JAVA_HOME'];
  final executable = javaHome == null
      ? javaName
      : File.fromUri(Directory(javaHome).uri.resolve('bin/$javaName')).path;
  final result = await Process.run(executable, [
    'tools/AndroidReleaseSignature.java',
    'verify',
    apk.path,
    signature.path,
  ]);
  if (result.exitCode != 0) {
    throw const FormatException(
      'RSA release signature does not match the APK.',
    );
  }
}

Future<AppRelease> verifiedMetadata(
  Directory directory, {
  required String version,
  required int buildNumber,
  required Uri downloadUrl,
  ReleaseSignatureVerifier signatureVerifier = verifyReleaseSignature,
}) async {
  if (!validReaderReleaseVersion(version) ||
      buildNumber <= 3 ||
      buildNumber > 2100000000 ||
      downloadUrl.toString() != readerReleaseUrl(version)) {
    throw const FormatException(
      'Invalid Android release version or download URL.',
    );
  }
  final digest = await verifyRelease(
    directory,
    signatureVerifier: signatureVerifier,
  );
  return AppRelease(
    appId: readerAppId,
    platform: DevicePlatform.DEVICE_PLATFORM_ANDROID,
    version: version,
    buildNumber: Int64(buildNumber),
    downloadUrl: downloadUrl.toString(),
    sha256: digest.toString(),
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
