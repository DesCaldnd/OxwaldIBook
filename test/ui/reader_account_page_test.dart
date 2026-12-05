import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/ecosystem/reader_pulse_history.dart';
import 'package:oxwaldibook/ui/reader_account_page.dart';

const _sample = ReaderPulseTotals(
  readingSeconds: 3900,
  pagesRead: 72,
  booksFinished: 3,
  hasData: true,
);

Widget _screen({
  String userId = 'first-account',
  String? email,
  bool online = true,
  required Future<ReaderPulseTotals> Function() load,
}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: ReaderAccountPage(
        userId: userId,
        email: email,
        online: online,
        loadTotals: load,
        signOut: () async {},
      ),
    ),
  ),
);

void main() {
  testWidgets('loads real values, retries errors and reloads after reconnect', (
    tester,
  ) async {
    final first = Completer<ReaderPulseTotals>();
    var requests = 0;
    Future<ReaderPulseTotals> load() async =>
        ++requests == 1 ? first.future : _sample;
    await tester.pumpWidget(_screen(email: 'reader@example.test', load: load));
    expect(find.text('reader@example.test'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    first.completeError(StateError('test failure'));
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить статистику Pulse'), findsOneWidget);
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('1 ч 5 мин'), findsOneWidget);
    expect(find.text('72'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.pumpWidget(_screen(load: load, online: false));
    expect(find.text('OxwaldPass · без сети'), findsOneWidget);
    expect(find.text('72'), findsNothing);
    expect(requests, 2);
    await tester.pumpWidget(_screen(load: load));
    await tester.pumpAndSettle();
    expect(find.text('72'), findsOneWidget);
    expect(requests, 3);
  });

  testWidgets('discards an old profile response after its account changes', (
    tester,
  ) async {
    final oldRequest = Completer<ReaderPulseTotals>();
    final newRequest = Completer<ReaderPulseTotals>();
    await tester.pumpWidget(_screen(load: () => oldRequest.future));
    await tester.pumpWidget(
      _screen(userId: 'other-account', load: () => newRequest.future),
    );
    oldRequest.complete(_sample);
    await tester.pump();
    expect(find.text('other-account'), findsOneWidget);
    expect(find.text('72'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    newRequest.complete(
      const ReaderPulseTotals(
        readingSeconds: 0,
        pagesRead: 0,
        booksFinished: 0,
        hasData: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('За этот период данных пока нет.'), findsOneWidget);
    expect(find.text('72'), findsNothing);
  });
}
