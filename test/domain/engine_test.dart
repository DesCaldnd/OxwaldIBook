import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';

Book _source(
  List<Object> scenes, {
  List<Object> variables = const [],
  List<Object> quests = const [],
  String title = 'Путь',
  String revision = '1',
}) => BookCodec.readSource(
  utf8.encode(
    jsonEncode({
      'format': 1,
      'id': 'test',
      'revision': revision,
      'title': title,
      'author': 'Автор',
      'description': 'Тестовая книга',
    }),
  ),
  utf8.encode(
    jsonEncode({
      'start': 'start',
      'scenes': scenes,
      'variables': variables,
      'quests': quests,
    }),
  ),
);

Map<String, Object> _scene(String id, [List<Object>? choices]) => {
  'id': id,
  'title': id,
  'paragraphs': ['Текст'],
  if (choices == null) 'ending': true else 'choices': choices,
};

Map<String, Object> _choice(String id, String target, {String? when}) => {
  'id': id,
  'label': id,
  'target': target,
  if (when != null) 'when': when,
};

Book _station() =>
    BookCodec.readBook(File('assets/station.oxibook').readAsBytesSync());

ReadingRun _play(ReadingRun run, Iterable<String> choices) {
  for (final id in choices) {
    run = run.choose(id, confirmDeparture: true);
  }
  return run;
}

void main() {
  test('copies compatible runs as a new revision with independent IDs', () {
    final old = _source([
      _scene('start', [_choice('go', 'end'), _choice('leave', 'detour')]),
      _scene('end'),
      _scene('detour'),
    ]);
    final revised = _source([
      {
        ..._scene('start', [_choice('go', 'end')]),
        'paragraphs': ['Другой текст в начале'],
      },
      _scene('end'),
    ], revision: 'confirmed');
    final initial = ReadingRun.start(old, 'Начало');
    final completed = initial.choose('go');
    final anchor = ReadingAnchor(
      eventId: completed.head.id,
      paragraph: 0,
      offset: 2,
    );
    final parent = completed.moveAnchor(anchor);
    final marked = parent.bookmark('Закладка');
    final wrongHistory = initial.choose('leave');
    final wrongText = initial.moveAnchor(
      ReadingAnchor(eventId: initial.head.id, paragraph: 0, offset: 2),
    );
    final imported = BookCodec.copyCompatibleRuns((
      revised,
      [parent, marked, wrongHistory, wrongText],
    ));
    expect(imported.runs, hasLength(2));
    final [copy, bookmark] = imported.runs;
    expect(copy.book, same(revised));
    expect(copy.id, isNot(parent.id));
    expect(copy.head.id, parent.head.id);
    expect(copy.anchor.offset, anchor.offset);
    expect(bookmark.id, isNot(marked.id));
    expect(bookmark.parentRunId, copy.id);
    expect(bookmark.splitEventId, marked.splitEventId);
    expect(bookmark.isBookmark, isTrue);
    expect(
      BookCodec.readLocalSave(BookCodec.writeSave(copy), revised).id,
      copy.id,
    );
    expect(
      () => BookCodec.readLocalSave(BookCodec.writeSave(parent), revised),
      throwsFormatException,
    );
    expect(wrongHistory.scene.id, 'detour');
    expect(wrongText.anchor.offset, 2);
  });

  test('a long re-entry history round-trips with distinct visits', () {
    final book = _source([
      _scene('start', [_choice('wait', 'start'), _choice('finish', 'end')]),
      _scene('end'),
    ]);
    var run = ReadingRun.start(book, 'Долгое ожидание');
    for (var visit = 0; visit < 3000; visit++) {
      run = run.choose('wait');
    }
    expect(run.history, hasLength(3001));
    expect(run.events, hasLength(3001));
    final saved = BookCodec.writeSave(run);
    final restored = BookCodec.readLocalSave(saved, book);
    expect(restored.head.id, run.head.id);
    expect(
      restored.history.map((event) => event.id),
      run.history.map((event) => event.id),
    );
    expect(restored.choose('finish').scene.ending, isTrue);
  });

  test('rejected archives leave the existing book and run usable', () {
    final book = _station();
    final run = ReadingRun.start(book, 'Текущий');
    final archive = BookCodec.writeBook(book);
    expect(
      () => BookCodec.preview(archive.sublist(0, archive.length - 1)),
      throwsFormatException,
    );
    final corrupt = BookCodec.writeBook(book);
    final filenameLength = corrupt[26] | (corrupt[27] << 8);
    final extraLength = corrupt[28] | (corrupt[29] << 8);
    corrupt[30 + filenameLength + extraLength] ^= 0xff;
    expect(
      () => BookCodec.preview(corrupt, library: [book]),
      throwsFormatException,
    );
    expect(run.choose('archiveFirst').state['facts.ticket'], isTrue);
  });

  test('private cached books still require valid archive CRC and schema', () {
    final book = _station();
    final archive = BookCodec.writeBook(book);
    expect(BookCodec.readLocalBook(archive).scenes.keys, book.scenes.keys);
    expect(
      () => BookCodec.readLocalBook(archive.sublist(0, archive.length - 1)),
      throwsFormatException,
    );
    final blocked = _source([
      _scene('start', [_choice('loop', 'start')]),
    ]);
    final blockedArchive = BookCodec.writeBook(blocked);
    expect(() => BookCodec.readBook(blockedArchive), throwsFormatException);
    expect(BookCodec.readLocalBook(blockedArchive).start, 'start');
  });

  test('the station is completely validated and both hub orders finish', () {
    final book = _station();
    final report = BookValidator.validate(book);
    expect(report.status, ValidationStatus.valid, reason: '$report');
    expect(report.checkedStates, 528);
    final start = ReadingRun.start(book, 'Мой маршрут');
    final archive = _play(start, [
      'archiveFirst',
      'return',
      'keeper',
      'return',
      'depart',
      'board',
    ]);
    final keeper = _play(start, [
      'keeperFirst',
      'return',
      'archive',
      'return',
      'depart',
      'board',
    ]);
    for (final run in [archive, keeper]) {
      expect(
        run.choices.map((choice) => choice.id),
        containsAll(['deliver', 'stay', 'disembark']),
      );
      final ending = run.choose('deliver');
      expect(ending.scene.ending, true);
      final fullRead = ending.history
          .expand(ending.visibleParagraphs)
          .map((p) => p.text)
          .join(' ');
      expect(fullRead.split(RegExp(r'\s+')).length, greaterThan(1800));
      expect(
        run.book.quests.map(run.questStatus),
        everyElement(QuestStatus.completed),
      );
    }
    expect(archive.state['first'], 'archive');
    expect(keeper.state['first'], 'keeper');
    expect(archive.history[1].sceneId, 'archive');
    expect(keeper.history[1].sceneId, 'keeper');
  });

  test('departure lists visible remaining business and applies effects only after consent', () {
    final book = _station();
    final start = ReadingRun.start(book, 'Первое');
    final depart = start.choices.firstWhere((choice) => choice.id == 'depart');
    expect(start.unfinished(depart).map((quest) => quest.id), [
      'archive',
      'keeper',
    ]);
    expect(
      () => start.choose('depart'),
      throwsA(isA<DepartureConfirmationRequired>()),
    );
    expect(start.history, [start.head]);
    final oneQuest = _play(start, ['archiveFirst', 'return']);
    expect(oneQuest.unfinished(depart).map((quest) => quest.id), ['keeper']);
    final allQuests = _play(oneQuest, ['keeper', 'return']);
    expect(allQuests.unfinished(depart), isEmpty);
    expect(allQuests.choose('depart').scene.id, 'platform');
    final train = _play(start, ['depart', 'board']);
    expect(
      train.book.quests.map(train.questStatus),
      everyElement(QuestStatus.skipped),
    );
    expect(train.choices.first.lockedReason, isNotNull);
    expect(train.isAvailable(train.choices.first), isFalse);
    expect(train.choices.map((choice) => choice.id), isNot(contains('stay')));
    expect(train.choose('disembark').scene.ending, true);

    final hidden = _source(
      [
        _scene('start', [
          {
            'id': 'leave',
            'target': 'end',
            'label': 'Уйти',
            'leavesHub': 'here',
          },
        ]),
        _scene('end'),
      ],
      quests: [
        {
          'id': 'secret',
          'title': 'Скрытая разгадка',
          'hub': 'here',
          'visibleWhen': 'false',
          'completeWhen': 'false',
        },
        {
          'id': 'inactive',
          'title': 'Позже',
          'hub': 'here',
          'availableWhen': 'false',
          'completeWhen': 'false',
        },
      ],
    );
    final hiddenRun = ReadingRun.start(hidden, 'Тайна');
    expect(hiddenRun.unfinished(hiddenRun.choices.single), isEmpty);
    expect(hiddenRun.questStatus(hidden.quests.first), QuestStatus.hidden);
  });

  test('visited occurrences, branches and bookmarks preserve independent heads and anchors', () {
    final start = ReadingRun.start(_station(), 'Оригинал');
    final route = _play(start, ['archiveFirst', 'return', 'keeper', 'return']);
    final hallVisits = route.history
        .where((event) => event.sceneId == 'hall')
        .toList();
    expect(hallVisits.map((event) => event.id).toSet(), hasLength(3));
    final positioned = route.moveAnchor(
      ReadingAnchor(eventId: hallVisits[1].id, paragraph: 0, offset: 6.5),
    );
    final bookmark = positioned.bookmark('Вернуться сюда');
    final fork = positioned
        .fork(hallVisits.first.id, 'Иная линия')
        .choose('keeperFirst');
    expect(fork.history.first, same(start.head));
    expect(fork.state['facts.ticket'], false);
    expect(fork.parentRunId, positioned.id);
    expect(fork.splitEventId, start.head.id);
    expect(positioned.head.id, hallVisits.last.id);
    expect(positioned.name, 'Оригинал');
    expect(positioned.anchor.offset, 6.5);
    expect(bookmark.head.id, hallVisits[1].id);
    expect(bookmark.anchor.offset, 6.5);
    expect(bookmark.isBookmark, true);
    final local = BookCodec.readLocalSave(
      BookCodec.writeSave(bookmark),
      start.book,
    );
    expect(local.id, bookmark.id);
    expect(local.parentRunId, positioned.id);
    expect(local.splitEventId, hallVisits[1].id);
    expect(local.isBookmark, true);
    expect(local.anchor.offset, 6.5);
    expect(
      local.history.map((event) => event.id),
      bookmark.history.map((event) => event.id),
    );
  });

  test(
    'edit is bounded, preserves a checkpoint, and keeps replayable forks',
    () {
      final start = ReadingRun.start(_station(), 'Чит-меню');
      expect(() => start.edit({'trust': 6}), throwsFormatException);
      expect(() => start.edit({'first': 'keeper'}), throwsFormatException);
      expect(start.edit({'trust': 0}), same(start));
      final edited = start.edit({'trust': 3, 'facts.ticket': true});
      expect(edited.head.kind, EventKind.edit);
      expect(edited.head.sceneId, start.head.sceneId);
      expect(edited.head.previousId, start.head.id);
      expect(edited.checkpoints.single.eventId, start.head.id);
      expect(start.state['facts.ticket'], false);
      final restored = edited.openCheckpoint(
        edited.checkpoints.single,
        'До изменения',
      );
      expect(restored.state, start.state);
      expect(restored.checkpoints, isEmpty);
      expect(restored.history, [start.head]);
      expect(
        BookCodec.readLocalSave(
          BookCodec.writeSave(restored),
          start.book,
        ).state,
        start.state,
      );
      final read = BookCodec.readLocalSave(
        BookCodec.writeSave(edited),
        start.book,
      );
      expect(read.state, edited.state);
      expect(read.checkpoints.single.eventId, start.head.id);
    },
  );

  test(
    'portable formats replay ancestors and create independent import slots',
    () {
      final start = ReadingRun.start(_station(), 'Старт');
      final fork = _play(start, [
        'archiveFirst',
        'return',
      ]).fork(start.head.id, 'Ветка');
      final route = _play(fork, [
        'keeperFirst',
        'return',
        'depart',
        'board',
        'stay',
      ]);
      final bookFile = BookCodec.writeBook(start.book);
      final decoded = BookCodec.readBook(bookFile);
      expect(decoded.id, start.book.id);
      final save = BookCodec.writeSave(route);
      expect(() => BookCodec.preview(save), throwsFormatException);
      final imported = BookCodec.preview(save, library: [decoded]).runs.single;
      expect(imported.id, isNot(route.id));
      expect(imported.parentRunId, isNull);
      expect(imported.anchor.eventId, route.anchor.eventId);
      expect(
        imported.history.map((event) => event.id),
        route.history.map((event) => event.id),
      );

      final pack = BookCodec.writePack(start.book, [start, route]);
      final preview = BookCodec.preview(pack, library: [decoded]);
      expect(preview.book, same(decoded));
      expect(preview.runs, hasLength(2));
      expect(preview.runs.map((run) => run.head.sceneId), ['hall', 'witness']);
      expect(preview.runs.map((run) => run.id), isNot(contains(route.id)));
    },
  );

  test('rejects falsified event values, absent earlier events and revision conflicts', () {
    final route = ReadingRun.start(
      _station(),
      'Проверка',
    ).choose('archiveFirst');
    Map<String, dynamic> save() =>
        jsonDecode(utf8.decode(BookCodec.writeSave(route)))
            as Map<String, dynamic>;
    final invalidState = save();
    invalidState['events'][1]['state']['facts.ticket'] = false;
    final noAncestor = save();
    noAncestor['events'].removeAt(0);
    final invalidPosition = save()..['anchor']['eventId'] = 'missing';
    for (final value in [invalidState, noAncestor, invalidPosition]) {
      expect(
        () =>
            BookCodec.readLocalSave(utf8.encode(jsonEncode(value)), route.book),
        throwsFormatException,
      );
    }
    final a = _source([_scene('start')], title: 'Первая');
    final b = _source([_scene('start')], title: 'Другая');
    expect(
      () => BookCodec.preview(BookCodec.writeBook(a), library: [b]),
      throwsFormatException,
    );
    expect(
      () => BookCodec.writePack(a, [ReadingRun.start(b, 'Чужая редакция')]),
      throwsFormatException,
    );
  });

  test('cycles with escape pass; blocked branches report a state and path', () {
    final cycle = _source([
      _scene('start', [_choice('repeat', 'start'), _choice('finish', 'end')]),
      _scene('end'),
    ]);
    expect(BookValidator.validate(cycle).status, ValidationStatus.valid);
    final blocked = _source([
      _scene('start', [_choice('trap', 'loop'), _choice('finish', 'end')]),
      _scene('loop', [_choice('repeat', 'loop')]),
      _scene('end'),
    ]);
    final report = BookValidator.validate(blocked);
    expect(report.status, ValidationStatus.invalid);
    expect(report.sceneId, 'loop');
    expect(report.path, ['start', 'start/trap']);
    expect(report.state, isEmpty);
    expect(
      () => BookCodec.readBook(BookCodec.writeBook(blocked)),
      throwsFormatException,
    );
  });

  test(
    'the validator requires ordinary escape for every editable combination',
    () {
      final book = _source(
        [
          _scene('start', [
            _choice('finish', 'end', when: 'not facts.blocked'),
          ]),
          _scene('end'),
        ],
        variables: [
          {
            'id': 'facts.blocked',
            'label': 'Замок',
            'type': 'boolean',
            'initial': false,
            'editable': true,
          },
        ],
      );
      final report = BookValidator.validate(book);
      expect(report.status, ValidationStatus.invalid);
      expect(report.sceneId, 'start');
      expect(report.state, {'facts.blocked': true});
      expect(report.path.last, contains('Чит-правка'));
      expect(
        BookValidator.validate(book, stateBudget: 1).status,
        ValidationStatus.incomplete,
      );
      expect(
        BookValidator.validate(book, workBudget: 1).status,
        ValidationStatus.incomplete,
      );
    },
  );

  test('bounded numbers, enum comparisons and boolean precedence share runtime semantics', () {
    final book = _source(
      [
        _scene('start', [
          {
            'id': 'try',
            'target': 'start',
            'label': 'Попробовать',
            'effects': ['set phase = "train"', 'add trust 1000'],
          },
          _choice(
            'finish',
            'end',
            when: 'not (trust < 2) and phase == "train" or false',
          ),
        ]),
        _scene('end'),
      ],
      variables: [
        {
          'id': 'trust',
          'label': 'Доверие',
          'type': 'integer',
          'min': 0,
          'max': 2,
          'initial': 0,
          'editable': true,
        },
        {
          'id': 'phase',
          'label': 'Глава',
          'type': 'enumeration',
          'values': ['hall', 'train'],
          'initial': 'hall',
        },
      ],
    );
    expect(BookValidator.validate(book).isValid, true);
    final initial = ReadingRun.start(book, 'Проверка');
    expect(initial.choices.map((choice) => choice.id), ['try']);
    final updated = initial.choose('try');
    expect(updated.state, {'trust': 2, 'phase': 'train'});
    expect(updated.choose('finish').scene.ending, isTrue);
    expect(
      () => _source([
        _scene('start', [_choice('x', 'start', when: 'unknown()')]),
      ]),
      throwsFormatException,
    );
  });
}
