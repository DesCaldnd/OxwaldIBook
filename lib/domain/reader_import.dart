import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:html/dom.dart' as html;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import '../platform/reader_platform.dart';
import 'oxibook.dart';

const _fileLimit = 64 * 1024 * 1024;
const _textLimit = 8 * 1024 * 1024;
const _zipExpandedLimit = 96 * 1024 * 1024;
const _chapterLimit = 2000;
const _paragraphLimit = 12000;
const _paragraphsPerScene = 480;
final _space = RegExp(r'\s+');

ImportPreview previewReaderFile((PickedReaderFile, List<Book>) input) {
  final (file, library) = input;
  final bytes = file.bytes;
  if (bytes.length > _fileLimit)
    throw const FormatException('Книга слишком большая');
  final name = file.name.toLowerCase();
  final mime = file.mimeType?.toLowerCase().split(';').first.trim();
  if (name.endsWith('.epub') || mime == 'application/epub+zip') {
    return ImportPreview(_readEpub(bytes), const []);
  }
  if (name.endsWith('.fb2') ||
      mime == 'application/x-fictionbook+xml' ||
      mime == 'application/fb2+xml') {
    return ImportPreview(_readFb2(bytes), const []);
  }
  if (!name.endsWith('.oxibook') &&
      !name.endsWith('.oxibooksave') &&
      !name.endsWith('.oxibookpack')) {
    if (_looksLikeXml(bytes)) {
      return ImportPreview(_readFb2(bytes), const []);
    }
    if (_hasEpubContainer(bytes)) {
      return ImportPreview(_readEpub(bytes), const []);
    }
  }
  return BookCodec.preview(bytes, library: library);
}

Map<String, Object?> parseImportBookLink(Uri link) {
  if (link.scheme != 'oxwald-ibook' ||
      link.host != 'action' ||
      link.userInfo.isNotEmpty ||
      link.hasPort ||
      link.path != '/ibook.import_book' ||
      link.fragment.isNotEmpty) {
    throw const FormatException('Неизвестная ссылка OxwaldIBook');
  }
  final values = link.queryParametersAll['payload'];
  if (values == null || values.length != 1 || values.single.length > 4096) {
    throw const FormatException('Некорректная ссылка OxwaldIBook');
  }
  final value = jsonDecode(utf8.decode(base64Url.decode(values.single)));
  if (value is! Map<String, Object?>) {
    throw const FormatException('Некорректная ссылка OxwaldIBook');
  }
  return value;
}

Uri? importBookContentUri(Map<String, Object?> payload) {
  final envelope = payload['payload'];
  if (payload.containsKey('action_id') &&
      payload['action_id'] != 'ibook.import_book') {
    return null;
  }
  final fields = envelope is Map<String, Object?> ? envelope : payload;
  final value = fields['content_uri'] ?? fields['uri'];
  if (value is! String || value.isEmpty || value.length > 2048) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'content' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasFragment) {
    return null;
  }
  return uri;
}

typedef _Chapter = ({String title, List<String> paragraphs});

Book _readEpub(Uint8List bytes) {
  final archive = _EpubArchive(bytes);
  if (ascii.decode(archive.read('mimetype', 64)).trim() !=
      'application/epub+zip') {
    throw const FormatException('Архив не является EPUB');
  }
  final encrypted = _encryptedEpubResources(archive);
  Uint8List readText(String path, int limit) {
    if (encrypted.contains(path)) {
      throw const FormatException('Защищённые разделы EPUB не поддерживаются');
    }
    return archive.read(path, limit);
  }

  final container = _xml(readText('META-INF/container.xml', 1024 * 1024));
  final rootfile = _child(container, 'rootfiles')?.childElements
      .where((element) => element.localName == 'rootfile')
      .firstOrNull;
  final packagePath = rootfile?.getAttribute('full-path');
  if (container.localName != 'container' ||
      packagePath == null ||
      !_validEntryPath(packagePath)) {
    throw const FormatException('В EPUB не найден пакет книги');
  }
  final package = _xml(readText(packagePath, _textLimit));
  final metadata = _child(package, 'metadata');
  final manifest = _child(package, 'manifest');
  final spine = _child(package, 'spine');
  if (package.localName != 'package' ||
      metadata == null ||
      manifest == null ||
      spine == null) {
    throw const FormatException('Некорректный пакет EPUB');
  }
  final manifestItems = <String, XmlElement>{};
  for (final item in manifest.childElements.where(
    (item) => item.localName == 'item',
  )) {
    final id = item.getAttribute('id');
    if (id == null || manifestItems.containsKey(id)) {
      throw const FormatException('Недопустимый элемент манифеста EPUB');
    }
    manifestItems[id] = item;
  }
  final uniqueId = package.getAttribute('unique-identifier');
  final identifiers = metadata.childElements.where(
    (item) => item.localName == 'identifier',
  );
  final identifier =
      identifiers
          .where((item) => item.getAttribute('id') == uniqueId)
          .firstOrNull
          ?.innerText ??
      identifiers.firstOrNull?.innerText;
  final title = _textOf(metadata, 'title') ?? 'Книга EPUB';
  final chapters = <_Chapter>[];
  var totalTextBytes = 0;
  for (final item in spine.childElements.where(
    (item) => item.localName == 'itemref',
  )) {
    if (item.getAttribute('linear') == 'no') continue;
    final entry = manifestItems[item.getAttribute('idref')];
    final href = entry?.getAttribute('href');
    if (href == null) throw const FormatException('Глава EPUB не найдена');
    final mediaType = entry!.getAttribute('media-type');
    if (mediaType != 'application/xhtml+xml' && mediaType != 'text/html') {
      throw const FormatException('Раздел EPUB содержит неподдерживаемый тип');
    }
    final content = readText(_resolveEpubPath(packagePath, href), _textLimit);
    totalTextBytes += content.length;
    if (totalTextBytes > 24 * 1024 * 1024 || chapters.length >= _chapterLimit) {
      throw const FormatException('Текст EPUB слишком большой');
    }
    final chapter = _htmlChapter(
      _decodeText(content),
      'Глава ${chapters.length + 1}',
    );
    if (chapter.paragraphs.isNotEmpty) chapters.add(chapter);
  }
  return _linearBook(
    bytes,
    format: 'epub',
    identifier: identifier,
    title: title,
    author: _textOf(metadata, 'creator'),
    description: _textOf(metadata, 'description'),
    chapters: chapters,
  );
}

Set<String> _encryptedEpubResources(_EpubArchive archive) {
  const manifest = 'META-INF/encryption.xml';
  if (!archive.contains(manifest)) return const {};
  final document = _xml(archive.read(manifest, 1024 * 1024));
  final resources = <String>{};
  for (final reference in document.descendants.whereType<XmlElement>()) {
    if (reference.localName != 'CipherReference') continue;
    final uri = reference.getAttribute('URI');
    if (uri == null) throw const FormatException('Некорректная защита EPUB');
    resources.add(_resolveEpubPath('mimetype', uri));
  }
  if (resources.isEmpty)
    throw const FormatException('Некорректная защита EPUB');
  return resources;
}

Book _readFb2(Uint8List bytes) {
  if (bytes.length > _textLimit)
    throw const FormatException('Текст FB2 слишком большой');
  final document = _xml(bytes);
  final description = _child(document, 'description');
  final titleInfo = description == null
      ? null
      : _child(description, 'title-info');
  if (document.localName != 'FictionBook' || titleInfo == null) {
    throw const FormatException('Файл не является FictionBook');
  }
  final documentInfo = _child(description!, 'document-info');
  final authors = titleInfo.childElements.where(
    (item) => item.localName == 'author',
  );
  final author = authors
      .map((element) {
        final name = [
          for (final field in const ['first-name', 'middle-name', 'last-name'])
            if (_textOf(element, field) case final text?) text,
        ].join(' ');
        return name.isEmpty ? _textOf(element, 'nickname') ?? '' : name;
      })
      .where((value) => value.isNotEmpty)
      .join(', ');
  final chapters = <_Chapter>[];
  for (final body in document.childElements.where(
    (item) => item.localName == 'body',
  )) {
    if (body.getAttribute('name') == 'notes') continue;
    _fb2Chapters(body, chapters);
  }
  return _linearBook(
    bytes,
    format: 'fb2',
    identifier: documentInfo == null ? null : _textOf(documentInfo, 'id'),
    title: _textOf(titleInfo, 'book-title') ?? 'Книга FB2',
    author: author,
    description: _textOf(titleInfo, 'annotation'),
    chapters: chapters,
  );
}

void _fb2Chapters(XmlElement body, List<_Chapter> chapters) {
  final sections = <(XmlElement, int)>[(body, 0)];
  while (sections.isNotEmpty) {
    final (section, depth) = sections.removeLast();
    if (depth > 64 || chapters.length >= _chapterLimit) {
      throw const FormatException('Слишком много разделов FB2');
    }
    final title = _textOf(section, 'title') ?? 'Глава ${chapters.length + 1}';
    final paragraphs = <String>[];
    final nodes = section.childElements.toList().reversed.toList();
    while (nodes.isNotEmpty) {
      final node = nodes.removeLast();
      switch (node.localName) {
        case 'section':
          break;
        case 'p':
        case 'v':
        case 'subtitle':
        case 'text-author':
          paragraphs.addAll(_paragraphs(node.innerText));
        case 'poem':
        case 'stanza':
        case 'epigraph':
        case 'cite':
          nodes.addAll(node.childElements.toList().reversed);
      }
    }
    if (paragraphs.isNotEmpty)
      chapters.add((title: title, paragraphs: paragraphs));
    sections.addAll(
      section.childElements
          .toList()
          .reversed
          .where((element) => element.localName == 'section')
          .map((element) => (element, depth + 1)),
    );
  }
}

_Chapter _htmlChapter(String content, String fallbackTitle) {
  final document = html.parse(content);
  final paragraphs = <String>[];
  final buffer = StringBuffer();
  String? heading;
  void flush() {
    paragraphs.addAll(_paragraphs(buffer.toString()));
    buffer.clear();
  }

  const headings = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};
  const blocks = {
    ...headings,
    'p',
    'div',
    'section',
    'article',
    'li',
    'blockquote',
    'pre',
    'br',
    'dd',
    'dt',
    'figcaption',
    'tr',
    'td',
    'th',
  };
  final nodes = <(html.Node, bool)>[
    if (document.body case final body?) (body, false),
  ];
  while (nodes.isNotEmpty) {
    final (node, closing) = nodes.removeLast();
    if (node is html.Text) {
      buffer.write(node.data);
      continue;
    }
    if (node is! html.Element ||
        const {
          'script',
          'style',
          'svg',
          'nav',
          'noscript',
          'template',
        }.contains(node.localName) ||
        node.attributes.containsKey('hidden')) {
      continue;
    }
    final block = blocks.contains(node.localName);
    if (closing) {
      if (heading == null && headings.contains(node.localName)) {
        heading = _clean(buffer.toString());
      }
      if (block) flush();
    } else {
      if (block) {
        flush();
        nodes.add((node, true));
      }
      nodes.addAll(node.nodes.reversed.map((child) => (child, false)));
    }
  }
  flush();
  final title = document.head?.querySelector('title')?.text;
  return (
    title: (heading?.isNotEmpty ?? false)
        ? heading!
        : (title == null || _clean(title).isEmpty
              ? fallbackTitle
              : _clean(title)),
    paragraphs: paragraphs,
  );
}

Book _linearBook(
  Uint8List bytes, {
  required String format,
  required String? identifier,
  required String title,
  required String? author,
  required String? description,
  required List<_Chapter> chapters,
}) {
  final digest = sha256.convert(bytes).toString();
  final sourceId = identifier == null ? '' : _clean(identifier);
  final id = sourceId.isEmpty
      ? digest
      : sha256.convert(utf8.encode(sourceId)).toString();
  final scenes = <Map<String, Object>>[];
  for (final chapter in chapters) {
    for (
      var start = 0;
      start < chapter.paragraphs.length;
      start += _paragraphsPerScene
    ) {
      final title = _limited(chapter.title, 160);
      scenes.add({
        'id': 's${scenes.length + 1}',
        'title': title,
        'chapter': title,
        'paragraphs': chapter.paragraphs
            .skip(start)
            .take(_paragraphsPerScene)
            .toList(),
      });
      if (scenes.length > _chapterLimit) {
        throw const FormatException('Слишком много глав');
      }
    }
  }
  if (scenes.isEmpty) throw const FormatException('В книге не найден текст');
  for (var i = 0; i + 1 < scenes.length; i++) {
    scenes[i]['choices'] = [
      {'id': 'next', 'label': 'Продолжить', 'target': scenes[i + 1]['id']},
    ];
  }
  scenes.last['ending'] = true;
  return BookCodec.readSource(
    utf8.encode(
      jsonEncode({
        'format': 1,
        'id': '$format-${id.substring(0, 40)}',
        'revision': digest,
        'title': _limited(title, 160),
        'author': _limited(
          author?.isNotEmpty == true ? author! : 'Автор неизвестен',
          160,
        ),
        'genre': format.toUpperCase(),
        'description': _limited(
          description?.isNotEmpty == true ? description! : title,
          3000,
        ),
      }),
    ),
    utf8.encode(jsonEncode({'start': scenes.first['id'], 'scenes': scenes})),
  );
}

final class _EpubArchive {
  _EpubArchive(Uint8List bytes) {
    try {
      final directory = ZipDirectory();
      final headers = directory.headers(
        InputMemoryStream(bytes),
        verify: true,
        files: false,
      );
      var expanded = 0;
      var count = 0;
      final names = <String>{};
      for (final header in headers) {
        final name = header.filename;
        final mode = header.externalFileAttributes >> 16 & 0xf000;
        expanded += header.uncompressedSize;
        if (++count > 4096 ||
            expanded > _zipExpandedLimit ||
            header.uncompressedSize < 0 ||
            (header.generalPurposeBitFlag & 1) != 0 ||
            !const {0, 8}.contains(header.compressionMethod) ||
            mode == 0xa000 ||
            !_validEntryPath(
              name.endsWith('/') ? name.substring(0, name.length - 1) : name,
            ) ||
            !names.add(name)) {
          throw const FormatException('Недопустимая запись в архиве EPUB');
        }
      }
      if (count == 0 ||
          directory.numberOfThisDisk != 0 ||
          directory.diskWithTheStartOfTheCentralDirectory != 0) {
        throw const FormatException('Некорректный архив EPUB');
      }
      _files = {
        for (final file in ZipDecoder().decodeBytes(bytes, verify: true).files)
          if (file.isFile) file.name: file,
      };
    } on ArchiveException {
      throw const FormatException('Повреждённый архив EPUB');
    }
  }

  late final Map<String, ArchiveFile> _files;

  bool contains(String path) => _files.containsKey(path);

  Uint8List read(String path, int limit) {
    final file = _files[path];
    if (file == null || file.size > limit) {
      throw const FormatException('Отсутствует или слишком велик раздел EPUB');
    }
    try {
      final content = file.readBytes();
      if (content == null || content.length != file.size) {
        throw const FormatException('Повреждённый раздел EPUB');
      }
      return content;
    } on ArchiveException {
      throw const FormatException('Повреждённый раздел EPUB');
    }
  }
}

bool _hasEpubContainer(Uint8List bytes) {
  if (bytes.length < 22 || bytes[0] != 0x50 || bytes[1] != 0x4b) return false;
  try {
    final headers = ZipDirectory().headers(
      InputMemoryStream(bytes),
      files: false,
    );
    return headers
        .take(4096)
        .any((file) => file.filename == 'META-INF/container.xml');
  } on ArchiveException {
    return false;
  }
}

bool _validEntryPath(String path) =>
    path.isNotEmpty &&
    path.length <= 2048 &&
    !path.contains('\\') &&
    !path.contains('\u0000') &&
    path
        .split('/')
        .every((part) => part.isNotEmpty && part != '.' && part != '..');

String _resolveEpubPath(String package, String href) {
  final reference = Uri.tryParse(href);
  if (reference == null ||
      reference.hasScheme ||
      reference.hasAuthority ||
      reference.path.startsWith('/') ||
      reference.hasQuery ||
      reference.path.isEmpty) {
    throw const FormatException('Внешний или недопустимый раздел EPUB');
  }
  final segments = Uri(pathSegments: ['', ...package.split('/')])
      .resolveUri(reference)
      .pathSegments;
  final path = segments.join('/');
  if (segments.any((segment) => segment.contains('/')) ||
      !_validEntryPath(path)) {
    throw const FormatException('Недопустимый путь EPUB');
  }
  return path;
}

XmlElement _xml(Uint8List bytes) {
  final text = _decodeText(bytes);
  if (RegExp(r'<!DOCTYPE|<!ENTITY', caseSensitive: false).hasMatch(text)) {
    throw const FormatException('Объявления сущностей XML не поддерживаются');
  }
  try {
    return XmlDocument.parse(text).rootElement;
  } on XmlException {
    throw const FormatException('Некорректный XML книги');
  }
}

XmlElement? _child(XmlElement parent, String name) => parent.childElements
    .where((element) => element.localName == name)
    .firstOrNull;

String? _textOf(XmlElement parent, String name) {
  final element = _child(parent, name);
  if (element == null) return null;
  final value = _clean(
    element.descendants
        .whereType<XmlText>()
        .map((node) => node.value)
        .join(' '),
  );
  return value.isEmpty ? null : value;
}

bool _looksLikeXml(Uint8List bytes) {
  final limit = bytes.length < 512 ? bytes.length : 512;
  if (limit >= 2 &&
      ((bytes[0] == 0xff && bytes[1] == 0xfe) ||
          (bytes[0] == 0xfe && bytes[1] == 0xff) ||
          (bytes[0] == 0 && bytes[1] == 0x3c) ||
          (bytes[0] == 0x3c && bytes[1] == 0))) {
    return true;
  }
  return latin1
      .decode(
        Uint8List.sublistView(
          bytes,
          limit >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf
              ? 3
              : 0,
          limit,
        ),
      )
      .trimLeft()
      .startsWith('<');
}

String _decodeText(Uint8List bytes) {
  if (bytes.length >= 2) {
    final first = bytes[0];
    final second = bytes[1];
    final bom =
        (first == 0xff && second == 0xfe) || (first == 0xfe && second == 0xff);
    if (bom ||
        (first == 0 && second == 0x3c) ||
        (first == 0x3c && second == 0)) {
      if (bytes.length.isOdd)
        throw const FormatException('Некорректный UTF-16');
      final little = (bom ? first == 0xff : first == 0x3c);
      final data = ByteData.sublistView(bytes);
      return String.fromCharCodes([
        for (var i = bom ? 2 : 0; i < bytes.length; i += 2)
          data.getUint16(i, little ? Endian.little : Endian.big),
      ]);
    }
  }
  final prefix = latin1.decode(bytes.take(192).toList());
  if (RegExp(
    r'''<\?xml[^>]+encoding\s*=\s*["'](?:windows-1251|cp1251)["']''',
    caseSensitive: false,
  ).hasMatch(prefix)) {
    const upperHalf =
        'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏђ‘’“”•–—�™љ›њќћџ'
        ' ЎўЈ¤Ґ¦§Ё©Є«¬­®Ї°±Ііґµ¶·ё№є»јЅѕї'
        'АБВГДЕЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ'
        'абвгдежзийклмнопрстуфхцчшщъыьэюя';
    return String.fromCharCodes(
      bytes.map((byte) => byte < 128 ? byte : upperHalf.codeUnitAt(byte - 128)),
    );
  }
  return utf8.decode(bytes);
}

String _clean(String text) => text.replaceAll(_space, ' ').trim();

String _limited(String text, int limit) {
  if (text.length <= limit) return text;
  return text.substring(0, _safeEnd(text, limit));
}

int _safeEnd(String text, int end) {
  final unit = text.codeUnitAt(end - 1);
  return unit >= 0xd800 && unit <= 0xdbff ? end - 1 : end;
}

Iterable<String> _paragraphs(String source) sync* {
  final text = _clean(source);
  var start = 0;
  while (start < text.length) {
    var end = start + _paragraphLimit;
    if (end < text.length) {
      final wordEnd = text.lastIndexOf(' ', end);
      end = wordEnd > start ? wordEnd : _safeEnd(text, end);
    } else {
      end = text.length;
    }
    final part = text.substring(start, end).trim();
    if (part.isNotEmpty) yield part;
    start = end;
    if (start < text.length && text.codeUnitAt(start) == 0x20) start++;
  }
}
