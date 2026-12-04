import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/domain/reader_import.dart';
import 'package:oxwaldibook/platform/reader_platform.dart';

Uint8List _archive(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _epub({
  String firstHref = 'Text/chapter%201.xhtml',
  Map<String, String> extras = const {},
}) => _archive({
  'mimetype': 'application/epub+zip',
  'META-INF/container.xml': '''
    <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="Book/package.opf"/></rootfiles>
    </container>''',
  'Book/package.opf':
      '''
    <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="book">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="book">urn:test:book</dc:identifier>
        <dc:title>Река и берег</dc:title>
        <dc:creator>Автор EPUB</dc:creator>
      </metadata>
      <manifest>
        <item id="second" href="Text/two.xhtml" media-type="application/xhtml+xml"/>
        <item id="first" href="$firstHref" media-type="application/xhtml+xml"/>
      </manifest>
      <spine><itemref idref="first"/><itemref idref="second"/></spine>
    </package>''',
  'Book/Text/chapter 1.xhtml': '''
    <html xmlns="http://www.w3.org/1999/xhtml"><body>
      <h1>Первая глава</h1><p>Первый <em>абзац</em>.</p>
      <script>скрытый скрипт</script><nav>скрытое меню</nav>
    </body></html>''',
  'Book/Text/two.xhtml':
      '<html><body><p>Вторая &amp; последняя.</p></body></html>',
  ...extras,
});

const _fb2 = '''
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
  <description>
    <title-info>
      <author><first-name>Иван</first-name><last-name>Петров</last-name></author>
      <book-title>Тихий берег</book-title>
      <annotation><p>Повесть о реке.</p></annotation>
    </title-info>
    <document-info><id>urn:test:fb2</id></document-info>
  </description>
  <body>
    <section>
      <title><p>Утро</p></title>
      <p>Потом настало <emphasis>утро</emphasis>.</p>
      <section>
        <title><p>Берег</p></title>
        <p>Он вышел к реке.</p><poem><stanza><v>Строка стиха.</v></stanza></poem>
      </section>
    </section>
  </body>
  <body name="notes"><section><p>Служебное примечание.</p></section></body>
</FictionBook>''';

void main() {
  test(
    'imports EPUB with an opaque provider name, follows spine and saves',
    () {
      final bytes = _epub();
      final book = previewReaderFile((
        PickedReaderFile('document-42', bytes),
        [],
      )).book;
      expect(book.title, 'Река и берег');
      expect(book.author, 'Автор EPUB');
      expect(book.scenes.values.first.title, 'Первая глава');
      final beginning = ReadingRun.start(book, 'Тест');
      expect(
        beginning.scene.paragraphs.map((p) => p.text),
        contains('Первый абзац.'),
      );
      expect(
        beginning.scene.paragraphs.map((p) => p.text),
        isNot(contains('скрытое меню')),
      );
      final ending = beginning.choose('next');
      expect(ending.scene.ending, isTrue);
      expect(ending.scene.paragraphs.single.text, 'Вторая & последняя.');
      final reopened = BookCodec.readLocalBook(BookCodec.writeBook(book));
      final restored = BookCodec.readLocalSave(
        BookCodec.writeSave(ending),
        reopened,
      );
      expect(restored.id, ending.id);
      expect(restored.scene.id, ending.scene.id);
      final duplicate = previewReaderFile((
        PickedReaderFile('renamed.epub', bytes),
        [],
      )).book;
      expect((duplicate.id, duplicate.revision), (book.id, book.revision));
    },
  );

  test('imports nested FB2 sections, inline formatting and poetry', () {
    final bytes = Uint8List.fromList(utf8.encode(_fb2));
    final book = previewReaderFile((PickedReaderFile('reader.fb2', bytes), []))
        .book;
    expect(book.title, 'Тихий берег');
    expect(book.author, 'Иван Петров');
    expect(book.description, 'Повесть о реке.');
    expect(book.scenes.values.map((scene) => scene.title), ['Утро', 'Берег']);
    expect(
      book.scenes.values.first.paragraphs.single.text,
      'Потом настало утро.',
    );
    expect(book.scenes.values.last.paragraphs.map((p) => p.text), [
      'Он вышел к реке.',
      'Строка стиха.',
    ]);
  });

  test('recognizes a Windows-1251 FB2 from octet stream', () {
    final text = '<?xml version="1.0" encoding="windows-1251"?>$_fb2';
    final bytes = Uint8List.fromList([
      for (final char in text.codeUnits)
        if (char >= 0x410 && char <= 0x44f) char - 0x350 else char,
    ]);
    final book = previewReaderFile((
      PickedReaderFile('unknown', bytes, mimeType: 'application/octet-stream'),
      [],
    )).book;
    expect(book.title, 'Тихий берег');
  });

  test('rejects encrypted EPUB, remote EPUB chapters and FB2 doctypes', () {
    for (final bytes in [
      _epub(
        extras: {
          'META-INF/encryption.xml': '<encryption><CipherReference URI="Book/Text/chapter%201.xhtml"/></encryption>',
        },
      ),
      _epub(firstHref: 'https://other.invalid/chapter.xhtml'),
    ]) {
      expect(
        () => previewReaderFile((PickedReaderFile('book.epub', bytes), [])),
        throwsFormatException,
      );
    }
    final external = Uint8List.fromList(
      utf8.encode('<!DOCTYPE FictionBook SYSTEM "file:///external">$_fb2'),
    );
    expect(
      () => previewReaderFile((PickedReaderFile('book.fb2', external), [])),
      throwsFormatException,
    );
  });

  test('reads EPUB text even when an unused font is obfuscated', () {
    final bytes = _epub(
      extras: {
        'META-INF/encryption.xml': '<encryption><CipherReference URI="Book/fonts/body.otf"/></encryption>',
        'Book/fonts/body.otf': 'opaque font body',
      },
    );
    final book = previewReaderFile((PickedReaderFile('book.epub', bytes), []))
        .book;
    expect(book.title, 'Река и берег');
  });

  test(
    'uses the SDK link envelope and accepts only granted-provider references',
    () {
      final raw = {'uri': 'content://reader.test/books/1'};
      final uri = Uri(
        scheme: 'oxwald-ibook',
        host: 'action',
        path: '/ibook.import_book',
        queryParameters: {
          'payload': base64UrlEncode(utf8.encode(jsonEncode(raw))),
        },
      );
      expect(
        importBookContentUri(parseImportBookLink(uri)).toString(),
        raw['uri'],
      );
      expect(
        importBookContentUri({
          'action_id': 'ibook.import_book',
          'payload': raw,
        }),
        isNotNull,
      );
      expect(
        importBookContentUri({'action_id': 'other.action', 'payload': raw}),
        isNull,
      );
      expect(
        importBookContentUri({'content_uri': 'file:///local/data.fb2'}),
        isNull,
      );
      expect(
        importBookContentUri({'uri': 'https://other.invalid/book.epub'}),
        isNull,
      );
      expect(
        () => parseImportBookLink(uri.replace(path: '/another')),
        throwsFormatException,
      );
    },
  );
}
