import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter/services.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:path_provider/path_provider.dart';

import 'reader_identity.dart';

const _releasePublicKey = String.fromEnvironment('OXWALD_RELEASE_PUBLIC_KEY');
const _readerChannel = MethodChannel('ru.oxwald.oxwaldibook/reader');
const _maxApkBytes = 256 * 1024 * 1024;
const _networkTimeout = Duration(seconds: 30);
const _android = DevicePlatform.DEVICE_PLATFORM_ANDROID;

enum ReaderInstallResult { opened, permissionRequired }

final class ReaderUpdates {
  ReaderUpdates(ClientChannel channel, this._authenticatedOptions)
    : _service = AppsServiceClient(channel);

  final AppsServiceClient _service;
  final Future<CallOptions> Function() _authenticatedOptions;
  bool get available => Platform.isAndroid && _releasePublicKey.isNotEmpty;

  Future<AppRelease?> check() async {
    if (!available) return null;
    final currentBuild = await _readerChannel.invokeMethod<int>(
      'readerBuildNumber',
    );
    if (currentBuild == null) return null;
    final response = await _service.checkUpdates(
      CheckUpdatesRequest(
        installed: [
          InstalledAppVersion(
            appId: readerAppId,
            platform: _android,
            currentBuildNumber: Int64(currentBuild),
          ),
        ],
      ),
      options: await _authenticatedOptions(),
    );
    return response.availableUpdates
        .where(
          (release) =>
              release.buildNumber > Int64(currentBuild) &&
              trustedReaderDownload(release) != null,
        )
        .firstOrNull;
  }

  Future<ReaderInstallResult> install(AppRelease release) async {
    final uri = trustedReaderDownload(release);
    if (uri == null) throw const FormatException('Invalid update metadata');
    final publicKey = base64Decode(_releasePublicKey);
    final cache = await getTemporaryDirectory();
    final updates = Directory.fromUri(cache.uri.resolve('updates/'));
    await updates.create(recursive: true);
    final apk = File.fromUri(updates.uri.resolve(readerApkName));
    if (!await apk.exists() ||
        !await verifyReaderApk(apk, release, publicKey)) {
      final work = await updates.createTemp('download-');
      try {
        final partial = File.fromUri(work.uri.resolve(readerApkName));
        await _download(uri, partial);
        if (!await verifyReaderApk(partial, release, publicKey)) {
          throw const FormatException(
            'Update failed checksum or signature verification',
          );
        }
        await partial.rename(apk.path);
      } finally {
        await work.delete(recursive: true);
      }
    }
    final launched = await _readerChannel.invokeMethod<bool>(
      'installReaderUpdate',
      release.buildNumber.toInt(),
    );
    return launched == true
        ? ReaderInstallResult.opened
        : ReaderInstallResult.permissionRequired;
  }
}

Uri? trustedReaderDownload(AppRelease release) {
  if (release.appId != readerAppId ||
      release.platform != _android ||
      release.buildNumber <= Int64.ZERO ||
      release.buildNumber > Int64(2100000000) ||
      !validReaderReleaseVersion(release.version) ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(release.sha256) ||
      release.signatureEd25519.length != 64) {
    return null;
  }
  final expected = readerReleaseUrl(release.version);
  return release.downloadUrl == expected ? Uri.parse(expected) : null;
}

Future<bool> verifyReaderApk(
  File apk,
  AppRelease release,
  List<int> publicKey,
) async {
  if (trustedReaderDownload(release) == null ||
      publicKey.length != 32 ||
      await apk.length() > _maxApkBytes) {
    return false;
  }
  final digest = await sha256.bind(apk.openRead()).first;
  return digest.toString() == release.sha256 &&
      await Ed25519().verify(
        digest.bytes,
        signature: Signature(
          release.signatureEd25519,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );
}

Future<void> _download(Uri source, File file) async {
  final http = HttpClient()..connectionTimeout = _networkTimeout;
  final allowedHosts = {
    'github.com',
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
  };
  try {
    var uri = source;
    for (var hop = 0; hop < 6; hop++) {
      if (uri.scheme != 'https' ||
          !allowedHosts.contains(uri.host) ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443) {
        throw const FormatException('Invalid update download origin');
      }
      final request = await http.getUrl(uri).timeout(_networkTimeout);
      request.followRedirects = false;
      final response = await request.close().timeout(_networkTimeout);
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        await response.timeout(_networkTimeout).drain<void>();
        uri = uri.resolve(location);
        continue;
      }
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength > _maxApkBytes) {
        throw const FormatException('Update download unavailable');
      }
      var received = 0;
      final output = file.openWrite();
      try {
        await output.addStream(
          response.timeout(_networkTimeout).map((chunk) {
            received += chunk.length;
            if (received > _maxApkBytes)
              throw const FormatException('Update is too large');
            return chunk;
          }),
        );
      } finally {
        await output.close();
      }
      return;
    }
    throw const FormatException('Too many update redirects');
  } finally {
    http.close(force: true);
  }
}
