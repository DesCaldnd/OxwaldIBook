import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/platform/reader_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ru.oxwald.oxwaldibook/reader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('imports raw bytes and handles picker cancellation', () async {
    final bytes = Uint8List.fromList([0, 255, 42]);
    var cancelled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openFile');
      return cancelled ? null : {'name': 'станция.oxibook', 'bytes': bytes};
    });

    final file = await ReaderPlatform.openFile();
    expect(file?.name, 'станция.oxibook');
    expect(file?.bytes, bytes);
    cancelled = true;
    expect(await ReaderPlatform.openFile(), isNull);
  });

  test('exports all supported extensions and reports cancellation', () async {
    final bytes = Uint8List.fromList([0, 255, 42]);
    final names = ['book.oxibook', 'run.oxibooksave', 'library.oxibookpack'];
    var index = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'saveFile');
      expect(call.arguments, {'name': names[index], 'bytes': bytes});
      return index != 2;
    });

    for (; index < names.length; index++) {
      expect(await ReaderPlatform.saveFile(names[index], bytes), index != 2);
    }
  });

  test('exports the exact standalone portable author skill', () async {
    final release = File('releases/author-oxibook.skill').readAsBytesSync();
    final source = Directory('skills/author-oxibook');
    final expected = source
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.path.replaceAll('\\', '/'))
        .where(
          (path) => !path
              .split('/')
              .any(
                (part) =>
                    part.startsWith('.') ||
                    const {'build', 'coverage', '__pycache__'}.contains(part),
              ),
        )
        .map((path) => path.substring('skills/'.length))
        .toSet();
    final archive = ZipDecoder().decodeBytes(release, verify: true);
    expect(archive.files.map((entry) => entry.name).toSet(), expected);
    for (final entry in archive.files) {
      final sourceFile = File('skills/${entry.name}');
      final sourceBytes =
          entry.name.endsWith('.md') || entry.name.endsWith('.py')
          ? utf8.encode(sourceFile.readAsStringSync().replaceAll('\r\n', '\n'))
          : sourceFile.readAsBytesSync();
      expect(entry.content, sourceBytes);
    }

    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'saveFile');
      final args = call.arguments as Map<Object?, Object?>;
      expect(args['name'], 'author-oxibook.skill');
      expect(args['bytes'], release);
      return true;
    });
    expect(await ReaderPlatform.saveAuthorSkill(), isTrue);
  });

  test('sets window preferences and transfers stored state', () async {
    final calls = <MethodCall>[];
    var orientation = 'unspecified';
    String? state;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getOrientation':
          return orientation;
        case 'setOrientation':
          orientation = call.arguments as String;
        case 'loadState':
          return state;
        case 'saveState':
          state = call.arguments as String;
      }
      return null;
    });

    expect(await ReaderPlatform.getOrientation(), ReaderOrientation.system);
    await ReaderPlatform.setOrientation(ReaderOrientation.landscape);
    expect(await ReaderPlatform.getOrientation(), ReaderOrientation.landscape);
    await ReaderPlatform.setImmersive(true);
    await ReaderPlatform.setBrightness(0.3);
    await ReaderPlatform.setBrightness(null);
    expect(await ReaderPlatform.loadState(), isNull);
    await ReaderPlatform.saveState('{"title":"Станция"}');
    expect(await ReaderPlatform.loadState(), '{"title":"Станция"}');
    expect(calls[3].method, 'setImmersive');
    expect(calls[3].arguments, true);
    expect(calls[4].method, 'setBrightness');
    expect(calls[4].arguments, 0.3);
    expect(calls[5].arguments, isNull);
  });

  test('reads and writes separate private reader objects', () async {
    final objects = <String, Uint8List>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'loadReaderFile') return objects[call.arguments];
      if (call.method == 'cleanupReaderFiles') {
        final active = (call.arguments as List<Object?>).cast<String>();
        objects.removeWhere((key, _) => !active.contains(key));
        return null;
      }
      expect(call.method, 'saveReaderFile');
      final args = call.arguments as Map<Object?, Object?>;
      objects[args['key'] as String] = args['contents'] as Uint8List;
      return null;
    });

    final book = Uint8List.fromList([0, 1, 255]);
    final run = Uint8List.fromList([10, 32, 48]);
    expect(await ReaderPlatform.loadReaderFile('book-missing'), isNull);
    await ReaderPlatform.saveReaderFile('book-001', book);
    await ReaderPlatform.saveReaderFile('run-005', run);
    expect(await ReaderPlatform.loadReaderFile('book-001'), book);
    expect(await ReaderPlatform.loadReaderFile('run-005'), run);
    await ReaderPlatform.cleanupReaderFiles(['book-001']);
    expect(await ReaderPlatform.loadReaderFile('book-001'), book);
    expect(await ReaderPlatform.loadReaderFile('run-005'), isNull);
  });
}
