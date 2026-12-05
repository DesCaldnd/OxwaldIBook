import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxwald_intents/oxwald_intents.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwaldibook/domain/reader_import.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';
import 'package:oxwaldibook/ecosystem/reader_pulse.dart';
import 'package:xml/xml.dart';

void main() {
  test('Android credentials are associated with the canonical Pass site', () {
    const ns = 'http://schemas.android.com/apk/res/android';
    final manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final metadata = manifest.rootElement
        .getElement('application')!
        .findElements('meta-data')
        .singleWhere(
          (node) =>
              node.getAttribute('name', namespace: ns) == 'asset_statements',
        );
    expect(
      metadata.getAttribute('resource', namespace: ns),
      '@string/asset_statements',
    );

    final statement = XmlDocument.parse(
      File('android/app/src/main/res/values/asset_statements.xml')
          .readAsStringSync(),
    ).rootElement.findElements('string').single;
    expect(statement.getAttribute('name'), 'asset_statements');
    expect(statement.getAttribute('translatable'), 'false');
    expect(jsonDecode(statement.innerText.replaceAll(r'\"', '"')), [
      {
        'relation': ['delegate_permission/common.get_login_creds'],
        'target': {'namespace': 'web', 'site': 'https://oxwald.ru'},
      },
    ]);
  });

  test(
    'Pass catalog manifest, Android filters, SDK action and Pulse keys agree',
    () {
      final catalog = AppManifest()
        ..mergeFromProto3Json(
          jsonDecode(File('ecosystem/app-manifest.json').readAsStringSync()),
        );
      expect(catalog.appId, readerAppId);
      expect(catalog.tier, AppTier.APP_TIER_ECOSYSTEM);
      expect(catalog.platforms, [DevicePlatform.DEVICE_PLATFORM_ANDROID]);
      expect(catalog.uriScheme, readerUriScheme);
      expect(catalog.androidPackage, 'ru.oxwald.oxwaldibook');
      final manifest = XmlDocument.parse(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      );
      const ns = 'http://schemas.android.com/apk/res/android';
      final filters = manifest.findAllElements('intent-filter').toList();
      final view = filters.where(
        (element) => element
            .findElements('action')
            .any(
              (action) =>
                  action.getAttribute('name', namespace: ns) ==
                  'android.intent.action.VIEW',
            ),
      );
      final mime = {
        for (final filter in view)
          for (final data in filter.findElements('data'))
            data.getAttribute('mimeType', namespace: ns),
      };
      final supported = catalog.fileHandlers.single;
      expect(mime, containsAll(supported.mimeTypes));
      expect(supported.extensions, ['.oxibook', '.epub', '.fb2']);
      const matcher = FileHandlerMatcher();
      for (final extension in ['.oxibook', '.epub', '.fb2']) {
        final result = matcher.matchManifest(
          catalog,
          'book$extension',
          mimeType: 'application/octet-stream',
          isInstalled: true,
        );
        expect(result?.handler.actionId, 'ibook.import_book');
      }

      final action = catalog.supportedActions.single;
      final schema = jsonDecode(action.payloadSchemaJson) as Map;
      final pattern = RegExp(
        (schema['properties'] as Map)['uri']['pattern'] as String,
      );
      const uri = 'content://reader.test/books/test';
      expect(pattern.hasMatch(uri), isTrue);
      expect(pattern.hasMatch('content:///books/test'), isFalse);
      expect(pattern.hasMatch('https://reader.test/books/test'), isFalse);
      expect((schema['properties'] as Map)['uri']['maxLength'], 2048);
      final link = Uri(
        scheme: catalog.uriScheme,
        host: 'action',
        pathSegments: [action.actionId],
        queryParameters: {
          'payload': base64UrlEncode(utf8.encode(jsonEncode({'uri': uri}))),
        },
      );
      expect(importBookContentUri(parseImportBookLink(link)).toString(), uri);
      expect(
        view
            .expand((filter) => filter.findElements('data'))
            .any(
              (data) =>
                  data.getAttribute('scheme', namespace: ns) == link.scheme &&
                  data.getAttribute('host', namespace: ns) == link.host &&
                  data.getAttribute('path', namespace: ns) == link.path,
            ),
        isTrue,
      );
      expect(
        view
            .expand((filter) => filter.findElements('data'))
            .any(
              (data) =>
                  data.getAttribute('scheme', namespace: ns) ==
                      catalog.uriScheme &&
                  data.getAttribute('host', namespace: ns) == 'open' &&
                  data.getAttribute('pathPrefix', namespace: ns) == '/book/',
            ),
        isTrue,
      );
      expect(
        catalog.pulseViewSpec.primaryMetrics.map((metric) => metric.metricKey),
        [readingSeconds, pagesRead, booksFinished],
      );
    },
  );
}
