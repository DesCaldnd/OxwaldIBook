import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_vault/oxwald_vault.dart';

import '../domain/oxibook.dart';

const _keySlot = 'reader-key-v1';
const _savePrefix = 'reader-run-';
const _notePrefix = 'reader-note-';
const _saveLimit = 20 * 1024 * 1024;
const _noteLimit = 16 * 1024;
final _idPattern = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}$');
final _noteIdPattern = RegExp(r'^[a-f0-9]{32}$');

final class ReaderNote {
  const ReaderNote({
    required this.id,
    required this.bookId,
    required this.revision,
    required this.runId,
    required this.anchor,
    required this.updated,
    required this.text,
  });

  factory ReaderNote.create(ReadingRun run, String body) => ReaderNote(
    id: _nonce(),
    bookId: run.book.id,
    revision: run.book.revision,
    runId: run.id,
    anchor: run.anchor,
    updated: DateTime.now().microsecondsSinceEpoch,
    text: body,
  );

  factory ReaderNote.fromJson(Map<String, Object?> data) {
    final id = data['id'];
    final bookId = data['bookId'];
    final revision = data['revision'];
    final runId = data['runId'];
    final event = data['eventId'];
    final paragraph = data['paragraph'];
    final offset = data['offset'];
    final updated = data['updated'];
    final text = data['text'];
    if (data['format'] != 1 ||
        id is! String ||
        !_noteIdPattern.hasMatch(id) ||
        bookId is! String ||
        !_idPattern.hasMatch(bookId) ||
        revision is! String ||
        !_idPattern.hasMatch(revision) ||
        runId is! String ||
        !_idPattern.hasMatch(runId) ||
        event is! String ||
        !_idPattern.hasMatch(event) ||
        paragraph is! int ||
        paragraph < -1 ||
        paragraph >= 512 ||
        offset is! num ||
        !offset.isFinite ||
        offset < 0 ||
        offset > 1 ||
        updated is! int ||
        updated <= 0 ||
        (text != null &&
            (text is! String || text.length > 2400 || text.trim().isEmpty))) {
      throw const FormatException('Некорректная заметка читалки');
    }
    return ReaderNote(
      id: id,
      bookId: bookId,
      revision: revision,
      runId: runId,
      anchor: ReadingAnchor(
        eventId: event,
        paragraph: paragraph,
        offset: offset.toDouble(),
      ),
      updated: updated,
      text: text as String?,
    );
  }

  final String id;
  final String bookId;
  final String revision;
  final String runId;
  final ReadingAnchor anchor;
  final int updated;
  final String? text;

  ReaderNote modify(String? body) => ReaderNote(
    id: id,
    bookId: bookId,
    revision: revision,
    runId: runId,
    anchor: anchor,
    updated: max(updated + 1, DateTime.now().microsecondsSinceEpoch),
    text: body,
  );

  Map<String, Object?> toJson() => {
    'format': 1,
    'id': id,
    'bookId': bookId,
    'revision': revision,
    'runId': runId,
    'eventId': anchor.eventId,
    'paragraph': anchor.paragraph,
    'offset': anchor.offset,
    'updated': updated,
    'text': text,
  };
}

String _nonce() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

typedef ReaderVaultSlot = ({int version, int size});
typedef ReaderVaultData = ({Uint8List bytes, int version});

abstract interface class ReaderVaultBackend {
  Future<Map<String, ReaderVaultSlot>> list();
  Future<ReaderVaultData> read(String slot);
  Future<void> put(String slot, Uint8List bytes, int version);
}

final class _VaultBackend implements ReaderVaultBackend {
  _VaultBackend(this._vault);

  final OxwaldVaultClient _vault;

  @override
  Future<Map<String, ReaderVaultSlot>> list() async => {
    for (final meta in await _vault.listMeta())
      meta.slotKey: (
        version: meta.version.toInt(),
        size: meta.sizeBytes.toInt(),
      ),
  };

  @override
  Future<ReaderVaultData> read(String slot) async {
    final result = await _vault.getBytes(slot);
    return (bytes: result.bytes, version: result.version);
  }

  @override
  Future<void> put(String slot, Uint8List bytes, int version) async {
    await _vault.putBytes(slot, bytes, expectedVersion: version);
  }
}

final class _AuthenticatedVaultTransport implements VaultTransport {
  _AuthenticatedVaultTransport(ClientChannel channel, this._options)
    : _stub = VaultServiceClient(channel);

  final VaultServiceClient _stub;
  final Future<CallOptions> Function() _options;

  Future<GrpcVaultTransport> _transport() async {
    final options = await _options();
    return GrpcVaultTransport(_stub, callOptionsProvider: () => options);
  }

  @override
  Future<List<VaultBlobMeta>> getVaultMeta({
    required String appId,
    String slotKey = '',
  }) async => (await _transport()).getVaultMeta(appId: appId, slotKey: slotKey);

  @override
  Future<VaultBlobMeta> uploadBlob(Stream<UploadBlobRequest> chunks) async =>
      (await _transport()).uploadBlob(chunks);

  @override
  Stream<DownloadBlobResponse> downloadBlob({
    required String appId,
    required String slotKey,
    int ifVersionNe = 0,
  }) async* {
    yield* (await _transport()).downloadBlob(
      appId: appId,
      slotKey: slotKey,
      ifVersionNe: ifVersionNe,
    );
  }

  @override
  Future<bool> deleteBlob({
    required String appId,
    required String slotKey,
    required int expectedVersion,
  }) async => (await _transport()).deleteBlob(
    appId: appId,
    slotKey: slotKey,
    expectedVersion: expectedVersion,
  );
}

Future<String> newReaderRecoveryKey() async =>
    base64UrlEncode(await VaultKeyManager().generateMasterKey().extractBytes())
        .replaceAll('=', '');

String readerVaultStorageKey(Uri issuer, String user) =>
    'ibook.vault.v1.${_digest(utf8.encode('$issuer|$user'))}';

SecretKey readerRecoveryKey(String encoded) {
  final text = encoded.trim();
  if (!RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(text)) {
    throw const FormatException(
      'Ключ восстановления должен содержать 43 символа',
    );
  }
  final bytes = base64Url.decode('$text=');
  if (base64UrlEncode(bytes).replaceAll('=', '') != text) {
    throw const FormatException('Некорректный ключ восстановления');
  }
  return SecretKey(bytes);
}

ReaderVaultBackend makeReaderVaultBackend({
  required String appId,
  required String recoveryKey,
  required ClientChannel channel,
  required Future<CallOptions> Function() options,
}) => _VaultBackend(
  OxwaldVaultClient(
    appId: appId,
    masterKey: readerRecoveryKey(recoveryKey),
    transport: _AuthenticatedVaultTransport(channel, options),
    // The deployed Pass service requires a nonempty salt in metadata.
    // The random recovery key itself does not use a passphrase or KDF.
    kdfSalt: VaultKeyManager().generateSalt(),
  ),
);

final class ReaderVaultKeyRequired implements Exception {
  const ReaderVaultKeyRequired();
}

final class ReaderVaultInvalidData implements Exception {
  const ReaderVaultInvalidData();
}

typedef ReaderVaultSyncResult = ({
  Map<String, ReadingRun> replacements,
  Map<String, ReaderNote> notes,
  Map<String, String> shadows,
  int waitingForBook,
});

final class ReaderVaultSync {
  ReaderVaultSync(this._backend);

  final ReaderVaultBackend _backend;
  int? _verifiedKeyVersion;
  final _remoteRunCache = <String, (int, ReaderVaultData)>{};

  Future<void> verifyKey({bool initialize = false}) async =>
      _verifySlots(await _backend.list(), initialize: initialize);

  Future<void> _verifySlots(
    Map<String, ReaderVaultSlot> slots, {
    bool initialize = false,
  }) async {
    final marker = slots[_keySlot];
    if (marker == null) {
      if (!initialize || slots.keys.any(_readerDataSlot)) {
        throw const ReaderVaultKeyRequired();
      }
      try {
        await _backend.put(_keySlot, _keyMarker, 0);
      } on VaultVersionConflictException {
        await verifyKey();
        return;
      }
    } else if (marker.version == _verifiedKeyVersion) {
      return;
    } else if (marker.size > 256) {
      throw const ReaderVaultInvalidData();
    }
    final actual = await _backend.read(_keySlot);
    if (!listEquals(actual.bytes, _keyMarker))
      throw const ReaderVaultKeyRequired();
    _verifiedKeyVersion = actual.version;
  }

  Future<ReaderVaultSyncResult> synchronize({
    required Iterable<Book> books,
    required Map<String, ReadingRun> runs,
    required Map<String, ReaderNote> notes,
    required Map<String, String> shadows,
  }) async {
    final slots = await _backend.list();
    await _verifySlots(slots);
    final knownBooks = {
      for (final book in books) (book.id, book.revision): book,
    };
    final replacements = <String, ReadingRun>{};
    final nextShadows = <String, String>{};
    final nextNotes = Map<String, ReaderNote>.of(notes);
    var waiting = 0;
    for (final entry in slots.entries.where(
      (entry) => entry.key.startsWith(_savePrefix),
    )) {
      final slot = entry.key;
      final id = slot.substring(_savePrefix.length);
      final meta = entry.value;
      if (!_idPattern.hasMatch(id) || meta.size > _saveLimit + 32) {
        throw const ReaderVaultInvalidData();
      }
      final cached = _remoteRunCache[slot];
      final cloud = cached != null && cached.$1 == meta.version
          ? cached.$2
          : await _backend.read(slot);
      final reference = await compute(_readReference, cloud.bytes);
      if (reference.runId != id) throw const ReaderVaultInvalidData();
      final book = knownBooks[reference.book];
      if (book == null) {
        waiting++;
        continue;
      }
      if (cloud.bytes.length <= 256 * 1024) {
        _remoteRunCache.remove(slot);
        _remoteRunCache[slot] = (cloud.version, cloud);
        if (_remoteRunCache.length > 32) {
          _remoteRunCache.remove(_remoteRunCache.keys.first);
        }
      }
      final remoteDigest = _digest(cloud.bytes);
      final local = runs[id];
      if (local == null) {
        replacements[id] = await compute(_readSave, (cloud.bytes, book));
        nextShadows[id] = remoteDigest;
        continue;
      }
      final localBytes = await compute(BookCodec.writeSave, local);
      final localDigest = _digest(localBytes);
      if (localDigest == remoteDigest) {
        nextShadows[id] = localDigest;
        continue;
      }
      if ((local.book.id, local.book.revision) != reference.book) {
        throw const ReaderVaultInvalidData();
      }
      final remote = await compute(_readSave, (cloud.bytes, book));
      if ((local.head.id == remote.head.id && shadows[id] != localDigest) ||
          (local.head.id != remote.head.id &&
              local.events.containsKey(remote.head.id))) {
        await _backend.put(slot, localBytes, cloud.version);
        nextShadows[id] = localDigest;
      } else {
        if (!remote.events.containsKey(local.head.id)) {
          final forkId = _digest(utf8.encode('${local.id}:${local.head.id}'))
              .substring(0, 32);
          final shared = local.history.lastWhere(
            (event) => remote.events.containsKey(event.id),
            orElse: () => local.history.first,
          );
          if (!runs.containsKey(forkId) &&
              !slots.containsKey('$_savePrefix$forkId')) {
            final fork = local.replicaFork(forkId, shared.id);
            final bytes = await compute(BookCodec.writeSave, fork);
            await _backend.put('$_savePrefix$forkId', bytes, 0);
            replacements[forkId] = fork;
            nextShadows[forkId] = _digest(bytes);
          }
        }
        replacements[id] = remote;
        nextShadows[id] = remoteDigest;
      }
    }
    for (final run in runs.values) {
      final slot = '$_savePrefix${run.id}';
      if (slots.containsKey(slot)) continue;
      final bytes = await compute(BookCodec.writeSave, run);
      await _backend.put(slot, bytes, 0);
      nextShadows[run.id] = _digest(bytes);
    }
    for (final entry in slots.entries.where(
      (entry) => entry.key.startsWith(_notePrefix),
    )) {
      if (entry.value.size > _noteLimit + 32)
        throw const ReaderVaultInvalidData();
      final cloud = await _backend.read(entry.key);
      final remote = ReaderNote.fromJson(_object(cloud.bytes));
      if (entry.key != '$_notePrefix${remote.id}')
        throw const ReaderVaultInvalidData();
      final local = notes[remote.id];
      if (local == null) {
        nextNotes[remote.id] = remote;
        continue;
      }
      final localBytes = _encode(local.toJson());
      final localDeleted = local.text == null;
      final remoteDeleted = remote.text == null;
      final order = localDeleted == remoteDeleted
          ? local.updated.compareTo(remote.updated)
          : (localDeleted ? 1 : -1);
      if (order > 0 ||
          (order == 0 &&
              _digest(localBytes).compareTo(_digest(cloud.bytes)) > 0)) {
        await _backend.put(entry.key, localBytes, cloud.version);
      } else {
        nextNotes[remote.id] = remote;
      }
    }
    for (final note in notes.values) {
      final slot = '$_notePrefix${note.id}';
      if (!slots.containsKey(slot))
        await _backend.put(slot, _encode(note.toJson()), 0);
    }
    _remoteRunCache.removeWhere((slot, _) => !slots.containsKey(slot));
    return (
      replacements: replacements,
      notes: nextNotes,
      shadows: nextShadows,
      waitingForBook: waiting,
    );
  }
}

final _keyMarker = Uint8List.fromList(utf8.encode('OxwaldIBook Vault 1'));

bool _readerDataSlot(String key) =>
    key.startsWith(_savePrefix) || key.startsWith(_notePrefix);

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

Uint8List _encode(Object value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

Map<String, Object?> _object(Uint8List bytes) {
  final data = jsonDecode(utf8.decode(bytes));
  if (data is! Map<String, Object?>) throw const ReaderVaultInvalidData();
  return data;
}

({String runId, (String, String) book}) _readReference(Uint8List bytes) {
  if (bytes.length > _saveLimit) throw const ReaderVaultInvalidData();
  final data = _object(bytes);
  final id = data['runId'];
  final book = data['bookId'];
  final revision = data['revision'];
  if (id is! String ||
      book is! String ||
      revision is! String ||
      !_idPattern.hasMatch(id) ||
      !_idPattern.hasMatch(book) ||
      !_idPattern.hasMatch(revision)) {
    throw const ReaderVaultInvalidData();
  }
  return (runId: id, book: (book, revision));
}

ReadingRun _readSave((Uint8List, Book) input) =>
    BookCodec.readLocalSave(input.$1, input.$2);
