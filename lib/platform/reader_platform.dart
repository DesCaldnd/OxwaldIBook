import 'package:flutter/services.dart';

enum ReaderOrientation { system, portrait, landscape }

final class PickedReaderFile {
  const PickedReaderFile(this.name, this.bytes, {this.mimeType});

  factory PickedReaderFile.fromPlatform(Map<String, Object?> file) =>
      PickedReaderFile(
        file['name'] as String,
        file['bytes'] as Uint8List,
        mimeType: file['mimeType'] as String?,
      );

  final String name;
  final Uint8List bytes;
  final String? mimeType;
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
    return file == null ? null : PickedReaderFile.fromPlatform(file);
  }

  static void listenForExternalOpen(void Function()? listener) {
    _channel.setMethodCallHandler(
      listener == null
          ? null
          : (call) async {
              if (call.method == 'externalOpenAvailable') listener();
            },
    );
  }

  static Future<({String id, Uri? file, Uri? link, String? mimeType})?>
  takeExternalOpen() async {
    final request = await _channel.invokeMapMethod<String, Object?>(
      'takeExternalOpen',
    );
    if (request == null) return null;
    Uri? reference(String key) {
      final value = request[key] as String?;
      return value == null ? null : Uri.tryParse(value);
    }

    return (
      id: request['id'] as String,
      file: reference('uri'),
      link: reference('link'),
      mimeType: request['mimeType'] as String?,
    );
  }

  static Future<void> finishExternalOpen(String id) =>
      _channel.invokeMethod<void>('finishExternalOpen', id);

  static Future<PickedReaderFile> readExternalContent(
    Uri uri, {
    String? mimeType,
  }) async {
    final file = await _channel.invokeMapMethod<String, Object?>(
      'readExternalContent',
      {'uri': uri.toString(), if (mimeType != null) 'mimeType': mimeType},
    );
    if (file == null) throw const FormatException('Книга недоступна');
    return PickedReaderFile.fromPlatform(file);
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

  static Future<bool> claimReaderAccount(String account) async =>
      await _channel.invokeMethod<bool>('claimReaderAccount', account) ?? false;

  static Future<Uint8List?> loadReaderFile(String key) =>
      _channel.invokeMethod<Uint8List>('loadReaderFile', key);

  static Future<void> saveReaderFile(String key, Uint8List contents) => _channel
      .invokeMethod<void>('saveReaderFile', {'key': key, 'contents': contents});

  static Future<void> cleanupReaderFiles(
    List<String> activeKeys, {
    String? scope,
  }) => scope == null
      ? _channel.invokeMethod<void>('cleanupReaderFiles', activeKeys)
      : _channel.invokeMethod<void>('cleanupScopedReaderFiles', {
          'scope': scope,
          'keys': activeKeys,
        });
}
