import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwald_vault/oxwald_vault.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ecosystem/reader_vault.dart';

Book _book() => BookCodec.readSource(
  utf8.encode(
    jsonEncode({
      'format': 1,
      'id': 'vault-test',
      'revision': 'one',
      'title': 'Две дороги',
      'author': 'Автор',
      'description': 'Сюжет для проверки синхронизации',
    }),
  ),
  utf8.encode(
    jsonEncode({
      'start': 'start',
      'scenes': [
        {
          'id': 'start',
          'title': 'Развилка',
          'paragraphs': ['В начале пути'],
          'choices': [
            {'id': 'left', 'label': 'Влево', 'target': 'left'},
            {'id': 'right', 'label': 'Вправо', 'target': 'right'},
          ],
        },
        for (final side in ['left', 'right'])
          {
            'id': side,
            'title': 'Конец',
            'paragraphs': ['Последняя строка'],
            'ending': true,
          },
      ],
    }),
  ),
);

final class _VaultMemory implements ReaderVaultBackend {
  final slots = <String, ReaderVaultData>{};
  var puts = 0;
  var decryptionFails = false;

  @override
  Future<Map<String, ReaderVaultSlot>> list() async => {
    for (final entry in slots.entries)
      entry.key: (
        version: entry.value.version,
        size: entry.value.bytes.length + 16,
      ),
  };

  @override
  Future<void> put(String slot, Uint8List bytes, int version) async {
    final actual = slots[slot]?.version ?? 0;
    if (version != actual) {
      throw VaultVersionConflictException(
        expectedVersion: version,
        actualVersion: actual,
      );
    }
    puts++;
    slots[slot] = (bytes: Uint8List.fromList(bytes), version: version + 1);
  }

  @override
  Future<ReaderVaultData> read(String slot) async {
    if (decryptionFails) throw const VaultDecryptionException('another key');
    return slots[slot]!;
  }
}

void main() {
  test(
    'a recovery key is portable and actual Vault encryption rejects other keys',
    () async {
      final recovery = await newReaderRecoveryKey();
      expect(recovery, hasLength(43));
      final cipher = VaultCipher();
      final encrypted = await cipher.encryptBytes(
        masterKey: readerRecoveryKey(recovery),
        appId: 'oxwald.ibook',
        slotKey: 'reading',
        plaintext: [1, 2, 3],
      );
      expect(encrypted.ciphertext, isNot([1, 2, 3]));
      Future<Uint8List> decode(String key) => cipher.decryptBytes(
        masterKey: readerRecoveryKey(key),
        appId: 'oxwald.ibook',
        slotKey: 'reading',
        ciphertext: encrypted.ciphertext,
        nonce: encrypted.nonce,
      );
      expect(await decode(recovery), [1, 2, 3]);
      await expectLater(
        decode(await newReaderRecoveryKey()),
        throwsA(isA<VaultDecryptionException>()),
      );
    },
  );

  test('requires a verified account key before writing saves', () async {
    final backend = _VaultMemory();
    final book = _book();
    final run = ReadingRun.start(book, 'Прогресс');
    final unpaired = ReaderVaultSync(backend);
    await expectLater(
      unpaired.synchronize(
        books: [book],
        runs: {run.id: run},
        notes: {},
        shadows: {},
      ),
      throwsA(isA<ReaderVaultKeyRequired>()),
    );
    expect(backend.puts, 0);
    await unpaired.verifyKey(initialize: true);
    expect(backend.puts, 1);
    backend.decryptionFails = true;
    await expectLater(
      ReaderVaultSync(
        backend,
      ).synchronize(books: [book], runs: {run.id: run}, notes: {}, shadows: {}),
      throwsA(isA<VaultDecryptionException>()),
    );
    expect(backend.puts, 1);
  });

  test(
    'checks the pairing marker again if its server version changes',
    () async {
      final backend = _VaultMemory();
      final vault = ReaderVaultSync(backend);
      final book = _book();
      final run = ReadingRun.start(book, 'Чтение');
      await vault.verifyKey(initialize: true);
      final marker = backend.slots.keys.single;
      backend.slots[marker] = (
        bytes: Uint8List.fromList([1, 2, 3]),
        version: 2,
      );
      await expectLater(
        vault.synchronize(
          books: [book],
          runs: {run.id: run},
          notes: {},
          shadows: {},
        ),
        throwsA(isA<ReaderVaultKeyRequired>()),
      );
      expect(backend.puts, 1);
    },
  );

  test(
    'preserves both branches when devices read different paths offline',
    () async {
      final backend = _VaultMemory();
      final deviceA = ReaderVaultSync(backend);
      final deviceB = ReaderVaultSync(backend);
      final book = _book();
      final start = ReadingRun.start(book, 'Книга');
      await deviceA.verifyKey(initialize: true);
      final seeded = await deviceA.synchronize(
        books: [book],
        runs: {start.id: start},
        notes: {},
        shadows: {},
      );
      final left = start.choose('left');
      final right = start.choose('right');
      final first = await deviceA.synchronize(
        books: [book],
        runs: {left.id: left},
        notes: {},
        shadows: seeded.shadows,
      );
      final second = await deviceB.synchronize(
        books: [book],
        runs: {right.id: right},
        notes: {},
        shadows: seeded.shadows,
      );
      final fork = second.replacements.values.singleWhere(
        (run) => run.id != start.id,
      );
      expect(fork.parentRunId, start.id);
      expect(fork.splitEventId, start.head.id);
      expect(fork.head.id, right.head.id);
      expect(second.replacements[start.id]!.head.id, left.head.id);
      final merged = await deviceA.synchronize(
        books: [book],
        runs: {left.id: left},
        notes: {},
        shadows: first.shadows,
      );
      expect(merged.replacements[fork.id]!.head.id, right.head.id);
      final uploaded = backend.puts;
      await deviceB.synchronize(
        books: [book],
        runs: second.replacements,
        notes: {},
        shadows: second.shadows,
      );
      expect(backend.puts, uploaded);
    },
  );

  test('replicates anchors and holds saves until the matching revision is imported', () async {
    final backend = _VaultMemory();
    final source = ReaderVaultSync(backend);
    final target = ReaderVaultSync(backend);
    final book = _book();
    final run = ReadingRun.start(book, 'Чтение');
    await source.verifyKey(initialize: true);
    final seeded = await source.synchronize(
      books: [book],
      runs: {run.id: run},
      notes: {},
      shadows: {},
    );
    final waiting = await target.synchronize(
      books: [],
      runs: {},
      notes: {},
      shadows: {},
    );
    expect(waiting.waitingForBook, 1);
    expect(waiting.replacements, isEmpty);
    final initial = await target.synchronize(
      books: [book],
      runs: {},
      notes: {},
      shadows: {},
    );
    expect(initial.waitingForBook, 0);
    final anchor = ReadingAnchor(
      eventId: run.head.id,
      paragraph: 0,
      offset: .62,
    );
    await source.synchronize(
      books: [book],
      runs: {run.id: run.moveAnchor(anchor)},
      notes: {},
      shadows: seeded.shadows,
    );
    final next = await target.synchronize(
      books: [book],
      runs: initial.replacements,
      notes: {},
      shadows: initial.shadows,
    );
    expect(next.replacements[run.id]!.anchor.offset, closeTo(.62, .001));
  });

  test('replicates notes, bookmarks, and durable note deletion', () async {
    final backend = _VaultMemory();
    final source = ReaderVaultSync(backend);
    final target = ReaderVaultSync(backend);
    final book = _book();
    final run = ReadingRun.start(book, 'Книга');
    final bookmark = run.bookmark('Место');
    final note = ReaderNote.create(run, 'Текст заметки');
    await source.verifyKey(initialize: true);
    final saved = await source.synchronize(
      books: [book],
      runs: {bookmark.id: bookmark},
      notes: {note.id: note},
      shadows: {},
    );
    final initial = await target.synchronize(
      books: [book],
      runs: {},
      notes: {},
      shadows: {},
    );
    expect(initial.notes[note.id]!.text, 'Текст заметки');
    expect(initial.replacements[bookmark.id]!.isBookmark, isTrue);
    await source.synchronize(
      books: [book],
      runs: {bookmark.id: bookmark},
      notes: {note.id: note.modify(null)},
      shadows: saved.shadows,
    );
    final deleted = await target.synchronize(
      books: [book],
      runs: initial.replacements,
      notes: {
        note.id: ReaderNote.fromJson({
          ...note.toJson(),
          'updated': note.updated + 10000000000,
          'text': 'Правка с устройства, чьи часы идут вперёд',
        }),
      },
      shadows: initial.shadows,
    );
    expect(deleted.notes[note.id], isNotNull);
    expect(deleted.notes[note.id]!.text, isNull);
  });
}
