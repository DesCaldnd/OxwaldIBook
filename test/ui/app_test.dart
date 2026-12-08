import 'dart:convert';
import 'dart:io' show File, Platform;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ecosystem/reader_account.dart';
import 'package:oxwaldibook/platform/reader_platform.dart';
import 'package:oxwaldibook/ui/app.dart';

const _channel = MethodChannel('ru.oxwald.oxwaldibook/reader');
const _recap = 'На чём я остановился';
const _miraParagraph =
    'Мира взяла лампу. Затем Мира заглянула в журнал и нашла код «Янтарь». '
    'Под конец Мира закрыла журнал.';

Map<String, Object?> _externalBook() => {
  'name': 'received.fb2',
  'mimeType': 'application/x-fictionbook+xml',
  'bytes': Uint8List.fromList(
    utf8.encode('''
<FictionBook>
  <description><title-info><book-title>Внешняя книга</book-title></title-info></description>
  <body><section><title><p>Чтение</p></title>
  <p>Текст из внешнего приложения.</p></section></body>
</FictionBook>
'''),
  ),
};

Uint8List _storyBook({String revision = '1.0.0', bool graphChoices = false}) {
  final book = BookCodec.readSource(
    utf8.encode(
      jsonEncode({
        'format': 1,
        'id': 'test-context',
        'revision': revision,
        'title': 'Книга для карточек',
        'author': 'Автор',
        'description': 'Развилка с разными свидетельствами',
      }),
    ),
    utf8.encode(
      jsonEncode({
        'start': 'hall',
        'variables': [
          {
            'id': 'trust',
            'type': 'integer',
            'label': 'Доверие',
            'initial': 0,
            'min': 0,
            'max': 3,
          },
        ],
        'cards': [
          {
            'id': 'mira',
            'kind': 'character',
            'name': 'Мира из Северного Дома',
            'aliases': ['Мира'],
          },
          {'id': 'court', 'kind': 'place', 'name': 'Старый двор'},
        ],
        'scenes': [
          {
            'id': 'hall',
            'title': 'Развилка',
            'recap': 'Вы подошли к развилке.',
            'reveals': [
              {'card': 'mira', 'note': 'Мира ждёт у входа.'},
              {'card': 'court', 'note': 'Двор находится за воротами.'},
            ],
            'paragraphs': [
              {
                'text': _miraParagraph,
                'recap': 'В журнале обнаружен код «Янтарь».',
                'recapAfter': 'нашла код «Янтарь»',
                'reveals': [
                  {
                    'card': 'mira',
                    'note': 'У Миры есть лампа.',
                    'after': 'взяла лампу',
                  },
                  {
                    'card': 'mira',
                    'note': 'Мира знает код «Янтарь».',
                    'after': 'нашла код «Янтарь»',
                  },
                ],
              },
              'Старый двор пустел. Вдоль стены шелестели листья.',
            ],
            'choices': [
              {
                'id': 'east',
                'label': 'Идти на восток',
                'target': 'east',
                'effects': ['set trust 1'],
              },
              {
                'id': 'west',
                'label': 'Идти на запад',
                'target': 'west',
                'effects': ['set trust 2'],
              },
              if (graphChoices)
                {
                  'id': 'ask',
                  'label': 'Расспросить Миру',
                  'target': 'east',
                  'effects': ['set trust 3'],
                },
            ],
          },
          {
            'id': 'east',
            'title': 'Восточная башня',
            'recap': 'Восточный след — медный ключ.',
            'reveals': [
              {'card': 'mira', 'note': 'Мира нашла медный ключ.'},
            ],
            'paragraphs': ['Мира слышит шаги в башне.'],
            'choices': [
              {'id': 'bridge', 'label': 'К мосту', 'target': 'bridge'},
              if (graphChoices) ...[
                {
                  'id': 'secret-path',
                  'label': 'Открыть скрытый тоннель',
                  'target': 'secret',
                  'visibleWhen': 'false',
                },
                {
                  'id': 'closed-path',
                  'label': 'Открыть закрытый тоннель',
                  'target': 'secret',
                  'when': 'false',
                  'lockedReason': 'Проход закрыт',
                },
              ],
            ],
          },
          {
            'id': 'west',
            'title': 'Западные ворота',
            'recap': 'Западный след — серебряная печать.',
            'reveals': [
              {'card': 'mira', 'note': 'Мира нашла серебряную печать.'},
            ],
            'paragraphs': ['Мира остановилась у ворот.'],
            'choices': [
              {'id': 'bridge', 'label': 'К мосту', 'target': 'bridge'},
            ],
          },
          {
            'id': 'bridge',
            'title': 'Мост',
            'ending': true,
            'recap': 'Вы перешли мост.',
            'paragraphs': ['Мира перешла реку.'],
          },
          if (graphChoices)
            {
              'id': 'secret',
              'title': 'Подземный архив',
              'ending': true,
              'paragraphs': ['Сюжет закрытой сцены.'],
            },
        ],
      }),
    ),
  );
  return BookCodec.writeBook(book);
}

Future<void> _openContextBook(
  WidgetTester tester, {
  bool graphChoices = false,
}) async {
  final platform = _Platform()
    ..picked = {
      'name': 'story.oxibook',
      'bytes': _storyBook(graphChoices: graphChoices),
    };
  await _launch(tester, platform);
  await _tap(tester, 'Добавить в библиотеку');
  await _waitForIo(
    tester,
    () => find.textContaining('Редакция').evaluate().isNotEmpty,
  );
  await _tap(tester, 'Добавить');
  await _tap(tester, 'Читать →');
}

Future<void> _pressName(WidgetTester tester, String prose, int offset) async {
  final label = find.text(prose);
  await tester.ensureVisible(label);
  await tester.pumpAndSettle();
  final rich = find.descendant(of: label, matching: find.byType(RichText));
  final paragraph = tester.renderObject<RenderParagraph>(rich);
  final rect = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      )
      .single
      .toRect();
  await tester.longPressAt(paragraph.localToGlobal(rect.center));
  await tester.pumpAndSettle();
}

Finder _dialogText(String label) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(label));

class _TabAccount extends ReaderAccount {
  String? _currentUser = 'first-account';

  @override
  bool get restoring => false;
  @override
  bool get isAuthenticated => _currentUser != null;
  @override
  String? get userId => _currentUser;
  @override
  Future<void> restore() async {}

  void switchAccount(String? userId) {
    _currentUser = userId;
    notifyListeners();
  }

  @override
  Future<void> signOut() async => switchAccount(null);
}

class _Platform {
  String? state;
  bool failLoad = false;
  bool failSave = false;
  Map<String, Object?>? picked;
  final externalOpens = <Map<String, Object?>>[];
  final externalContent = <String, Map<String, Object?>>{};
  final objects = <String, Uint8List>{};
  String? exportedName;
  Uint8List? exportedBytes;
  String? _legacyOwner;
  final calls = <MethodCall>[];

  void receiveExternalFile(String id, String uri, Map<String, Object?> file) {
    externalContent[uri] = file;
    externalOpens.add({'id': id, 'uri': uri, 'mimeType': file['mimeType']});
  }

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'claimReaderAccount':
              final owner = call.arguments as String;
              return (_legacyOwner ??= owner) == owner;
            case 'loadState':
              if (failLoad) throw PlatformException(code: 'io');
              return state;
            case 'saveState':
              if (failSave) throw PlatformException(code: 'io');
              state = call.arguments as String;
            case 'loadReaderFile':
              return objects[call.arguments as String];
            case 'saveReaderFile':
              final request = call.arguments as Map;
              objects[request['key'] as String] =
                  request['contents'] as Uint8List;
            case 'cleanupReaderFiles':
              final keep = call.arguments as List;
              objects.removeWhere(
                (key, _) => !key.startsWith('account-') && !keep.contains(key),
              );
            case 'cleanupScopedReaderFiles':
              final request = call.arguments as Map;
              final scope = request['scope'] as String;
              final keep = request['keys'] as List;
              objects.removeWhere(
                (key, _) => key.startsWith(scope) && !keep.contains(key),
              );
            case 'openFile':
              return picked;
            case 'takeExternalOpen':
              return externalOpens.firstOrNull;
            case 'finishExternalOpen':
              if (externalOpens.firstOrNull?['id'] == call.arguments) {
                externalOpens.removeAt(0);
              }
            case 'readExternalContent':
              return externalContent[(call.arguments as Map)['uri']];
            case 'saveFile':
              final request = call.arguments as Map;
              exportedName = request['name'] as String;
              exportedBytes = request['bytes'] as Uint8List;
              return true;
          }
          return null;
        });
  }

  Map<String, dynamic> get prefs =>
      (jsonDecode(state!) as Map)['settings'] as Map<String, dynamic>;

  List<dynamic> get slots => (jsonDecode(state!) as Map)['runs'] as List;

  Map<String, dynamic> readSlot(dynamic slot) =>
      jsonDecode(utf8.decode(objects[slot['key']]!)) as Map<String, dynamic>;

  Map<String, dynamic> get activeSlot {
    final snapshot = jsonDecode(state!) as Map;
    final active = snapshot['active'];
    for (final slot in slots) {
      final run = readSlot(slot);
      if (run['runId'] == active) {
        return {...run, 'anchor': slot['position'] ?? run['anchor']};
      }
    }
    throw StateError('No active slot');
  }

  List<dynamic> arguments(String name) => calls
      .where((call) => call.method == name)
      .map((call) => call.arguments)
      .toList();
}

Future<void> _launch(
  WidgetTester tester,
  _Platform platform, {
  ReaderAccount? account,
  bool expectLoadFailure = false,
}) async {
  platform.install();
  tester.view.reset();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(410, 790);
  addTearDown(tester.view.reset);
  final heading = expectLoadFailure
      ? 'Не удалось загрузить библиотеку'
      : 'Библиотека';
  await tester.runAsync(() async {
    await tester.pumpWidget(
      account == null
          ? const OxwaldIBookApp.localTesting()
          : OxwaldIBookApp(account: account),
    );
    for (var i = 0; i < 30 && find.text(heading).evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
  expect(find.text(heading), findsOneWidget);
}

Future<void> _tap(WidgetTester tester, String text) async {
  final labels = find.text(text);
  final reader = find.descendant(
    of: find.byKey(const Key('reading-text')),
    matching: find.byType(Scrollable),
  );
  if (labels.evaluate().isEmpty && reader.evaluate().isNotEmpty) {
    await tester.scrollUntilVisible(labels, 220, scrollable: reader);
  }
  final label = labels.first;
  await tester.ensureVisible(label);
  await tester.pumpAndSettle();
  await tester.tap(label);
  await tester.pumpAndSettle();
}

Future<void> _showPanels(WidgetTester tester) async {
  await tester.tapAt(const Offset(5, 280));
  await tester.pumpAndSettle();
  expect(find.text('OxwaldIBook'), findsOneWidget);
}

Future<void> _waitForIo(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 50 && !done(); attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
  expect(done(), isTrue);
}

Future<void> _waitForGoldenHeaderIcon(WidgetTester tester) async {
  final icon = find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is Image && widget.width == 32 && widget.height == 32,
    ),
    matching: find.byType(RawImage),
  );
  await _waitForIo(
    tester,
    () => icon.evaluate().any(
      (element) => (element.widget as RawImage).image != null,
    ),
  );
}

void main() {
  testWidgets('Account sign-out keeps local saves scoped to their owner', (
    tester,
  ) async {
    final account = _TabAccount();
    addTearDown(account.dispose);
    final platform = _Platform();
    await _launch(tester, platform, account: account);
    await _tap(tester, 'Продолжить →');
    await _tap(tester, 'Осмотреть архив →');
    await tester.pump(const Duration(milliseconds: 500));
    await _waitForIo(
      tester,
      () => platform.state != null && platform.activeSlot['events'].length == 2,
    );
    final saved = platform.activeSlot;
    await _showPanels(tester);
    await _tap(tester, 'Сохранения');
    expect(find.text('Ввести ключ восстановления'), findsNothing);
    expect(find.text('Синхронизация сохранений'), findsNothing);
    await _tap(tester, 'Аккаунт');
    expect(find.text('first-account'), findsOneWidget);
    expect(find.text('OxwaldPass · без сети'), findsOneWidget);
    await _tap(tester, 'Синхронизация сохранений');
    expect(find.text('Подключить впервые'), findsOneWidget);
    expect(find.text('Ввести ключ восстановления'), findsOneWidget);
    await _tap(tester, 'Синхронизация сохранений');
    await _tap(tester, 'Выйти из OxwaldPass');
    expect(find.text('Выйти из OxwaldPass?'), findsOneWidget);
    await _tap(tester, 'Отмена');
    expect(find.text('first-account'), findsOneWidget);
    await _tap(tester, 'Выйти из OxwaldPass');
    await _tap(tester, 'Выйти');
    await _waitForIo(
      tester,
      () => find.text('Войти через OxwaldPass').evaluate().isNotEmpty,
    );
    expect(find.text('Войти через OxwaldPass'), findsOneWidget);
    expect(find.text('first-account'), findsNothing);
    expect(find.text('Статистика Pulse'), findsNothing);
    expect(platform.activeSlot['runId'], saved['runId']);
    expect(platform.activeSlot['head'], saved['head']);

    await tester.runAsync(() async {
      account.switchAccount('second-account');
      await tester.pump();
    });
    await _waitForIo(
      tester,
      () => find.text('Библиотека').evaluate().isNotEmpty,
    );
    expect(find.text('Зал ожидания'), findsOneWidget);
    expect(find.text('Станционный архив'), findsNothing);

    await tester.runAsync(() async {
      account.switchAccount('first-account');
      await tester.pump();
    });
    await _waitForIo(
      tester,
      () => find.text('Библиотека').evaluate().isNotEmpty,
    );
    expect(find.text('Станционный архив'), findsOneWidget);
    expect(platform.activeSlot['runId'], saved['runId']);
    expect(platform.activeSlot['head'], saved['head']);
  });

  testWidgets(
    'existing library and reader appearance matches the baseline',
    (tester) async {
      await _launch(tester, _Platform());
      await _waitForGoldenHeaderIcon(tester);
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('goldens/library.png'),
      );
      await _tap(tester, 'Продолжить →');
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('goldens/reader.png'),
      );
    },
    skip: !Platform.isLinux,
    tags: 'linux-golden',
  );

  testWidgets('a cold external FB2 opens directly after loading the library', (
    tester,
  ) async {
    final platform = _Platform()
      ..receiveExternalFile(
        '00000000-0000-0000-0000-000000000001',
        'content://reader.test/books/test',
        _externalBook(),
      );
    platform.install();
    await tester.runAsync(() async {
      await tester.pumpWidget(const OxwaldIBookApp.localTesting());
    });
    await _waitForIo(tester, () => platform.state != null);
    expect(find.text('Текст из внешнего приложения.'), findsOneWidget);
    expect(platform.activeSlot['bookId'], startsWith('fb2-'));
  });

  testWidgets('a replayed cold book pack never imports its progress twice', (
    tester,
  ) async {
    final book = BookCodec.readBook(_storyBook());
    final run = ReadingRun.start(book, 'Из другого приложения');
    const requestId = '00000000-0000-0000-0000-000000000002';
    const uri = 'content://reader.test/books/pack';
    final platform = _Platform()
      ..receiveExternalFile(requestId, uri, {
        'name': 'received.oxibookpack',
        'bytes': BookCodec.writePack(book, [run]),
      });
    platform.install();
    await tester.runAsync(() async {
      await tester.pumpWidget(const OxwaldIBookApp.localTesting());
    });
    await _waitForIo(
      tester,
      () => find.text('Добавить в библиотеку').evaluate().isNotEmpty,
    );
    expect(find.text('Из другого приложения'), findsOneWidget);
    await _tap(tester, 'Добавить');
    await _waitForIo(tester, () => platform.externalOpens.isEmpty);
    expect(find.text('Сохранения'), findsWidgets);
    expect(
      platform.slots.map(platform.readSlot).map((slot) => slot['bookId']),
      contains(book.id),
    );
    final imported = platform.slots.length;
    await tester.pumpWidget(const SizedBox.shrink());
    platform.externalOpens.add({'id': requestId, 'uri': uri});
    platform.externalContent.clear();
    await _launch(tester, platform);
    await _waitForIo(tester, () => platform.externalOpens.isEmpty);
    expect(platform.arguments('readExternalContent'), [
      {'uri': uri},
    ]);
    expect(platform.slots, hasLength(imported));
    expect(_dialogText('Добавить в библиотеку'), findsNothing);
  });

  testWidgets(
    'existing landscape library and night reader match baseline',
    (tester) async {
      await _launch(tester, _Platform());
      tester.view.physicalSize = const Size(790, 410);
      await tester.pumpAndSettle();
      await _waitForGoldenHeaderIcon(tester);
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('goldens/landscape-library.png'),
      );
      await _tap(tester, 'Продолжить →');
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('goldens/landscape-night-reader.png'),
      );
    },
    skip: !Platform.isLinux,
    tags: 'linux-golden',
  );

  testWidgets(
    'a running reader handles the SDK action link through its file grant',
    (tester) async {
      const uri = 'content://reader.test/books/test';
      final platform = _Platform()..externalContent[uri] = _externalBook();
      await _launch(tester, platform);
      final payload = base64UrlEncode(utf8.encode(jsonEncode({'uri': uri})));
      platform.externalOpens.add({
        'id': '00000000-0000-0000-0000-000000000003',
        'link': 'oxwald-ibook://action/ibook.import_book?payload=$payload',
      });
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('externalOpenAvailable'),
        ),
        null,
      );
      await _waitForIo(tester, () => platform.state != null);
      expect(find.text('Текст из внешнего приложения.'), findsOneWidget);
      expect(platform.arguments('readExternalContent'), [
        {'uri': uri},
      ]);
    },
  );
  testWidgets(
    'character and place cards use exact prose and the pressed position',
    (tester) async {
      await _openContextBook(tester);
      final semantics = tester.ensureSemantics();
      await _pressName(tester, _miraParagraph, 1);
      expect(_dialogText('Мира'), findsOneWidget);
      expect(find.bySemanticsLabel('Мира из Северного Дома'), findsNothing);
      expect(_dialogText('Мира ждёт у входа.'), findsOneWidget);
      expect(_dialogText('У Миры есть лампа.'), findsNothing);
      expect(find.bySemanticsLabel('Мира знает код «Янтарь».'), findsNothing);
      semantics.dispose();
      await _tap(tester, 'Закрыть');
      expect(find.text('OxwaldIBook'), findsNothing);

      final second = _miraParagraph.indexOf('Мира', 2);
      await _pressName(tester, _miraParagraph, second + 1);
      expect(_dialogText('У Миры есть лампа.'), findsOneWidget);
      expect(_dialogText('Мира знает код «Янтарь».'), findsNothing);
      await _tap(tester, 'Закрыть');

      final last = _miraParagraph.lastIndexOf('Мира');
      await _pressName(tester, _miraParagraph, last + 1);
      expect(_dialogText('Мира знает код «Янтарь».'), findsOneWidget);
      await _tap(tester, 'Закрыть');

      await _pressName(
        tester,
        'Старый двор пустел. Вдоль стены шелестели листья.',
        8,
      );
      expect(_dialogText('Старый двор'), findsOneWidget);
      expect(_dialogText('Двор находится за воротами.'), findsOneWidget);
      await _tap(tester, 'Закрыть');

      await _pressName(
        tester,
        _miraParagraph,
        _miraParagraph.indexOf('журнал') + 2,
      );
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('OxwaldIBook'), findsNothing);
    },
  );

  testWidgets(
    'recap and character knowledge remain separate across an earlier fork',
    (tester) async {
      await _openContextBook(tester);
      await _showPanels(tester);
      await _tap(tester, 'Полка');
      await _tap(tester, _recap);
      expect(_dialogText('Вы подошли к развилке.'), findsOneWidget);
      expect(_dialogText('В журнале обнаружен код «Янтарь».'), findsNothing);
      await _tap(tester, 'Закрыть');
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Идти на восток →');
      await _tap(tester, 'К мосту →');
      await _pressName(tester, 'Мира перешла реку.', 1);
      expect(_dialogText('Мира нашла медный ключ.'), findsOneWidget);
      expect(_dialogText('Мира нашла серебряную печать.'), findsNothing);
      await _tap(tester, 'Закрыть');
      await _tap(tester, 'Посмотреть пройденный путь');
      await _tap(tester, 'Развилка');
      await _tap(tester, 'Продолжить отсюда');
      await _tap(tester, 'Создать ветку');
      await _pressName(tester, _miraParagraph, 1);
      expect(_dialogText('Мира нашла медный ключ.'), findsNothing);
      await _tap(tester, 'Закрыть');
      await _tap(tester, 'Идти на запад →');
      await _tap(tester, 'К мосту →');
      await _pressName(tester, 'Мира перешла реку.', 1);
      expect(_dialogText('Мира нашла серебряную печать.'), findsOneWidget);
      expect(_dialogText('Мира нашла медный ключ.'), findsNothing);
      await _tap(tester, 'Закрыть');

      await _tap(tester, 'Посмотреть пройденный путь');
      expect(find.text('Развилка'), findsOneWidget);
      expect(find.text('Мост'), findsOneWidget);
      final currentNode = find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.text('Вы здесь'),
      );
      await tester.tap(currentNode);
      await tester.pumpAndSettle();
      await _tap(tester, 'Вернуться к чтению');

      await _showPanels(tester);
      await _tap(tester, 'Полка');
      await _tap(tester, _recap);
      expect(_dialogText('Западный след — серебряная печать.'), findsOneWidget);
      expect(_dialogText('Восточный след — медный ключ.'), findsNothing);
      await _tap(tester, 'Закрыть');
      expect(find.byKey(const Key('reading-text')), findsNothing);
      await _tap(tester, 'Сохранения');
      final east = find.widgetWithText(ListTile, 'Мост');
      await tester.tap(
        find.descendant(of: east, matching: find.byTooltip(_recap)),
      );
      await tester.pumpAndSettle();
      expect(_dialogText('Вы подошли к развилке.'), findsOneWidget);
      expect(_dialogText('Восточный след — медный ключ.'), findsOneWidget);
      expect(_dialogText('Западный след — серебряная печать.'), findsNothing);
      expect(find.byKey(const Key('reading-text')), findsNothing);
    },
  );

  testWidgets(
    'immersive reader toggles panels on taps but not drags, pinch, or choices',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      expect(find.text('OxwaldIBook'), findsNothing);
      expect(platform.arguments('setImmersive').last, true);

      await tester.drag(
        find.byKey(const Key('reading-text')),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();
      expect(find.text('OxwaldIBook'), findsNothing);

      final a = await tester.startGesture(const Offset(160, 105), pointer: 1);
      final b = await tester.startGesture(const Offset(250, 105), pointer: 2);
      await a.moveBy(const Offset(-30, 0));
      await b.moveBy(const Offset(30, 0));
      await tester.pump();
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(tester, () => platform.state != null);
      expect(platform.prefs['size'], greaterThan(20));
      expect(find.text('OxwaldIBook'), findsNothing);

      await _showPanels(tester);
      expect(platform.arguments('setImmersive').last, false);
      await tester.tapAt(const Offset(5, 280));
      await tester.pumpAndSettle();
      expect(find.text('OxwaldIBook'), findsNothing);

      await _tap(tester, 'Осмотреть архив →');
      expect(find.text('Станционный архив'), findsOneWidget);
      expect(find.text('OxwaldIBook'), findsNothing);
    },
  );

  testWidgets(
    'cancels hub departure, then confirms it and creates an independent fork',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Сесть в поезд →');
      expect(find.text('Уехать со станции?'), findsOneWidget);
      expect(find.textContaining('• Осмотреть архив'), findsOneWidget);
      expect(
        find.textContaining('• Поговорить со смотрителем'),
        findsOneWidget,
      );
      await _tap(tester, 'Остаться');
      expect(find.text('Платформа в тумане'), findsNothing);
      await _tap(tester, 'Сесть в поезд →');
      await _tap(tester, 'Всё равно уехать');
      expect(find.text('Платформа в тумане'), findsOneWidget);
      await _tap(tester, 'Войти в вагон →');
      final locked = find.textContaining('Нужен билет из станционного архива');
      if (locked.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          locked,
          220,
          scrollable: find.byType(Scrollable),
        );
      }
      expect(locked, findsOneWidget);
      await _tap(tester, 'Сойти у реки →');
      expect(find.text('Рассвет у реки'), findsOneWidget);

      await _tap(tester, 'Посмотреть пройденный путь');
      await _tap(tester, 'Зал ожидания');
      await _tap(tester, 'Продолжить отсюда');
      await _tap(tester, 'Создать ветку');
      await _tap(tester, 'Осмотреть архив →');
      await _showPanels(tester);
      await _tap(tester, 'Сохранения');
      expect(find.text('Первое прохождение'), findsOneWidget);
      expect(find.text('Ветка 2'), findsOneWidget);
      expect(find.textContaining('Рассвет у реки'), findsOneWidget);
      expect(find.textContaining('Станционный архив'), findsOneWidget);
    },
  );

  testWidgets('graph pans and pinches without exposing unopened choices', (
    tester,
  ) async {
    await _openContextBook(tester, graphChoices: true);
    await _tap(tester, 'Идти на восток →');
    await _tap(tester, 'К мосту →');
    await _tap(tester, 'Посмотреть пройденный путь');

    expect(find.text('Подземный архив'), findsNothing);
    expect(find.textContaining('тоннель'), findsNothing);
    final otherAnswer = find.descendant(
      of: find.byType(InteractiveViewer),
      matching: find.text('Идти на запад'),
    );
    expect(otherAnswer, findsOneWidget);
    expect(find.text('Западные ворота'), findsNothing);
    expect(find.text('Расспросить Миру'), findsNothing);
    await tester.tap(otherAnswer);
    await tester.pumpAndSettle();
    expect(find.text('Сделать выбор'), findsOneWidget);
    expect(find.text('Продолжить отсюда'), findsNothing);
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();

    final canvas = find.byType(InteractiveViewer);
    final controller = tester
        .widget<InteractiveViewer>(canvas)
        .transformationController!;
    final initial = controller.value.getTranslation().clone();
    await tester.dragFrom(
      tester.getCenter(find.text('Восточная башня')),
      const Offset(45, 54),
    );
    await tester.pumpAndSettle();
    expect(controller.value.getTranslation(), isNot(initial));
    expect(find.text('Продолжить отсюда'), findsNothing);

    final focus = tester.getCenter(canvas);
    final first = await tester.startGesture(
      focus - const Offset(35, 0),
      pointer: 1,
    );
    final second = await tester.startGesture(
      focus + const Offset(35, 0),
      pointer: 2,
    );
    await first.moveBy(const Offset(-35, 0));
    await second.moveBy(const Offset(35, 0));
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(controller.value.getMaxScaleOnAxis(), greaterThan(1.0));

    final left = await tester.startGesture(
      focus - const Offset(70, 0),
      pointer: 3,
    );
    final right = await tester.startGesture(
      focus + const Offset(70, 0),
      pointer: 4,
    );
    await left.moveBy(const Offset(65, 0));
    await right.moveBy(const Offset(-65, 0));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    final reducedScale = controller.value.getMaxScaleOnAxis();
    expect(reducedScale, lessThan(1.0));
    await _tap(tester, 'К текущей сцене');
    await _tap(tester, 'К текущей сцене');
    expect(controller.value.getMaxScaleOnAxis(), closeTo(reducedScale, .001));
    final current = find.descendant(of: canvas, matching: find.text('Мост'));
    expect(tester.getRect(canvas).contains(tester.getCenter(current)), isTrue);
    await _tap(tester, 'Мост');
    await _tap(tester, 'Вернуться к чтению');
    expect(find.text('Мира перешла реку.'), findsOneWidget);
    await _showPanels(tester);
    await _tap(tester, 'Сохранения');
    expect(find.textContaining('Ветка'), findsNothing);
  });

  testWidgets(
    'graph opens a seen answer directly and preserves converging states',
    (tester) async {
      await _openContextBook(tester, graphChoices: true);
      await _tap(tester, 'Идти на восток →');
      await _tap(tester, 'К мосту →');
      await _tap(tester, 'Посмотреть пройденный путь');
      await _tap(tester, 'Развилка');
      expect(find.text('Расспросить Миру'), findsOneWidget);
      await _tap(tester, 'Расспросить Миру');
      await _tap(tester, 'Создать ветку');
      expect(find.text('Восточная башня'), findsOneWidget);
      await _tap(tester, 'К мосту →');
      await _tap(tester, 'Посмотреть пройденный путь');
      expect(find.text('Восточная башня'), findsOneWidget);
      expect(find.text('Мост'), findsOneWidget);
      expect(find.text('Западные ворота'), findsNothing);
      await _tap(tester, 'Идти на запад');
      await _tap(tester, 'Сделать выбор');
      await _tap(tester, 'Создать ветку');
      expect(find.text('Западные ворота'), findsOneWidget);
      expect(find.text('Восточная башня'), findsNothing);
      await _tap(tester, 'К мосту →');
      await _tap(tester, 'Посмотреть пройденный путь');
      expect(find.text('Мост'), findsOneWidget);
      await _tap(tester, 'Мост');
      expect(find.text('С какого пути продолжить?'), findsOneWidget);
      expect(find.text('Доверие 2'), findsOneWidget);
      expect(find.text('Доверие 3'), findsOneWidget);
      await _tap(tester, 'Доверие 1');
      await _tap(tester, 'Продолжить отсюда');
      await _tap(tester, 'Создать ветку');
      await _showPanels(tester);
      await _tap(tester, 'Журнал');
      await _tap(tester, 'Показатели');
      expect(find.widgetWithText(ListTile, '1'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '2'), findsNothing);
    },
  );

  testWidgets('saves and bookmarks belong to the book selected on the shelf', (
    tester,
  ) async {
    await _openContextBook(tester);
    await _tap(tester, 'Идти на восток →');
    await _showPanels(tester);
    await _tap(tester, 'Сохранения');
    expect(find.text('Книга для карточек'), findsOneWidget);
    expect(find.text('Восточная башня · открыто'), findsOneWidget);
    expect(find.text('Зал ожидания'), findsNothing);
    await _tap(tester, 'Создать закладку');
    await _tap(tester, 'Сохранить');
    expect(find.textContaining('Закладка '), findsOneWidget);
    await _tap(tester, 'Полка');
    await _tap(tester, 'Станция последнего письма');
    await _tap(tester, 'Сохранения книги');
    expect(find.text('Станция последнего письма'), findsOneWidget);
    expect(find.text('Восточная башня · открыто'), findsNothing);
    expect(find.textContaining('Закладка '), findsNothing);
    expect(find.text('Закладок пока нет.'), findsOneWidget);
  });

  testWidgets('graph keeps the current scene reachable with large text', (
    tester,
  ) async {
    await _openContextBook(tester, graphChoices: true);
    await _tap(tester, 'Идти на восток →');
    await _tap(tester, 'К мосту →');
    await _tap(tester, 'Посмотреть пройденный путь');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    for (final size in [const Size(320, 568), const Size(568, 320)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final center = find.text('К текущей сцене');
      expect(center.hitTestable(), findsOneWidget);
      await tester.tap(center);
      await tester.pumpAndSettle();
      final current = find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.text('Вы здесь'),
      );
      expect(
        current.hitTestable(),
        findsOneWidget,
        reason:
            '$size, node: ${tester.getRect(current)}, '
            'recenter label: ${tester.getRect(center)}',
      );
      await tester.tap(current);
      await tester.pumpAndSettle();
      expect(find.text('Вернуться к чтению').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('sets orientation and reader theme, then reloads preferences', (
    tester,
  ) async {
    final platform = _Platform();
    await _launch(tester, platform);
    await tester.tap(find.byTooltip('Настройки чтения'));
    await tester.pumpAndSettle();
    expect(find.text('Настройки чтения'), findsOneWidget);
    final settingsList = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Ночная'),
      150,
      scrollable: settingsList,
    );
    await _tap(tester, 'Ночная');
    await _tap(tester, 'Сепия');
    await tester.scrollUntilVisible(
      find.text('Ориентация чтения'),
      160,
      scrollable: settingsList,
    );
    final orientation = find.byKey(
      const ValueKey(('Ориентация чтения', ReaderOrientation.system)),
    );
    await tester.ensureVisible(orientation);
    await tester.tap(orientation);
    await tester.pumpAndSettle();
    await _tap(tester, 'Альбомная');
    await tester.pump(const Duration(milliseconds: 600));
    await _waitForIo(tester, () => platform.state != null);
    expect(platform.arguments('setOrientation').last, 'landscape');
    expect(platform.prefs['paper'], 0xffeddbc1);

    await tester.pumpWidget(const SizedBox());
    await _launch(tester, platform);
    await _tap(tester, 'Продолжить →');
    final readerRoot = tester.widget<ColoredBox>(
      find.byKey(const Key('reading-text')),
    );
    expect(readerRoot.color, const Color(0xffeddbc1));
    expect(platform.arguments('setOrientation').last, 'landscape');
  });

  testWidgets('exports and imports a saved slot through a preview', (
    tester,
  ) async {
    final platform = _Platform();
    await _launch(tester, platform);
    await _tap(tester, 'Сохранения');
    await _tap(tester, 'Экспорт .oxibooksave');
    await _waitForIo(tester, () => platform.exportedBytes != null);
    expect(platform.exportedName, endsWith('.oxibooksave'));
    expect(platform.exportedBytes, isNotEmpty);
    platform.picked = {
      'name': platform.exportedName,
      'bytes': platform.exportedBytes,
    };
    await _tap(tester, 'Импорт .oxibooksave');
    await _waitForIo(
      tester,
      () => find.text('Добавить в библиотеку').evaluate().isNotEmpty,
    );
    expect(find.text('Добавить в библиотеку'), findsOneWidget);
    expect(find.textContaining('Редакция'), findsWidgets);
    await _tap(tester, 'Добавить');
    expect(find.text('Не удалось открыть файл'), findsNothing);
    await _waitForIo(
      tester,
      () => platform.state != null && platform.slots.length == 2,
    );
    expect(platform.slots.first['key'], isNot(platform.slots.last['key']));
  });

  testWidgets('downloads the bundled author skill from the library', (
    tester,
  ) async {
    final platform = _Platform();
    await _launch(tester, platform);
    await _tap(tester, 'Скачать навык автора');
    await _waitForIo(tester, () => platform.exportedBytes != null);
    expect(platform.exportedName, 'author-oxibook.skill');
    expect(platform.exportedBytes!.take(4), [0x50, 0x4b, 0x03, 0x04]);
  });

  testWidgets(
    'journal shows visible facts and cheat settings preserve the prior state',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await tester.tap(find.byTooltip('Настройки чтения'));
      await tester.pumpAndSettle();
      await _tap(tester, 'Показывать чит-меню');
      await _tap(tester, 'Открыть чит-меню');
      expect(find.text('Открыть скрытые факты?'), findsOneWidget);
      await _tap(tester, 'Открыть');
      await _tap(tester, 'Билет найден');
      await _tap(tester, 'Применить');
      await _showPanels(tester);
      await _tap(tester, 'Журнал');
      await _tap(tester, 'Факты');
      expect(find.textContaining('билет с именем Веры'), findsOneWidget);
      await _tap(tester, 'Сохранения');
      expect(find.text('До чит-правки'), findsOneWidget);
      await _tap(tester, 'До чит-правки');
      await _showPanels(tester);
      await _tap(tester, 'Журнал');
      expect(find.text('Известные факты появятся здесь.'), findsOneWidget);
    },
  );

  testWidgets(
    'reports a failed state write and preserves the prior snapshot until a later write succeeds',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Осмотреть архив →');
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(
        tester,
        () =>
            platform.state != null && platform.activeSlot['events'].length == 2,
      );
      final archive = platform.activeSlot['head'];
      final before = platform.state;
      platform.failSave = true;
      await _tap(tester, 'Вернуться в зал →');
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(
        tester,
        () => find
            .text('Не удалось сохранить данные на устройстве')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text('Не удалось сохранить данные на устройстве'),
        findsOneWidget,
      );
      expect(platform.state, before);

      platform.failSave = false;
      await _tap(tester, 'Поговорить со смотрителем →');
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(tester, () => platform.activeSlot['events'].length == 4);
      expect(
        find.text('Не удалось сохранить данные на устройстве'),
        findsNothing,
      );
      expect(platform.activeSlot['head'], isNot(archive));
      final visits = platform.activeSlot['events'] as List;
      expect(visits.map((visit) => visit['sceneId']), [
        'hall',
        'archive',
        'hall',
        'keeper',
      ]);
    },
  );

  testWidgets(
    'retries a failed state read without overwriting the existing snapshot',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Осмотреть архив →');
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(
        tester,
        () =>
            platform.state != null && platform.activeSlot['events'].length == 2,
      );
      final before = platform.state;
      await tester.pumpWidget(const SizedBox());

      platform.failLoad = true;
      await _launch(tester, platform, expectLoadFailure: true);
      expect(platform.state, before);
      platform.failLoad = false;
      await tester.runAsync(() async {
        await tester.tap(find.text('Повторить'));
        for (
          var i = 0;
          i < 30 && find.text('Библиотека').evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Библиотека'), findsOneWidget);
      expect(find.text('Станционный архив'), findsOneWidget);
      expect(platform.state, before);
    },
  );

  testWidgets(
    'hiding the only book survives restart and reimport keeps progress',
    (tester) async {
      final demoBytes = File('assets/station.oxibook').readAsBytesSync();
      final demoTitle = BookCodec.readBook(demoBytes).title;
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Осмотреть архив →');
      await _waitForIo(
        tester,
        () =>
            platform.state != null &&
            (platform.activeSlot['events'] as List).length == 2,
      );
      final previous = platform.activeSlot;
      await _showPanels(tester);
      await _tap(tester, 'Полка');

      final bookTile = find.widgetWithText(ListTile, demoTitle);
      await tester.ensureVisible(bookTile);
      await tester.longPress(bookTile);
      await tester.pumpAndSettle();
      await _tap(tester, 'Убрать с полки');
      await _waitForIo(
        tester,
        () => (jsonDecode(platform.state!) as Map).containsKey('hiddenBooks'),
      );
      expect(find.text('На полке пока нет книг.'), findsOneWidget);
      expect(find.text('Продолжить →'), findsNothing);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Чтение'))
            .onPressed,
        isNull,
      );
      expect(platform.activeSlot['events'], previous['events']);
      expect(platform.slots, hasLength(1));

      final slot = platform.slots.single;
      final link = Uri(
        scheme: 'oxwald-ibook',
        host: 'open',
        pathSegments: ['book', slot['book'] as String],
        queryParameters: {
          'revision': slot['revision'] as String,
          'run': previous['runId'] as String,
        },
      );
      platform.externalOpens.add({
        'id': '00000000-0000-4000-8000-000000000075',
        'link': link.toString(),
      });
      await tester.pumpWidget(const SizedBox());
      await _launch(tester, platform);
      expect(find.text('На полке пока нет книг.'), findsOneWidget);
      expect(find.byKey(const Key('reading-text')), findsNothing);

      platform.picked = {'name': 'station.oxibook', 'bytes': demoBytes};
      await _tap(tester, 'Добавить в библиотеку');
      await _waitForIo(
        tester,
        () => find.text('Добавить').evaluate().isNotEmpty,
      );
      await _tap(tester, 'Добавить');
      await _tap(tester, 'Продолжить →');
      await _waitForIo(
        tester,
        () => platform.activeSlot['runId'] == previous['runId'],
      );
      expect(platform.activeSlot['events'], previous['events']);
      expect(platform.slots, hasLength(1));
      expect(
        (jsonDecode(platform.state!) as Map).containsKey('hiddenBooks'),
        isFalse,
      );
    },
  );

  testWidgets('a book revision update preserves independent rollback saves', (
    tester,
  ) async {
    final platform = _Platform()
      ..picked = {'name': 'original.oxibook', 'bytes': _storyBook()};
    await _launch(tester, platform);
    await _tap(tester, 'Добавить в библиотеку');
    await _waitForIo(tester, () => find.text('Добавить').evaluate().isNotEmpty);
    await _tap(tester, 'Добавить');
    await _tap(tester, 'Читать →');
    await _tap(tester, 'Идти на восток →');
    await _waitForIo(
      tester,
      () => platform.state != null && platform.activeSlot['events'].length == 2,
    );
    final original = platform.activeSlot;

    await _showPanels(tester);
    await _tap(tester, 'Полка');
    platform.picked = {
      'name': 'different-file-name.oxibook',
      'bytes': _storyBook(revision: '2.0.0'),
    };
    await _tap(tester, 'Добавить в библиотеку');
    await _waitForIo(
      tester,
      () => find.text('Обновить редакцию 1.0.0').evaluate().isNotEmpty,
    );
    await _tap(tester, 'Обновить редакцию 1.0.0');
    await _waitForIo(tester, () => find.text('Обновить').evaluate().isNotEmpty);
    expect(
      find.textContaining('Совместимых прохождений и закладок для переноса: 1'),
      findsOneWidget,
    );
    await _tap(tester, 'Обновить');
    await _waitForIo(tester, () => platform.activeSlot['revision'] == '2.0.0');
    final copied = platform.activeSlot;
    expect(copied['runId'], isNot(original['runId']));
    expect(copied['events'], original['events']);
    await _tap(tester, 'Продолжить →');
    await _tap(tester, 'К мосту →');
    await _waitForIo(tester, () => platform.activeSlot['events'].length == 3);

    await tester.pumpWidget(const SizedBox.shrink());
    await _launch(tester, platform);
    expect(find.textContaining('редакция 1.0.0 · 1 прохожд.'), findsNothing);
    await _tap(tester, 'Автор · редакция 2.0.0 · 1 прохожд.');
    await _tap(tester, 'Версии книги');
    await _tap(tester, 'Переключить на 1.0.0');
    await _waitForIo(
      tester,
      () => platform.activeSlot['runId'] == original['runId'],
    );
    expect(platform.activeSlot['events'], original['events']);
    await _tap(tester, 'Версии книги');
    await _tap(tester, 'Переключить на 2.0.0');
    await _waitForIo(
      tester,
      () => platform.activeSlot['runId'] == copied['runId'],
    );
    expect(platform.activeSlot['events'], hasLength(3));
    expect(
      platform.slots.where((slot) => slot['book'] == 'test-context'),
      hasLength(2),
    );
  });

  testWidgets('an external book revision can be kept beside the original', (
    tester,
  ) async {
    const first = '00000000-0000-0000-0000-000000000031';
    const second = '00000000-0000-0000-0000-000000000032';
    const firstUri = 'content://reader.test/books/original';
    const secondUri = 'content://reader.test/books/other';
    final platform = _Platform()
      ..receiveExternalFile(first, firstUri, {
        'name': 'external-original.oxibook',
        'bytes': _storyBook(),
      });
    platform.install();
    await tester.runAsync(() async {
      await tester.pumpWidget(const OxwaldIBookApp.localTesting());
    });
    await _waitForIo(tester, () => platform.externalOpens.isEmpty);
    final original = platform.activeSlot;

    await tester.pumpWidget(const SizedBox.shrink());
    platform.receiveExternalFile(second, secondUri, {
      'name': 'external-other.oxibook',
      'bytes': _storyBook(revision: '2.0.0'),
    });
    await _launch(tester, platform);
    await _waitForIo(
      tester,
      () => find.text('Оставить обе версии').evaluate().isNotEmpty,
    );
    await _tap(tester, 'Оставить обе версии');
    await _waitForIo(tester, () => platform.externalOpens.isEmpty);
    expect(platform.activeSlot['revision'], '2.0.0');
    expect(
      platform.slots.map(platform.readSlot).map((slot) => slot['runId']),
      contains(original['runId']),
    );
    final manifest = jsonDecode(platform.state!) as Map;
    expect(manifest['hiddenBooks'], isNull);
    expect(manifest['revisionUpdates'], isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    platform.externalOpens.add({'id': second, 'uri': secondUri});
    platform.externalContent.clear();
    await _launch(tester, platform);
    await _waitForIo(tester, () => platform.externalOpens.isEmpty);
    expect(platform.arguments('readExternalContent'), [
      {'uri': firstUri},
      {'uri': secondUri},
    ]);
    expect(find.text('Автор · редакция 1.0.0 · 1 прохожд.'), findsOneWidget);
    expect(find.text('Автор · редакция 2.0.0 · 1 прохожд.'), findsOneWidget);
  });

  testWidgets('restores the same visible lines after relaunch', (tester) async {
    final platform = _Platform();
    await _launch(tester, platform);
    await _tap(tester, 'Продолжить →');
    await tester.pump(const Duration(milliseconds: 500));
    await _waitForIo(tester, () => platform.state != null);
    final historyWrites = platform.arguments('saveReaderFile').length;
    await tester.drag(
      find.byKey(const Key('reading-text')),
      const Offset(0, -440),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await _waitForIo(
      tester,
      () =>
          platform.state != null &&
          (platform.activeSlot['anchor']['paragraph'] as int) >= 0,
    );
    final anchor = platform.activeSlot['anchor'];
    expect(anchor['paragraph'], greaterThanOrEqualTo(0));
    expect(platform.arguments('saveReaderFile').length, historyWrites);
    expect(platform.state!.length, lessThan(1600));
    final reader = find.byKey(const Key('reading-text'));
    String lineAtTop() {
      final focus = tester.getTopLeft(reader) + const Offset(25, 52);
      final paragraph = tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: reader, matching: find.byType(RichText)),
          )
          .firstWhere(
            (paragraph) => (Offset.zero & paragraph.size).contains(
              paragraph.globalToLocal(focus),
            ),
          );
      final text = paragraph.text.toPlainText();
      final position = paragraph
          .getPositionForOffset(paragraph.globalToLocal(focus))
          .offset;
      return text.substring(position, (position + 20).clamp(0, text.length));
    }

    final before = lineAtTop();
    await _showPanels(tester);
    expect(lineAtTop(), before);
    await tester.tapAt(const Offset(5, 280));
    await tester.pumpAndSettle();
    expect(find.text('OxwaldIBook'), findsNothing);
    expect(lineAtTop(), before);

    final scroll = tester
        .widget<CustomScrollView>(
          find.descendant(of: reader, matching: find.byType(CustomScrollView)),
        )
        .controller!;
    scroll.jumpTo(scroll.offset + 240);
    await tester.pump();
    final latest = lineAtTop();
    expect(latest, isNot(before));
    expect(platform.activeSlot['anchor'], anchor);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await _waitForIo(tester, () {
      final saved = platform.activeSlot['anchor'];
      return saved['paragraph'] != anchor['paragraph'] ||
          saved['offset'] != anchor['offset'];
    });
    await tester.pumpWidget(const SizedBox());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _launch(tester, platform);
    await _tap(tester, 'Продолжить →');
    expect(lineAtTop(), latest);
  });

  testWidgets(
    'migrates a legacy saved library without changing its active run',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Осмотреть архив →');
      await _waitForIo(
        tester,
        () =>
            platform.state != null && platform.activeSlot['events'].length == 2,
      );
      final snapshot = jsonDecode(platform.state!) as Map<String, dynamic>;
      final saved = platform.activeSlot;
      final slot = platform.slots.single;
      platform.state = jsonEncode({
        ...snapshot,
        'version': 1,
        'runs': [
          {
            'book': slot['book'],
            'revision': slot['revision'],
            'data': base64Encode(platform.objects[slot['key']]!),
          },
        ],
      });
      platform.objects.clear();
      await tester.pumpWidget(const SizedBox());
      await _launch(tester, platform);
      await _waitForIo(
        tester,
        () => (jsonDecode(platform.state!) as Map)['version'] == 2,
      );
      expect(platform.activeSlot['runId'], saved['runId']);
      expect(platform.activeSlot['head'], saved['head']);
      expect(find.text('Станционный архив'), findsOneWidget);
    },
  );

  testWidgets(
    'retains a saved run from the previous bundled edition after upgrade',
    (tester) async {
      final bytes = await tester.runAsync(
        () => rootBundle.load('assets/station-v1.0.0.oxibook'),
      );
      final old = BookCodec.readLocalBook(
        bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
      expect(old.revision, '1.0.0');
      final start = ReadingRun.start(old, 'Старое прохождение');
      final progress = start.choose(start.choices.first.id);
      final platform = _Platform()
        ..objects['old-run'] = BookCodec.writeSave(progress)
        ..state = jsonEncode({
          'version': 2,
          'settings': {},
          'active': progress.id,
          'books': [],
          'runs': [
            {'book': old.id, 'revision': old.revision, 'key': 'old-run'},
          ],
        });
      await _launch(tester, platform);
      expect(find.text('Станционный архив'), findsOneWidget);
      expect(find.textContaining('редакция 1.0.0'), findsOneWidget);
      expect(find.textContaining('редакция 1.1.0'), findsOneWidget);
      await _tap(tester, 'Продолжить →');
      expect(find.text('Станционный архив'), findsOneWidget);
    },
  );

  testWidgets(
    'selectively restores slots from a book pack on a fresh library',
    (tester) async {
      final origin = _Platform();
      await _launch(tester, origin);
      await _tap(tester, 'Продолжить →');
      await _tap(tester, 'Осмотреть архив →');
      await _showPanels(tester);
      await _tap(tester, 'Полка');
      await tester.tap(
        find.widgetWithText(ListTile, 'Станция последнего письма'),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Начать сначала');
      await _tap(tester, 'Поговорить со смотрителем →');
      await _showPanels(tester);
      await _tap(tester, 'Сохранения');
      await _tap(tester, 'Экспорт .oxibookpack');
      await tester.tap(
        find.widgetWithText(CheckboxListTile, 'Первое прохождение'),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Экспорт');
      await _waitForIo(tester, () => origin.exportedName != null);
      await _waitForIo(
        tester,
        () => origin.state != null && origin.activeSlot['events'].length == 2,
      );
      expect(origin.exportedName, endsWith('.oxibookpack'));
      final keeperSlot = origin.activeSlot;

      await tester.pumpWidget(const SizedBox());
      final target = _Platform()
        ..picked = {'name': origin.exportedName, 'bytes': origin.exportedBytes};
      await _launch(tester, target);
      await _tap(tester, 'Добавить в библиотеку');
      await _waitForIo(
        tester,
        () => find
            .widgetWithText(CheckboxListTile, 'Первое прохождение')
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.widgetWithText(CheckboxListTile, 'Первое прохождение'),
        findsOneWidget,
      );
      await tester.tap(
        find.widgetWithText(CheckboxListTile, 'Первое прохождение'),
      );
      await tester.pumpAndSettle();
      await _tap(tester, 'Добавить');
      await _waitForIo(
        tester,
        () => target.state != null && target.slots.length == 2,
      );
      final imported = target.readSlot(target.slots.last);
      expect(imported['runId'], isNot(keeperSlot['runId']));
      expect(imported['head'], keeperSlot['head']);
    },
  );

  testWidgets(
    'custom color remains editable with a soft keyboard on a small landscape viewport',
    (tester) async {
      final platform = _Platform();
      await _launch(tester, platform);
      tester.view.physicalSize = const Size(640, 320);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Настройки чтения'));
      await tester.pumpAndSettle();
      await _tap(tester, '#171B28');
      final code = find.byType(TextField);
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      await tester.pumpAndSettle();
      await tester.ensureVisible(code);
      await tester.enterText(code, '#496A80');
      await _tap(tester, 'Применить');
      await tester.pump(const Duration(milliseconds: 500));
      await _waitForIo(tester, () => platform.state != null);
      expect(platform.prefs['paper'], 0xff496a80);
      expect(tester.takeException(), isNull);
    },
  );
}
