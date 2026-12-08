import 'dart:convert';

import 'package:crypto/crypto.dart';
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
  Set<String> externalImports,
  Set<BookKey> hiddenBooks,
  Map<BookKey, BookKey> revisionUpdates,
  String? active,
  bool legacy,
});

class ReaderStore {
  ReaderStore({String? userId})
    : _account = userId == null
          ? null
          : sha256.convert(utf8.encode(userId)).toString();

  final String? _account;
  String? _scope;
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
    final account = _account;
    if (account != null && !await ReaderPlatform.claimReaderAccount(account)) {
      _scope = 'account-$account-';
    }
    final scope = _scope;
    final scoped = scope == null
        ? null
        : await ReaderPlatform.loadReaderFile('${scope}state');
    final raw = scope == null
        ? await ReaderPlatform.loadState()
        : scoped == null
        ? null
        : utf8.decode(scoped);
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
        _checkScope(key);
        books.add(await _readObject(key));
        bookKeys[book] = key;
      }
    }
    for (final entry in (json?['runs'] as List? ?? const [])) {
      final slot = entry as Map<String, dynamic>;
      if (version == 2) _checkScope(slot['key'] as String);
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
    final loadedKeys = loaded.books.map(bookKey).toSet();
    final hiddenBooks = <BookKey>{
      if (json?['hiddenBooks'] case final List entries)
        for (final entry in entries)
          if (entry case {'book': String id, 'revision': String revision})
            if (loadedKeys.contains((id, revision))) (id, revision),
    };
    final revisionUpdates = <BookKey, BookKey>{
      if (json?['revisionUpdates'] case final List entries)
        for (final entry in entries)
          if (entry case {
            'book': String id,
            'revision': String revision,
            'previousRevision': String previous,
          })
            if (revision != previous &&
                loadedKeys.contains((id, revision)) &&
                loadedKeys.contains((id, previous)))
              (id, revision): (id, previous),
    };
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
      externalImports: (json?['externalImports'] as List? ?? const [])
          .whereType<String>()
          .where((id) => id.length == 36)
          .take(128)
          .toSet(),
      hiddenBooks: hiddenBooks,
      revisionUpdates: revisionUpdates,
      active: json?['active'] as String?,
      legacy: version == 1,
    );
  }

  static Future<Uint8List> _readObject(String key) async =>
      await ReaderPlatform.loadReaderFile(key) ??
      (throw const FormatException('Файл библиотеки не найден'));

  String get _vaultStateKey => '${_scope ?? ''}vault-local-v1';

  Future<Map<String, dynamic>?> loadVaultState() async {
    final bytes = await ReaderPlatform.loadReaderFile(_vaultStateKey);
    return bytes == null ? null : _decodeManifest(utf8.decode(bytes));
  }

  Future<void> saveVaultState(Map<String, Object?> state) =>
      ReaderPlatform.saveReaderFile(
        _vaultStateKey,
        Uint8List.fromList(utf8.encode(jsonEncode(state))),
      );

  void _checkScope(String key) {
    final scope = _scope;
    if (scope == null ? key.startsWith('account-') : !key.startsWith(scope)) {
      throw const FormatException('У сохранения другой владелец');
    }
  }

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
        key = '${_scope ?? ''}book-${_generation++}';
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
        key = '${_scope ?? ''}run-${run.id}-${_generation++}';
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
    final json = jsonEncode({
      'version': 2,
      'settings': snapshot.settings,
      if (snapshot.externalImports.isNotEmpty)
        'externalImports': snapshot.externalImports.toList(),
      if (snapshot.hiddenBooks.isNotEmpty)
        'hiddenBooks': [
          for (final (id, revision) in snapshot.hiddenBooks)
            {'book': id, 'revision': revision},
        ],
      if (snapshot.revisionUpdates.isNotEmpty)
        'revisionUpdates': [
          for (final entry in snapshot.revisionUpdates.entries)
            {
              'book': entry.key.$1,
              'revision': entry.key.$2,
              'previousRevision': entry.value.$2,
            },
        ],
      'active': snapshot.active,
      'books': books,
      'runs': slots,
    });
    final scope = _scope;
    if (scope == null) {
      await ReaderPlatform.saveState(json);
    } else {
      await ReaderPlatform.saveReaderFile(
        '${scope}state',
        Uint8List.fromList(utf8.encode(json)),
      );
    }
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
          if (scope != null) '${scope}state',
          _vaultStateKey,
          ...nextBooks.values,
          ...nextRuns.values.map((entry) => entry.$2),
        ], scope: scope);
      } on Exception {
        // The next generation can reclaim stale files.
      }
    }
  }
}

Map<String, dynamic> _decodeManifest(String source) =>
    jsonDecode(source) as Map<String, dynamic>;

Uint8List packArchive((Book, List<ReadingRun>) source) =>
    BookCodec.writePack(source.$1, source.$2);
