import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ui/reader_view.dart';
import 'package:oxwaldibook/ui/styles.dart';

ReadingRun _longRun() {
  final paragraphs = List.generate(
    400,
    (index) =>
        'Запись ${index + 1}. ' +
        List.generate(32, (word) => 'Слово ${word + 1} на строке. ').join(),
  );
  final book = BookCodec.readSource(
    utf8.encode(
      jsonEncode({
        'format': 1,
        'id': 'long-test',
        'title': 'Большая книга',
        'revision': '1.0.0',
        'author': 'Автор',
        'genre': 'Тест',
        'description': 'Проверка позиции на длинном тексте',
      }),
    ),
    utf8.encode(
      jsonEncode({
        'start': 'chapter',
        'scenes': [
          {
            'id': 'chapter',
            'title': 'Глава',
            'ending': true,
            'paragraphs': paragraphs,
          },
        ],
      }),
    ),
  );
  return ReadingRun.start(book, 'Проверка');
}

void main() {
  testWidgets('keeps the focal line across a pinch deep into a long book', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(410, 790);
    addTearDown(tester.view.reset);
    final run = _longRun();
    final settings = ReadingSettings();
    final start = ReadingAnchor(
      eventId: run.head.id,
      paragraph: 220,
      offset: 280,
    );
    late ReadingAnchor current;
    var toggles = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ReaderView(
              run: run,
              settings: settings,
              jump: start,
              togglePanels: () => toggles++,
              changeFont: (size) => setState(() => settings.size = size),
              anchorChanged: (position) => current = position,
              choose: (_) {},
              fork: (_) {},
              openMap: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(current.paragraph, 220);
    expect(current.offset, closeTo(280, 45));
    expect(find.byType(RichText).evaluate().length, lessThan(20));

    const focus = Offset(205, 240);
    final focalText = tester
        .renderObjectList<RenderParagraph>(find.byType(RichText))
        .firstWhere(
          (paragraph) => (Offset.zero & paragraph.size).contains(
            paragraph.globalToLocal(focus),
          ),
        );
    final source = focalText.text.toPlainText();
    final offset = focalText
        .getPositionForOffset(focalText.globalToLocal(focus))
        .offset;
    expect(offset, lessThan(source.length));
    double characterY(RenderParagraph paragraph) => paragraph
        .localToGlobal(
          Offset(
            0,
            paragraph
                .getBoxesForSelection(
                  TextSelection(baseOffset: offset, extentOffset: offset + 1),
                )
                .first
                .toRect()
                .center
                .dy,
          ),
        )
        .dy;
    final before = characterY(focalText);
    final left = await tester.startGesture(const Offset(145, 240), pointer: 1);
    final right = await tester.startGesture(const Offset(265, 240), pointer: 2);
    await left.moveBy(const Offset(-30, 0));
    await right.moveBy(const Offset(30, 0));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pumpAndSettle();

    final after = characterY(
      tester
          .renderObjectList<RenderParagraph>(find.byType(RichText))
          .singleWhere((paragraph) => paragraph.text.toPlainText() == source),
    );
    expect(settings.size, 30);
    expect(toggles, 0);
    expect(after, closeTo(before, 30));
  });
}
