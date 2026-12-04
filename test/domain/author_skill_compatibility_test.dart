@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';

void main() {
  final python = Platform.environment['OXIBOOK_PYTHON'];
  test(
    'the Python author CLI and Dart reader accept each other’s v1 archives',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'oxibook-parity-',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final authored = File('${temporary.path}/author.oxibook');
      final packed = await Process.run(python!, [
        '-B',
        'skills/author-oxibook/scripts/oxibook.py',
        'pack',
        'assets/station',
        authored.path,
      ]);
      expect(packed.exitCode, 0, reason: packed.stderr.toString());

      final archive = await authored.readAsBytes();
      final imported = BookCodec.preview(archive).book;
      expect(imported.id, 'station-last-letter');
      expect(imported.revision, '1.1.0');
      expect(imported.cards, isNotEmpty);
      expect(BookValidator.validate(imported).checkedStates, 528);

      final run = ReadingRun.start(imported, 'Author CLI');
      final save = BookCodec.writeSave(run);
      final restored = BookCodec.readLocalSave(save, imported);
      expect(restored.head.sceneId, run.head.sceneId);
      final bundle = BookCodec.preview(BookCodec.writePack(imported, [run]));
      expect(bundle.runs.single.head.sceneId, run.head.sceneId);
      expect(bundle.runs.single.book.revision, run.book.revision);

      final exported = File('${temporary.path}/reader.oxibook');
      await exported.writeAsBytes(BookCodec.writeBook(imported));
      final inspected = await Process.run(python, [
        '-B',
        'skills/author-oxibook/scripts/oxibook.py',
        'inspect',
        exported.path,
      ]);
      expect(inspected.exitCode, 0, reason: inspected.stderr.toString());
    },
    skip: python == null
        ? 'Set OXIBOOK_PYTHON to a Python 3.10+ executable'
        : false,
  );
}
