import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../domain/oxibook.dart';
import '../platform/reader_platform.dart';

typedef BookKey = (String, String);

BookKey bookKey(Book book) => (book.id, book.revision);

ReadingAnchor _readAnchor(dynamic value) => ReadingAnchor(
  eventId: value['eventId'] as String,
  paragraph: value['paragraph'] as int,
  offset: (value['offset'] as num).toDouble(),
);

Map<String, Object> _anchorJson(ReadingAnchor value) => {
  'eventId': value.eventId,
  'paragraph': value.paragraph,
  'offset': value.offset,
};

typedef _RunInput = (Map<String, dynamic>, Object);
typedef _Loaded = ({
  List<Book> books,
  List<ReadingRun> runs,
  Map<String, ReadingAnchor> positions,
  Book fallbackDemo,
});

_Loaded _decodeLibrary(
  (
    Uint8List demo,
    Uint8List fallbackDemo,
    List<Object> books,
    List<_RunInput> runs,
  )
  source,
) {
  Uint8List bytes(Object data) =>
      data is Uint8List ? data : base64Decode(data as String);
  final demo = BookCodec.readLocalBook(source.$1);
  final fallbackDemo = BookCodec.readLocalBook(source.$2);
  final books = <BookKey, Book>{bookKey(demo): demo};
  final runs = <ReadingRun>[];
  final positions = <String, ReadingAnchor>{};
  for (final data in source.$3) {
    final book = BookCodec.readLocalBook(bytes(data));
    books.putIfAbsent(bookKey(book), () => book);
  }
  for (final (entry, data) in source.$4) {
    final id = (entry['book'] as String, entry['revision'] as String);
    final book =
        books[id] ??
        (id == bookKey(fallbackDemo)
            ? books.putIfAbsent(id, () => fallbackDemo)
            : throw const FormatException('Редакция книги не найдена'));
    final run = BookCodec.readLocalSave(bytes(data), book);
    if (entry['position'] case final position?) {
      final anchor = _readAnchor(position);
      // Validate the independently persisted anchor against this generation
      // of the slot before allowing it to drive an indexed jump.
      run.moveAnchor(anchor);
      positions[run.id] = anchor;
    }
    runs.add(run);
  }
  return (
    books: books.values.toList(),
    runs: runs,
    positions: positions,
    fallbackDemo: fallbackDemo,
  );
}

typedef ReaderSnapshot = ({
  List<Book> books,
  List<ReadingRun> runs,
  Map<String, ReadingAnchor> positions,
  Map<String, dynamic> settings,
  String? active,
  bool legacy,
});

class ReaderStore {
  final _books = <BookKey, String>{};
  final _runs = <String, (ReadingRun, String)>{};
  late Book _fallbackDemo;
  int _generation = DateTime.now().microsecondsSinceEpoch;

  List<Book> importLibrary(List<Book> books) => [
    ...books,
    if (!books.any((book) => bookKey(book) == bookKey(_fallbackDemo)))
      _fallbackDemo,
  ];

  Future<ReaderSnapshot> load(Uint8List demo, Uint8List fallbackDemo) async {
    final raw = await ReaderPlatform.loadState();
    final json = raw == null
        ? null
        : raw.length < 64 * 1024
        ? _decodeManifest(raw)
        : await compute(_decodeManifest, raw);
    final version = json?['version'];
    if (json != null && version != 1 && version != 2) {
      throw const FormatException('Версия данных');
    }
    final books = <Object>[];
    final runs = <_RunInput>[];
    final bookKeys = <BookKey, String>{};
    for (final entry in (json?['books'] as List? ?? const [])) {
      if (version == 1) {
        books.add(entry as String);
      } else {
        final key = entry['key'] as String;
        final book = (entry['book'] as String, entry['revision'] as String);
        books.add(await _readObject(key));
        bookKeys[book] = key;
      }
    }
    for (final entry in (json?['runs'] as List? ?? const [])) {
      final slot = entry as Map<String, dynamic>;
      final bytes = version == 1
          ? slot['data'] as String
          : await _readObject(slot['key'] as String);
      runs.add((slot, bytes));
    }
    final loaded = await compute(_decodeLibrary, (
      demo,
      fallbackDemo,
      books,
      runs,
    ));
    _fallbackDemo = loaded.fallbackDemo;
    if (version == 2) {
      _books
        ..clear()
        ..addAll(bookKeys);
      _runs.clear();
      for (final (index, run) in loaded.runs.indexed) {
        _runs[run.id] = (run, runs[index].$1['key'] as String);
      }
    }
    return (
      books: loaded.books,
      runs: loaded.runs,
      positions: loaded.positions,
      settings: json?['settings'] as Map<String, dynamic>? ?? {},
      active: json?['active'] as String?,
      legacy: version == 1,
    );
  }

  static Future<Uint8List> _readObject(String key) async =>
      await ReaderPlatform.loadReaderFile(key) ??
      (throw const FormatException('Файл библиотеки не найден'));

  Future<void> save(ReaderSnapshot snapshot) async {
    final nextBooks = <BookKey, String>{};
    final nextRuns = <String, (ReadingRun, String)>{};
    final books = <Map<String, String>>[];
    final slots = <Map<String, Object>>[];
    var prunable = false;
    for (final book in snapshot.books.skip(1)) {
      final id = bookKey(book);
      var key = _books[id];
      if (key == null) {
        key = 'book-${_generation++}';
        await ReaderPlatform.saveReaderFile(
          key,
          await compute(BookCodec.writeBook, book),
        );
        prunable = true;
      }
      nextBooks[id] = key;
      books.add({'book': id.$1, 'revision': id.$2, 'key': key});
    }
    for (final run in snapshot.runs) {
      final existing = _runs[run.id];
      final String key;
      if (existing != null && identical(existing.$1, run)) {
        key = existing.$2;
      } else {
        key = 'run-${run.id}-${_generation++}';
        await ReaderPlatform.saveReaderFile(
          key,
          await compute(BookCodec.writeSave, run),
        );
        prunable = true;
      }
      nextRuns[run.id] = (run, key);
      slots.add({
        'book': run.book.id,
        'revision': run.book.revision,
        'key': key,
        if (snapshot.positions[run.id] case final position?)
          'position': _anchorJson(position),
      });
    }
    // Commit the manifest last. A failure before this point leaves the last
    // complete generation (including matching history and anchor) readable.
    await ReaderPlatform.saveState(
      jsonEncode({
        'version': 2,
        'settings': snapshot.settings,
        'active': snapshot.active,
        'books': books,
        'runs': slots,
      }),
    );
    _books
      ..clear()
      ..addAll(nextBooks);
    _runs
      ..clear()
      ..addAll(nextRuns);
    if (prunable) {
      // Cleanup has no bearing on the committed snapshot.
      try {
        await ReaderPlatform.cleanupReaderFiles([
          ...nextBooks.values,
          ...nextRuns.values.map((entry) => entry.$2),
        ]);
      } on Exception {
        // The next generation can reclaim stale files.
      }
    }
  }
}

Map<String, dynamic> _decodeManifest(String source) =>
    jsonDecode(source) as Map<String, dynamic>;

ImportPreview previewArchive((Uint8List, List<Book>) source) =>
    BookCodec.preview(source.$1, library: source.$2);

Uint8List packArchive((Book, List<ReadingRun>) source) =>
    BookCodec.writePack(source.$1, source.$2);
