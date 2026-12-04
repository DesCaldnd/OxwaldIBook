import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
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
        version: '1.2.1',
        buildNumber: 4,
        downloadUrl: Uri.parse(readerReleaseUrl('1.2.1')),
      );
      final digest = sha256.convert([1, 2, 3]);
      expect(metadata.appId, readerAppId);
      expect(metadata.buildNumber.toInt(), 4);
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

  group('OxwaldPass AppsService release delivery', () {
    late _ReleaseService service;
    late AppsServiceClient client;
    late AppRelease release;

    setUp(() async {
      service = _ReleaseService();
      final server = Server.create(services: [service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      addTearDown(server.shutdown);
      final channel = ClientChannel(
        '127.0.0.1',
        port: server.port!,
        options: const ChannelOptions(
          credentials: ChannelCredentials.insecure(),
        ),
      );
      addTearDown(channel.shutdown);
      client = AppsServiceClient(channel);
      await signRelease(directory, seed, publicKey);
      release = await verifiedMetadata(
        directory,
        publicKey,
        version: '1.2.1',
        buildNumber: 4,
        downloadUrl: Uri.parse(readerReleaseUrl('1.2.1')),
      );
    });

    test('registers fresh metadata and reads it as an older install', () async {
      expect(await checkPublishAccess(client, release), isFalse);
      await publishRelease(client, release);
      expect(await checkPublishAccess(client, release), isTrue);
      expect(service.requestedBuilds, [3, 3, 3]);
      expect(service.published, release);
      expect(await verifyReaderApk(apk, service.published!, publicKey), isTrue);
    });

    test(
      'accepts a concurrent registration only when metadata matches',
      () async {
        service.published = release;
        await publishRelease(client, release);
        service.published = AppRelease.fromBuffer(release.writeToBuffer())
          ..buildNumber = Int64(5);
        await expectLater(
          publishRelease(client, release),
          throwsFormatException,
        );
        await expectLater(
          checkPublishAccess(client, release),
          throwsFormatException,
        );
      },
    );

    test('rejects a missing Android registration before publishing', () async {
      service.manifest.androidPackage = '';
      await expectLater(
        checkPublishAccess(client, release),
        throwsFormatException,
      );
      expect(service.requestedBuilds, isEmpty);
      expect(service.published, isNull);
    });
  });
}

class _ReleaseService extends AppsServiceBase {
  final manifest = AppManifest(
    appId: readerAppId,
    tier: AppTier.APP_TIER_ECOSYSTEM,
    platforms: [DevicePlatform.DEVICE_PLATFORM_ANDROID],
    androidPackage: readerAndroidPackage,
  );
  final requestedBuilds = <int>[];
  AppRelease? published;

  @override
  Future<ListAppsResponse> listApps(
    ServiceCall call,
    ListAppsRequest request,
  ) async => throw const GrpcError.unimplemented();

  @override
  Future<GetAppManifestResponse> getAppManifest(
    ServiceCall call,
    GetAppManifestRequest request,
  ) async => GetAppManifestResponse(manifest: manifest);

  @override
  Future<CheckUpdatesResponse> checkUpdates(
    ServiceCall call,
    CheckUpdatesRequest request,
  ) async {
    final installed = request.installed.single;
    expect(installed.appId, readerAppId);
    expect(installed.platform, DevicePlatform.DEVICE_PLATFORM_ANDROID);
    requestedBuilds.add(installed.currentBuildNumber.toInt());
    final update = published;
    return CheckUpdatesResponse(
      availableUpdates: [
        if (update != null && update.buildNumber > installed.currentBuildNumber)
          update,
      ],
    );
  }

  @override
  Future<PublishReleaseResponse> publishRelease(
    ServiceCall call,
    PublishReleaseRequest request,
  ) async {
    if (published != null) throw const GrpcError.alreadyExists();
    published = request.release;
    return PublishReleaseResponse(release: published);
  }
}
