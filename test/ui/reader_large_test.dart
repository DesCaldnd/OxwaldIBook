import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ui/reader_view.dart';
import 'package:oxwaldibook/ui/styles.dart';

ReadingRun _scenario() {
  const scenes = 120;
  final book = BookCodec.readSource(
    utf8.encode(
      jsonEncode({
        'format': 1,
        'id': 'long-history',
        'title': 'Большая книга',
        'revision': '1.0.0',
        'author': 'Автор',
        'genre': 'Тест',
        'description': 'Проверка большой книги с длинным прохождением',
      }),
    ),
    utf8.encode(
      jsonEncode({
        'start': 'scene0',
        'scenes': [
          for (var scene = 0; scene < scenes; scene++)
            {
              'id': 'scene$scene',
              'title': 'Сцена ${scene + 1}',
              'paragraphs': [
                for (var paragraph = 0; paragraph < 14; paragraph++)
                  'Сцена $scene запись $paragraph. ' +
                      List.generate(
                        20,
                        (word) => 'Слово ${word + 1} на строке. ',
                      ).join(),
              ],
              'choices': [
                {
                  'id': 'next',
                  'label': 'Дальше',
                  'target': 'scene${(scene + 1) % scenes}',
                },
                {'id': 'end', 'label': 'Завершить', 'target': 'end'},
              ],
            },
          {
            'id': 'end',
            'title': 'Концовка',
            'ending': true,
            'paragraphs': ['Последняя страница.'],
          },
        ],
      }),
    ),
  );
  var run = ReadingRun.start(book, 'Длинное прохождение');
  for (var visit = 1; visit < 3500; visit++) {
    run = run.choose('next');
  }
  return run;
}

void main() {
  testWidgets(
    'resumes a 141,122-word book with 3,500 visits near the active end',
    (tester) async {
      final run = _scenario();
      final initialRss = ProcessInfo.currentRss;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(410, 790);
      addTearDown(tester.view.reset);
      final settings = ReadingSettings();
      late ReadingAnchor current;
      final start = ReadingAnchor(
        eventId: run.head.id,
        paragraph: 11,
        offset: 150,
      );
      final open = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderView(
                run: run,
                settings: settings,
                jump: start,
                togglePanels: () {},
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
      open.stop();
      expect(current.eventId, run.head.id);
      expect(current.paragraph, 11);
      expect(current.offset, closeTo(150, 45));

      final scroll = Stopwatch()..start();
      await tester.drag(
        find.byKey(const Key('reading-text')),
        const Offset(0, 310),
      );
      await tester.pumpAndSettle();
      scroll.stop();
      expect(current.paragraph, lessThan(11));

      final pinch = Stopwatch()..start();
      final left = await tester.startGesture(
        const Offset(145, 240),
        pointer: 1,
      );
      final right = await tester.startGesture(
        const Offset(265, 240),
        pointer: 2,
      );
      await left.moveBy(const Offset(-30, 0));
      await right.moveBy(const Offset(30, 0));
      await tester.pump();
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      pinch.stop();
      expect(settings.size, 30);
      expect(find.byType(RichText).evaluate().length, lessThan(24));

      final rssIncrease = ProcessInfo.currentRss - initialRss;
      if (const bool.fromEnvironment('OXIBOOK_BENCHMARK')) {
        // Includes Flutter widget-test scaffolding and native text layouts.
        print(
          'OxwaldIBook perf: resume=${open.elapsedMicroseconds / 1000}ms '
          'drag=${scroll.elapsedMicroseconds / 1000}ms '
          'pinch=${pinch.elapsedMicroseconds / 1000}ms '
          'process RSS delta=${(rssIncrease / 1048576).toStringAsFixed(1)}MiB',
        );
      }
    },
  );
}
