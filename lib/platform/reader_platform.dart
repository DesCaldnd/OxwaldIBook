import 'package:flutter/services.dart';

enum ReaderOrientation { system, portrait, landscape }

final class PickedReaderFile {
  const PickedReaderFile(this.name, this.bytes);

  final String name;
  final Uint8List bytes;
}

abstract final class ReaderPlatform {
  static const _channel = MethodChannel('ru.oxwald.oxwaldibook/reader');
  static const _skillName = 'author-oxibook.skill';

  static Future<bool> saveAuthorSkill() async {
    final data = await rootBundle.load('releases/$_skillName');
    return saveFile(_skillName, Uint8List.sublistView(data));
  }

  static Future<PickedReaderFile?> openFile() async {
    final file = await _channel.invokeMapMethod<String, Object?>('openFile');
    return file == null
        ? null
        : PickedReaderFile(file['name'] as String, file['bytes'] as Uint8List);
  }

  static Future<bool> saveFile(String suggestedName, Uint8List bytes) async {
    return await _channel.invokeMethod<bool>('saveFile', {
          'name': suggestedName,
          'bytes': bytes,
        }) ??
        false;
  }

  static Future<ReaderOrientation> getOrientation() async {
    final name = await _channel.invokeMethod<String>('getOrientation');
    return ReaderOrientation.values.firstWhere(
      (value) => value.name == name,
      orElse: () => ReaderOrientation.system,
    );
  }

  static Future<void> setOrientation(ReaderOrientation orientation) =>
      _channel.invokeMethod<void>('setOrientation', orientation.name);

  static Future<void> setImmersive(bool enabled) =>
      _channel.invokeMethod<void>('setImmersive', enabled);

  static Future<void> setBrightness(double? value) =>
      _channel.invokeMethod<void>('setBrightness', value);

  static Future<String?> loadState() =>
      _channel.invokeMethod<String>('loadState');

  static Future<void> saveState(String json) =>
      _channel.invokeMethod<void>('saveState', json);

  static Future<Uint8List?> loadReaderFile(String key) =>
      _channel.invokeMethod<Uint8List>('loadReaderFile', key);

  static Future<void> saveReaderFile(String key, Uint8List contents) => _channel
      .invokeMethod<void>('saveReaderFile', {'key': key, 'contents': contents});

  static Future<void> cleanupReaderFiles(List<String> activeKeys) =>
      _channel.invokeMethod<void>('cleanupReaderFiles', activeKeys);
}
