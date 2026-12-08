part of 'oxibook.dart';

final class ImportPreview {
  final Book book;
  final List<ReadingRun> runs;
  final bool isStandaloneBook;

  ImportPreview(
    this.book,
    Iterable<ReadingRun> runs, {
    this.isStandaloneBook = false,
  }) : runs = List.unmodifiable(runs);

  /// Reattaches a preview returned by a worker isolate to the exact local
  /// book instance it used for validation, without keeping a second copy.
  ImportPreview useLocalBook(Book local) {
    if (local._instanceId != book._instanceId ||
        runs.any((run) => run.book._instanceId != local._instanceId)) {
      _invalid('Предпросмотр подготовлен для другой книги');
    }
    if (identical(local, book)) return this;
    return ImportPreview(local, [
      for (final run in runs) run._copy(book: local),
    ], isStandaloneBook: isStandaloneBook);
  }
}

final class BookCodec {
  static const _manifest = 'oxibook-manifest.json';
  static const _story = 'oxibook-story.json';
  static const _cover = 'cover.png';
  static const _packBook = 'book.oxibook';
  static const _saveLimit = 20 * 1024 * 1024;
  static const _bookLimit = 16 * 1024 * 1024;
  static const _packLimit = 64 * 1024 * 1024;
  static const _manifestLimit = 64 * 1024;
  static const _coverLimit = 4 * 1024 * 1024;
  static const _saveEntry = r'^saves/[A-Za-z0-9_-]{1,96}\.oxibooksave$';

  /// Loads loose, author-facing JSON using the same schema as archive imports.
  static Book readSource(
    List<int> manifest,
    List<int> story, {
    List<int>? cover,
  }) {
    if (manifest.length > _manifestLimit ||
        manifest.length + story.length + (cover?.length ?? 0) > _bookLimit)
      _invalid('Файл книги слишком большой');
    return Book._read(
      _json(manifest),
      _json(story),
      cover == null ? null : _readCover(cover),
    );
  }

  static Book readBook(List<int> bytes) => _readBook(bytes);

  /// Reloads an archive already validated and stored in app-private storage.
  /// External files must enter through [readBook] or [preview].
  static Book readLocalBook(List<int> bytes) =>
      _readBook(bytes, validateReachability: false);

  static Book _readBook(List<int> bytes, {bool validateReachability = true}) {
    final archive = _unzip(
      bytes,
      _bookLimit,
      3,
      (name) => const [_manifest, _story, _cover].contains(name),
    );
    return _parseBook(archive, validateReachability: validateReachability);
  }

  static Book _parseBook(
    Map<String, ArchiveFile> archive, {
    bool validateReachability = true,
  }) {
    if (archive.values.fold<int>(0, (size, file) => size + file.size) >
            _bookLimit ||
        archive.keys.any(
          (name) => !const [_manifest, _story, _cover].contains(name),
        )) {
      _invalid('Недопустимое содержимое архива книги');
    }
    final book = readSource(
      _entry(archive, _manifest, _manifestLimit),
      _entry(archive, _story, _bookLimit),
      cover: archive.containsKey(_cover)
          ? _entry(archive, _cover, _coverLimit)
          : null,
    );
    if (validateReachability) {
      final report = BookValidator.validate(book);
      if (!report.isValid) _invalid(report.toString());
    }
    return book;
  }

  static Uint8List writeBook(Book book) {
    final archive = Archive()
      ..add(ArchiveFile.bytes(_manifest, _encodeJson(book._manifest)))
      ..add(ArchiveFile.bytes(_story, _encodeJson(book._story)));
    if (book.cover case final cover?)
      archive.add(ArchiveFile.bytes(_cover, cover));
    return ZipEncoder().encodeBytes(archive);
  }

  static ImportPreview preview(
    List<int> bytes, {
    Iterable<Book> library = const [],
  }) {
    if (bytes.length >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4b) {
      final archive = _unzip(
        bytes,
        _packLimit,
        101,
        (name) =>
            const [_manifest, _story, _cover, _packBook].contains(name) ||
            RegExp(_saveEntry).hasMatch(name),
      );
      if (archive.containsKey(_packBook)) {
        final book = _inLibrary(
          _readBook(_entry(archive, _packBook, _bookLimit)),
          library,
        );
        final runs = <ReadingRun>[];
        for (final entry in archive.entries) {
          if (entry.key == _packBook) continue;
          if (!RegExp(_saveEntry).hasMatch(entry.key)) {
            _invalid('Недопустимый файл пакета: ${entry.key}');
          }
          runs.add(
            _readSave(
              _json(_entry(archive, entry.key, _saveLimit)),
              book,
              independent: true,
            ),
          );
        }
        return ImportPreview(book, runs);
      }
      if (bytes.length > _bookLimit) _invalid('Файл книги слишком большой');
      return ImportPreview(
        _inLibrary(_parseBook(archive), library),
        const [],
        isStandaloneBook: true,
      );
    }
    if (bytes.length > _saveLimit) _invalid('Файл сохранения слишком большой');
    final data = _json(bytes);
    final book = library
        .where(
          (book) =>
              data['bookId'] == book.id && data['revision'] == book.revision,
        )
        .firstOrNull;
    if (book == null)
      _invalid(
        'Для сохранения нужна книга ${data['bookId']} редакции ${data['revision']}',
      );
    return ImportPreview(book, [_readSave(data, book, independent: true)]);
  }

  static Book _inLibrary(Book book, Iterable<Book> library) {
    for (final existing in library) {
      if (existing.id != book.id || existing.revision != book.revision)
        continue;
      if (!_sameBook(existing, book)) {
        _invalid(
          'В библиотеке есть другая книга с тем же идентификатором и редакцией',
        );
      }
      return existing;
    }
    return book;
  }

  static bool _sameBook(Book a, Book b) =>
      identical(a, b) ||
      (_deepEquals(a._manifest, b._manifest) &&
          _deepEquals(a._story, b._story) &&
          _deepEquals(a.cover, b.cover));

  static bool _deepEquals(Object? a, Object? b) {
    if (identical(a, b) || a == b) return true;
    if (a is List && b is List && a.length == b.length) {
      for (var i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Json && b is Json && a.length == b.length) {
      return a.entries.every(
        (entry) =>
            b.containsKey(entry.key) && _deepEquals(entry.value, b[entry.key]),
      );
    }
    return false;
  }

  static Uint8List writeSave(ReadingRun run) {
    final bytes = _encodeJson(_save(run));
    if (bytes.length > _saveLimit) _invalid('Файл сохранения слишком большой');
    return bytes;
  }

  static ReadingRun readLocalSave(List<int> bytes, Book book) {
    if (bytes.length > _saveLimit) _invalid('Файл сохранения слишком большой');
    return _readSave(_json(bytes), book);
  }

  /// Copies local runs that replay against a different revision of the same
  /// book. Original run IDs remain bound to their source revision.
  static ImportPreview copyCompatibleRuns((Book, List<ReadingRun>) source) {
    final (book, runs) = source;
    final replayed = <String, ReadingRun>{};
    for (final run in runs) {
      if (run.book.id != book.id || run.book.revision == book.revision) {
        _invalid('Для переноса нужна другая редакция этой книги');
      }
      try {
        final replay = _readSave(
          _save(run)..['revision'] = book.revision,
          book,
        );
        final anchors = [
          run.anchor,
          ...run.checkpoints.map((point) => point.anchor),
        ];
        if (anchors.every((anchor) => _sameAnchorText(run, replay, anchor)) &&
            run.history.every((event) {
              final hubs = replay.events[event.id]!._closedHubs;
              return hubs.length == event._closedHubs.length &&
                  hubs.containsAll(event._closedHubs);
            })) {
          replayed[run.id] = replay;
        }
      } on FormatException {
        // The source run remains available with its original book.
      }
    }
    final ids = {for (final id in replayed.keys) id: _newId()};
    return ImportPreview(book, [
      for (final run in replayed.values)
        ReadingRun._(
          book: book,
          id: ids[run.id]!,
          name: run.name,
          head: run.head,
          anchor: run.anchor,
          parentRunId: ids[run.parentRunId],
          splitEventId: ids.containsKey(run.parentRunId)
              ? run.splitEventId
              : null,
          isBookmark: run.isBookmark,
          checkpoints: run.checkpoints,
        ),
    ]);
  }

  static bool _sameAnchorText(
    ReadingRun source,
    ReadingRun target,
    ReadingAnchor anchor,
  ) {
    if (anchor.paragraph < 0) return true;
    String? textIn(ReadingRun run) {
      final paragraphs = run.visibleParagraphs(run.events[anchor.eventId]!);
      return anchor.paragraph < paragraphs.length
          ? paragraphs[anchor.paragraph].text
          : null;
    }

    return textIn(source) == textIn(target);
  }

  static Uint8List writePack(Book book, Iterable<ReadingRun> runs) {
    final bookBytes = writeBook(book);
    final archive = Archive()..add(ArchiveFile.bytes(_packBook, bookBytes));
    final ids = <String>{};
    var total = bookBytes.length;
    for (final run in runs) {
      if (!_sameBook(run.book, book)) _invalid('Сохранение из другой книги');
      if (!ids.add(run.id) || ids.length > 100)
        _invalid('Слишком много сохранений или есть дубликаты');
      final bytes = writeSave(run);
      total += bytes.length;
      if (total > _packLimit) _invalid('Пакет слишком большой');
      archive.add(ArchiveFile.bytes('saves/${run.id}.oxibooksave', bytes));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  static Json _save(ReadingRun run) => {
    'format': 1,
    'bookId': run.book.id,
    'revision': run.book.revision,
    'runId': run.id,
    'name': run.name,
    'head': run.head.id,
    'anchor': _anchorJson(run.anchor),
    if (run.parentRunId != null) 'parentRunId': run.parentRunId,
    if (run.splitEventId != null) 'splitEventId': run.splitEventId,
    'isBookmark': run.isBookmark,
    'events': [
      for (final event in run.history)
        {
          'id': event.id,
          'previousId': event.previousId,
          'sceneId': event.sceneId,
          'choiceId': event.choiceId,
          'kind': event.kind.name,
          'state': event.state,
        },
    ],
    'checkpoints': [
      for (final bookmark in run.checkpoints)
        {
          'id': bookmark.id,
          'name': bookmark.name,
          'eventId': bookmark.eventId,
          'anchor': _anchorJson(bookmark.anchor),
        },
    ],
  };

  static ReadingRun _readSave(
    Json data,
    Book book, {
    bool independent = false,
  }) {
    if (data['format'] != 1 ||
        data['bookId'] != book.id ||
        data['revision'] != book.revision) {
      _invalid('Неподдерживаемая версия сохранения или редакция книги');
    }
    final runId = _id(data['runId']);
    final sourceEvents = _list(data['events']);
    if (sourceEvents.isEmpty || sourceEvents.length > ReadingRun._maxHistory)
      _invalid('Недопустимая длина истории');
    final events = <String, ReadingEvent>{};
    final preEdit = <String>{};
    ReadingEvent? last;
    for (final raw in sourceEvents) {
      final event = _object(raw);
      final id = _id(event['id']);
      final sceneId = _id(event['sceneId']);
      final rawState = _object(event['state']);
      final scene = book.scenes[sceneId];
      final kind = _enum(EventKind.values, event['kind']);
      final choiceId = event['choiceId'] == null
          ? null
          : _id(event['choiceId']);
      if (events.containsKey(id) ||
          scene == null ||
          event['previousId'] != last?.id ||
          rawState.length != book.variables.length ||
          rawState.entries.any(
            (entry) =>
                !(book.variables[entry.key]?.accepts(entry.value) ?? false),
          )) {
        _invalid('Повреждённое событие сохранения: $id');
      }
      final sourceState = World.from(rawState);
      World expected;
      String? hub;
      switch (kind) {
        case EventKind.start:
          if (last != null || sceneId != book.start || choiceId != null)
            _invalid('Неверное начало прохождения');
          expected = book.initialState;
        case EventKind.choice:
          if (last == null) _invalid('В сохранении отсутствует начало');
          final choice = book.scenes[last.sceneId]!.choices
              .where((choice) => choice.id == choiceId)
              .firstOrNull;
          if (choice == null ||
              !_availableForReplay(choice, last) ||
              choice.target != sceneId)
            _invalid('Недопустимый переход в сохранении');
          expected = choice._apply(last.state);
          hub = choice.leavesHub;
        case EventKind.edit:
          if (last == null || last.sceneId != sceneId || choiceId != null)
            _invalid('Недопустимая чит-правка в сохранении');
          expected = _editedState(book, last.state, sourceState);
          if (_sameState(last.state, expected))
            _invalid('Пустая чит-правка в сохранении');
          preEdit.add(last.id);
      }
      if (!_sameState(sourceState, expected))
        _invalid('Состояние сохранения расходится с ходом игры: $id');
      last = ReadingEvent._(
        id,
        last,
        sceneId,
        choiceId,
        expected,
        kind,
        leavesHub: hub,
      );
      events[id] = last;
    }
    final head = last!;
    if (data['head'] != head.id) _invalid('Недопустимое последнее событие');
    final anchor = _parseAnchor(data['anchor'], events, book);
    final checkpoints = _items(data['checkpoints'] ?? [], (json) {
      final checkpoint = Bookmark._(
        _id(json['id']),
        _string(json['name'], 120),
        _id(json['eventId']),
        _parseAnchor(json['anchor'], events, book),
      );
      if (!preEdit.remove(checkpoint.eventId) ||
          checkpoint.eventId != checkpoint.anchor.eventId) {
        _invalid('Недопустимая контрольная точка');
      }
      return checkpoint;
    }, ReadingRun._maxHistory);
    _index(checkpoints, (point) => point.id);
    if (preEdit.isNotEmpty)
      _invalid('В сохранении отсутствует контрольная точка чит-правки');
    final parentId = data['parentRunId'] == null
        ? null
        : _id(data['parentRunId']);
    final splitId = data['splitEventId'] == null
        ? null
        : _id(data['splitEventId']);
    if ((parentId == null) != (splitId == null) ||
        parentId == runId ||
        (splitId != null && !events.containsKey(splitId)))
      _invalid('Недопустимая ссылка на ветку');
    return ReadingRun._(
      book: book,
      id: independent ? _newId() : runId,
      name: _string(data['name'], 120),
      head: head,
      anchor: anchor,
      parentRunId: independent ? null : parentId,
      splitEventId: independent ? null : splitId,
      isBookmark: _boolean(data['isBookmark'] ?? false),
      checkpoints: checkpoints,
    );
  }

  static bool _availableForReplay(Choice choice, ReadingEvent event) =>
      choice._available(event.state);

  static Json _anchorJson(ReadingAnchor anchor) => {
    'eventId': anchor.eventId,
    'paragraph': anchor.paragraph,
    'offset': anchor.offset,
  };

  static ReadingAnchor _parseAnchor(
    Object? raw,
    Map<String, ReadingEvent> events,
    Book book,
  ) {
    final json = _object(raw);
    final offset = json['offset'];
    if (offset is! num) _invalid('Недопустимое смещение чтения');
    final anchor = ReadingAnchor(
      eventId: _id(json['eventId']),
      paragraph: _integer(json['paragraph']),
      offset: offset.toDouble(),
    );
    _validateAnchor(anchor, events[anchor.eventId], book);
    return anchor;
  }

  static Uint8List _entry(
    Map<String, ArchiveFile> archive,
    String name,
    int limit,
  ) {
    final file = archive[name];
    if (file == null || !file.isFile) _invalid('В архиве отсутствует $name');
    if (file.size > limit) _invalid('Файл $name слишком большой');
    try {
      return file.content;
    } on ArchiveException {
      _invalid('Повреждён файл $name');
    }
  }

  static Uint8List _readCover(List<int> data) {
    const magic = [137, 80, 78, 71, 13, 10, 26, 10];
    if (data.length < 33 ||
        data.length > _coverLimit ||
        !List.generate(
          8,
          (index) => data[index] == magic[index],
        ).every((match) => match)) {
      _invalid('Обложка должна быть PNG размером до 4 МиБ');
    }
    final bytes = Uint8List.fromList(data);
    final view = ByteData.sublistView(bytes);
    if (view.getUint32(8) != 13 || view.getUint32(12) != 0x49484452)
      _invalid('Повреждён заголовок PNG');
    final width = view.getUint32(16);
    final height = view.getUint32(20);
    if (width < 1 || height < 1 || width > 2048 || height > 2048)
      _invalid('Размер обложки должен быть до 2048 × 2048');
    return bytes.asUnmodifiableView();
  }

  static Uint8List _encodeJson(Json data) {
    final bytes = JsonUtf8Encoder().convert(data);
    return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  }

  static Json _json(List<int> bytes) {
    final text = utf8.decode(bytes);
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for (final char in text.codeUnits) {
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (char == 0x5c) {
          escaped = true;
        } else if (char == 0x22) {
          quoted = false;
        }
      } else if (char == 0x22) {
        quoted = true;
      } else if (char == 0x7b || char == 0x5b) {
        if (++depth > 24) _invalid('Слишком глубокая вложенность JSON');
      } else if (char == 0x7d || char == 0x5d) {
        if (--depth < 0) _invalid('Повреждённый JSON');
      }
    }
    return _object(
      jsonDecode(text.startsWith('\uFEFF') ? text.substring(1) : text),
    );
  }

  /// Checks the supported ZIP subset and expansion limits before reading entries.
  static Map<String, ArchiveFile> _unzip(
    List<int> input,
    int limit,
    int entryLimit,
    bool Function(String) accepts,
  ) {
    if (input.length < 22 || input.length > limit)
      _invalid('Недопустимый размер ZIP');
    final bytes = input is Uint8List ? input : Uint8List.fromList(input);
    final data = ByteData.sublistView(bytes);
    int short(int pos) => data.getUint16(pos, Endian.little);
    int word(int pos) => data.getUint32(pos, Endian.little);
    var end = bytes.length - 22;
    final earliest = max(0, end - 65535);
    while (end >= earliest &&
        (word(end) != 0x06054b50 ||
            end + 22 + short(end + 20) != bytes.length)) {
      end--;
    }
    if (end < earliest ||
        short(end + 4) != 0 ||
        short(end + 6) != 0 ||
        short(end + 8) != short(end + 10))
      _invalid('Повреждён или не поддерживается ZIP');
    final count = short(end + 10);
    final start = word(end + 16);
    if (count == 0 || count > entryLimit || start + word(end + 12) != end)
      _invalid('Недопустимое оглавление ZIP');
    var cursor = start;
    var total = 0;
    final names = <String>{};
    for (var entry = 0; entry < count; entry++) {
      if (cursor + 46 > end || word(cursor) != 0x02014b50)
        _invalid('Недопустимая запись ZIP');
      final nameSize = short(cursor + 28);
      final next =
          cursor + 46 + nameSize + short(cursor + 30) + short(cursor + 32);
      final flags = short(cursor + 8);
      final method = short(cursor + 10);
      final mode = word(cursor + 38) >> 16;
      final size = word(cursor + 24);
      final compressed = word(cursor + 20);
      final local = word(cursor + 42);
      if (next > end ||
          flags & ~0x080e != 0 ||
          !const [0, 8].contains(method) ||
          (mode & 0xf000 != 0 && mode & 0xf000 != 0x8000) ||
          short(cursor + 34) != 0 ||
          (method == 0 && size != compressed) ||
          local + 30 > start ||
          word(local) != 0x04034b50 ||
          short(local + 6) != flags ||
          short(local + 8) != method ||
          local + 30 + short(local + 26) + short(local + 28) + compressed >
              start ||
          (flags & 8 != 0 && (size == 0 || compressed == 0)))
        _invalid('Недопустимое содержимое ZIP');
      final name = ascii.decode(
        Uint8List.sublistView(bytes, cursor + 46, cursor + 46 + nameSize),
      );
      if (!accepts(name) || !names.add(name))
        _invalid('Неизвестный файл или дубликат в ZIP: $name');
      total += size;
      if (total > limit)
        _invalid('ZIP превышает допустимый размер после распаковки');
      cursor = next;
    }
    if (cursor != end) _invalid('Недопустимое оглавление ZIP');
    try {
      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      return _index(archive.files, (file) => file.name);
    } on ArchiveException catch (error) {
      _invalid('Повреждённый ZIP: $error');
    }
  }
}
