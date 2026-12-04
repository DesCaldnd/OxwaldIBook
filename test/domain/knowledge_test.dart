import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';

const first = 'У входа стояла Лада. Позже она показала ключ.';
const late = 'В конце разговора Лада призналась, что ключ был подменён.';
const firstNote = 'Лада ждёт у входа.';
const keyNote = 'Лада показала ключ.';
const twist = 'Ключ подменён.';

Map<String, Object> _reveal(String card, String note, [String? after]) => {
  'card': card,
  'note': note,
  if (after != null) 'after': after,
};

Book _fixture({bool invalidMarker = false, bool invalidCard = false}) {
  final story = {
    'start': 'start',
    'variables': [
      {
        'id': 'facts.falseLead',
        'label': 'Слух',
        'initial': false,
        'type': 'boolean',
        'editable': true,
      },
    ],
    'cards': [
      {
        'id': 'lada',
        'name': 'Лада',
        'kind': 'character',
        'aliases': ['Ладе'],
      },
      {
        'id': 'other',
        'name': 'Другая Лада',
        'kind': 'character',
        'aliases': ['Лада'],
      },
      {'id': 'manor', 'name': 'Старая усадьба', 'kind': 'place'},
      {'id': 'secret', 'name': 'Склеп', 'kind': 'place'},
    ],
    'scenes': [
      {
        'id': 'start',
        'title': 'У входа',
        'paragraphs': [
          {
            'text': first,
            'recap': 'Вы встретили Ладу.',
            'recapAfter': 'Лада.',
            'reveals': [
              _reveal(
                invalidCard ? 'unknown' : 'lada',
                firstNote,
                invalidMarker ? 'несуществующий текст' : 'У входа стояла Лада',
              ),
              _reveal('lada', keyNote, 'показала ключ'),
            ],
          },
          {
            'text': 'Склеп упомянут только в слухе.',
            'when': 'facts.falseLead',
            'recap': 'Всплыл слух о склепе.',
            'reveals': [_reveal('secret', 'Склеп фигурирует в слухе.')],
          },
          {
            'text': late,
            'recap': 'Лада рассказала о подмене.',
            'reveals': [_reveal('lada', twist)],
          },
        ],
        'choices': [
          {
            'id': 'left',
            'label': 'К дому',
            'target': 'left',
            'recap': 'Вы отправились к усадьбе.',
            'reveals': [_reveal('manor', 'Путь ведёт к старой усадьбе.')],
          },
          {
            'id': 'right',
            'label': 'К реке',
            'target': 'right',
            'recap': 'Вы выбрали путь к реке.',
          },
        ],
      },
      {
        'id': 'left',
        'title': 'Усадьба',
        'paragraphs': ['Над воротами надпись «Старая усадьба».'],
        'ending': true,
      },
      {
        'id': 'right',
        'title': 'Берег',
        'recap': 'Вы вышли на берег.',
        'reveals': [_reveal('other', 'На берегу ждёт другая Лада.')],
        'paragraphs': ['Другая Лада ждёт на берегу.'],
        'ending': true,
      },
    ],
  };
  return BookCodec.readSource(
    utf8.encode(
      jsonEncode({
        'format': 1,
        'id': 'known',
        'revision': '1',
        'title': 'У входа',
        'author': 'Автор',
        'description': 'Проверка знаний во времени',
      }),
    ),
    utf8.encode(jsonEncode(story)),
  );
}

ReadingRun _at(ReadingRun run, int paragraph, int offset, {String? event}) =>
    run.moveAnchor(
      ReadingAnchor(
        eventId: event ?? run.head.id,
        paragraph: paragraph,
        offset: offset.toDouble(),
      ),
    );

Iterable<String> _notes(KnownCard? card) =>
    card?.notes.map((note) => note.text) ?? const [];

void main() {
  test('heading, position and mention cannot expose later prose', () {
    final run = ReadingRun.start(_fixture(), 'Чтение');
    expect(run.recap(), isEmpty);
    expect(run.learnedCards(), isEmpty);
    expect(run.cardForWord('Лада'), isNull);

    final firstMention = first.indexOf('Лада');
    final card = run.cardAt(
      first,
      firstMention + 'Лада'.length - 1,
      paragraph: 0,
    );
    expect(card?.displayName, 'Лада');
    expect(_notes(card), [firstNote]);
    expect(run.cardAt(first, firstMention + 4, paragraph: 0), isNull);
    expect(run.cardAt('Лада в другом тексте', 0, paragraph: 1), isNull);

    final middle = _at(run, 0, first.length);
    expect(middle.recap().map((entry) => entry.text), ['Вы встретили Ладу.']);
    expect(_notes(middle.cardForWord('ЛАДА')), [firstNote, keyNote]);
    expect(middle.cardAt('неЛада рядом', 3), isNull);
    expect(middle.cardForWord('Лада рядом'), isNull);
    expect(_notes(_at(run, 1, 0).cardForWord('Ладе')), [firstNote, keyNote]);
    expect(_notes(_at(run, 1, late.length).cardForWord('Лада')), [
      firstNote,
      keyNote,
      twist,
    ]);
  });

  test(
    'branch divergence, ambiguous names and past visit limits are isolated',
    () {
      final root = ReadingRun.start(_fixture(), 'Оригинал');
      final left = root.choose('left');
      final right = left.fork(root.head.id, 'Ответвление').choose('right');

      expect(
        left.recap().map((entry) => entry.text).last,
        'Вы отправились к усадьбе.',
      );
      expect(
        right.recap().map((entry) => entry.text),
        contains('Вы выбрали путь к реке.'),
      );
      expect(
        right.recap().map((entry) => entry.text),
        isNot(contains('Вы отправились к усадьбе.')),
      );
      expect(
        right.learnedCards().map((entry) => entry.card.id),
        isNot(contains('manor')),
      );
      expect(right.cardForWord('Лада'), isNull);
      expect(right.cardForWord('Другая Лада')?.card.id, 'other');

      final previous = right.cardAt(
        first,
        first.indexOf('Лада'),
        throughEventId: root.head.id,
        paragraph: 0,
      );
      expect(previous?.card.id, 'lada');
      expect(_notes(previous), [firstNote]);
      final phrase = left.visibleParagraphs(left.head).first.text;
      final place = left.cardAt(
        phrase,
        phrase.indexOf('усадьба') + 'усадьба'.length - 1,
        paragraph: 0,
      );
      expect(place?.card.kind, StoryCardKind.place);
      expect(place?.displayName, 'Старая усадьба');

      final restored = BookCodec.preview(
        BookCodec.writePack(left.book, [left, right]),
      ).runs;
      expect(restored.first.cardForWord('Старая усадьба')?.card.id, 'manor');
      expect(restored.last.cardForWord('Старая усадьба'), isNull);
      expect(restored.last.cardForWord('Лада'), isNull);
    },
  );

  test('cheat cannot unlock unseen knowledge from either visit snapshot', () {
    final root = ReadingRun.start(_fixture(), 'Путь');
    final position = _at(root, 0, first.indexOf('Лада') + 4);
    final edited = position.edit({'facts.falseLead': true});
    expect(edited.head.kind, EventKind.edit);
    expect(
      edited.visibleParagraphs(edited.head).map((p) => p.text),
      contains('Склеп упомянут только в слухе.'),
    );
    final acrossEdit = _at(edited, 2, late.length);
    expect(_notes(acrossEdit.cardForWord('Лада')), [firstNote]);
    expect(acrossEdit.cardForWord('Склеп'), isNull);
    expect(acrossEdit.recap(), isEmpty);
    final afterChoice = acrossEdit.choose('right');
    expect(
      afterChoice.learnedCards().map((card) => card.card.id),
      isNot(contains('secret')),
    );
    expect(
      afterChoice
          .learnedCards()
          .expand((card) => card.notes)
          .map((note) => note.text),
      isNot(contains(twist)),
    );
    expect(
      afterChoice.recap().map((entry) => entry.text),
      contains('Вы выбрали путь к реке.'),
    );
    final saved = BookCodec.readLocalSave(
      BookCodec.writeSave(acrossEdit),
      root.book,
    );
    expect(_notes(saved.cardForWord('Лада')), [firstNote]);
    expect(saved.cardForWord('Склеп'), isNull);
  });

  test('author references fail on unknown cards and misplaced markers', () {
    expect(() => _fixture(invalidCard: true), throwsFormatException);
    expect(() => _fixture(invalidMarker: true), throwsFormatException);
  });

  test('bundled revision upgrade leaves old books and saves readable', () {
    final old = BookCodec.readBook(
      File('assets/station-v1.0.0.oxibook').readAsBytesSync(),
    );
    final current = BookCodec.readBook(
      File('assets/station.oxibook').readAsBytesSync(),
    );
    expect(old.id, current.id);
    expect(old.revision, '1.0.0');
    expect(current.revision, '1.1.0');
    expect(old.cards, isEmpty);
    expect(
      current.cards.values.map((card) => card.kind),
      containsAll(StoryCardKind.values),
    );

    final oldRun = ReadingRun.start(
      old,
      'Старое прохождение',
    ).choose('archiveFirst');
    final saved = BookCodec.writeSave(oldRun);
    final restored = BookCodec.preview(
      saved,
      library: [current, old],
    ).runs.single;
    expect(restored.book, old);
    expect(restored.head.sceneId, 'archive');
    expect(restored.learnedCards(), isEmpty);
    expect(restored.recap(), isEmpty);
    expect(
      () => BookCodec.preview(saved, library: [current]),
      throwsFormatException,
    );

    final newRun = ReadingRun.start(current, 'Новая станция');
    final paragraph = newRun.visibleParagraphs(newRun.head)[1].text;
    final note = newRun.cardAt(
      paragraph,
      paragraph.indexOf('Вере. Лично. Через станцию'),
      paragraph: 1,
    );
    expect(note?.card.id, 'vera');
    expect(note?.displayName, 'Вере');
  });
}
