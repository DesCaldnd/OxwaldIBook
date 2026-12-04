import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
}
