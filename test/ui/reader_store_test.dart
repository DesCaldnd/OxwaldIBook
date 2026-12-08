import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxwaldibook/domain/oxibook.dart';
import 'package:oxwaldibook/ui/reader_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ru.oxwald.oxwaldibook/reader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final demo = File('assets/station.oxibook').readAsBytesSync();
  final fallback = File('assets/station-v1.0.0.oxibook').readAsBytesSync();

  test(
    'only the first authenticated account inherits legacy reading data',
    () async {
      final objects = <String, Uint8List>{};
      var global = '{"version":2,"runs":[],"books":[],"settings":{"size":22}}';
      String? owner;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'claimReaderAccount':
            owner ??= call.arguments as String;
            return call.arguments == owner;
          case 'loadState':
            return global;
          case 'saveState':
            global = call.arguments as String;
          case 'loadReaderFile':
            return objects[call.arguments];
          case 'saveReaderFile':
            final args = call.arguments as Map;
            objects[args['key'] as String] = args['contents'] as Uint8List;
          case 'cleanupScopedReaderFiles':
            final args = call.arguments as Map;
            final scope = args['scope'] as String;
            final keys = args['keys'] as List;
            objects.removeWhere(
              (key, _) => key.startsWith(scope) && !keys.contains(key),
            );
          case 'cleanupReaderFiles':
            final keys = call.arguments as List;
            objects.removeWhere(
              (key, _) => !key.startsWith('account-') && !keys.contains(key),
            );
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final ownerStore = ReaderStore(userId: 'owner');
      final ownerSnapshot = await ownerStore.load(demo, fallback);
      expect(ownerSnapshot.settings['size'], 22);
      await ownerStore.saveVaultState({'marker': 'first'});

      final secondStore = ReaderStore(userId: 'second');
      final secondSnapshot = await secondStore.load(demo, fallback);
      expect(secondSnapshot.settings, isEmpty);
      expect(await secondStore.loadVaultState(), isNull);
      await secondStore.saveVaultState({'marker': 'second'});
      final privateRun = ReadingRun.start(
        secondSnapshot.books.first,
        'Второй аккаунт',
      );
      await secondStore.save((
        books: secondSnapshot.books,
        runs: [privateRun],
        positions: {},
        settings: {'size': 25},
        externalImports: {},
        hiddenBooks: {bookKey(secondSnapshot.books.first)},
        revisionUpdates: {},
        active: privateRun.id,
        legacy: false,
      ));

      final restoredOwner = ReaderStore(userId: 'owner');
      final restoredOwnerSnapshot = await restoredOwner.load(demo, fallback);
      expect(restoredOwnerSnapshot.settings['size'], 22);
      expect(restoredOwnerSnapshot.runs, isEmpty);
      expect(restoredOwnerSnapshot.hiddenBooks, isEmpty);
      expect(await restoredOwner.loadVaultState(), {'marker': 'first'});

      final restoredSecond = ReaderStore(userId: 'second');
      final restoredSecondSnapshot = await restoredSecond.load(demo, fallback);
      expect(restoredSecondSnapshot.settings['size'], 25);
      expect(restoredSecondSnapshot.runs.single.id, privateRun.id);
      expect(restoredSecondSnapshot.hiddenBooks, {bookKey(privateRun.book)});
      expect(await restoredSecond.loadVaultState(), {'marker': 'second'});
    },
  );
}
