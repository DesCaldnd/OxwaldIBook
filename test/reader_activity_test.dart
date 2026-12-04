import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ecosystem/reader_activity.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';
import 'package:oxwaldibook/ecosystem/reader_pulse.dart';

void main() {
  test(
    'catalog manifest uses the live API formats, actions and metric keys',
    () {
      final catalog = AppManifest()
        ..mergeFromProto3Json(
          jsonDecode(File('ecosystem/app-manifest.json').readAsStringSync()),
        );
      expect(catalog.appId, readerAppId);
      expect(catalog.tier, AppTier.APP_TIER_ECOSYSTEM);
      expect(catalog.uriScheme, readerUriScheme);
      expect(catalog.platforms, [DevicePlatform.DEVICE_PLATFORM_ANDROID]);
      expect(catalog.androidPackage, 'ru.oxwald.oxwaldibook');
      expect(catalog.fileHandlers.single.extensions, [
        '.oxibook',
        '.epub',
        '.fb2',
      ]);
      expect(catalog.fileHandlers.single.actionId, 'ibook.import_book');
      expect(catalog.supportedActions.single.actionId, 'ibook.import_book');
      expect(
        catalog.pulseViewSpec.primaryMetrics.map((metric) => metric.metricKey),
        [readingSeconds, pagesRead, booksFinished],
      );
    },
  );

  test('Continue card links to the same book revision and run', () {
    final book = BookCodec.readBook(
      File('assets/station.oxibook').readAsBytesSync(),
    );
    final run = ReadingRun.start(book, 'Test');
    final card = readingActivityCard(run, run.anchor, 'device-test');
    expect(card.title, book.title);
    expect(card.appId, readerAppId);
    expect(card.progress, inInclusiveRange(0, 1));
    final link = Uri.parse(card.deepLink);
    expect(parseReaderResumeLink(link), (
      bookId: book.id,
      revision: book.revision,
      runId: run.id,
    ));
    expect(parseReaderResumeLink(link.replace(scheme: 'https')), isNull);
    expect(
      parseReaderResumeLink(link.replace(query: '${link.query}&run=second')),
      isNull,
    );
  });

  test('Continue accepts the full OxwaldIBook identifier format', () {
    final link = Uri.parse(
      'oxwald-ibook://open/book/_chapter-1?revision=_draft.2&run=_saved_run',
    );
    expect(parseReaderResumeLink(link), (
      bookId: '_chapter-1',
      revision: '_draft.2',
      runId: '_saved_run',
    ));
    expect(
      parseReaderResumeLink(link.replace(pathSegments: ['book', 'a' * 97])),
      isNull,
    );
    expect(
      parseReaderResumeLink(link.replace(pathSegments: ['book', '-invalid'])),
      isNull,
    );
  });

  test('hiding a book clears only its Continue card on this device', () async {
    final book = BookCodec.readBook(
      File('assets/station.oxibook').readAsBytesSync(),
    );
    final run = ReadingRun.start(book, 'Test');
    final current = readingActivityCard(run, run.anchor, 'current-device');
    final other = readingActivityCard(run, run.anchor, 'other-device');
    final service = _ActivityCards([current, other]);
    final server = Server.create(services: [service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    addTearDown(server.shutdown);
    final channel = ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    addTearDown(channel.shutdown);
    final activity = ReaderActivity(channel, () async => CallOptions());

    await activity.clearHidden('current-device', {(book.id, 'other-revision')});
    expect(service.active, [current, other]);
    await activity.clearHidden('current-device', {(book.id, book.revision)});
    expect(service.active, [other]);
  });
}

class _ActivityCards extends ActivityServiceBase {
  _ActivityCards(this.active);

  final List<ActivityCard> active;

  @override
  Future<UpsertActivityCardResponse> upsertActivityCard(
    ServiceCall call,
    UpsertActivityCardRequest request,
  ) async => throw const GrpcError.unimplemented();

  @override
  Future<ListActiveCardsResponse> listActiveCards(
    ServiceCall call,
    ListActiveCardsRequest request,
  ) async => ListActiveCardsResponse(
    cards: active.where((card) => card.appId == request.appId),
  );

  @override
  Future<ClearActivityCardResponse> clearActivityCard(
    ServiceCall call,
    ClearActivityCardRequest request,
  ) async {
    final before = active.length;
    active.removeWhere(
      (card) => card.appId == request.appId && card.deviceId == request.cardId,
    );
    return ClearActivityCardResponse(cleared: active.length < before);
  }
}
