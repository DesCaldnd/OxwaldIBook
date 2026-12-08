part of 'app.dart';

class _ReaderVaultUi {
  final notes = <String, ReaderNote>{};
  Map<String, String> shadows = {};
  String? key;
  ReaderVaultSync? sync;
  ReaderSnapshot? committed;
  Timer? timer;
  Timer? pending;
  Future<void> localWrites = Future<void>.value();
  bool loading = true;
  bool active = false;
  bool configuring = false;
  bool retry = false;
  String? status;

  void close() {
    pending?.cancel();
    timer?.cancel();
  }
}

extension _EcosystemReading on _ShellState {
  Future<void> _loadReaderVault() async {
    final account = widget.account;
    final user = account?.userId;
    if (account == null || user == null) return;
    try {
      final local = await _store.loadVaultState();
      final notes = local?['notes'] as List? ?? const [];
      final shadows = local?['shadows'] as Map? ?? const {};
      final key = await const ReaderSecureStorage().read(
        readerVaultStorageKey(account.issuer, user),
      );
      if (!mounted || account.userId != user) return;
      final loaded = notes
          .map(
            (row) => ReaderNote.fromJson(Map<String, Object?>.from(row as Map)),
          )
          .toList();
      ReaderVaultSync? sync;
      var damagedKey = false;
      if (key != null) {
        try {
          sync = _makeVaultSync(account, user, key);
        } on FormatException {
          damagedKey = true;
        }
      }
      _refresh(() {
        _vaultUi.notes
          ..clear()
          ..addEntries(loaded.map((note) => MapEntry(note.id, note)));
        _vaultUi
          ..shadows = Map<String, String>.from(shadows)
          ..key = damagedKey ? null : key
          ..sync = sync
          ..status = damagedKey ? 'Введите ключ восстановления повторно' : null
          ..loading = false;
      });
      _vaultUi.timer?.cancel();
      _vaultUi.timer = Timer.periodic(const Duration(seconds: 45), (_) {
        if (!_foreground) return;
        if (account.isOnline) {
          _scheduleReaderVault();
        } else {
          unawaited(account.refresh());
        }
      });
      _scheduleReaderVault();
    } catch (_) {
      if (mounted && account.userId == user) {
        _refresh(() {
          _vaultUi.loading = false;
          _vaultUi.status =
              'Не удалось прочитать данные синхронизации на устройстве';
        });
      }
    }
  }

  ReaderVaultSync _makeVaultSync(
    ReaderAccount account,
    String user,
    String key,
  ) => ReaderVaultSync(
    makeReaderVaultBackend(
      appId: readerAppId,
      recoveryKey: key,
      channel: account.channel,
      options: () async {
        if (!mounted || account.userId != user) {
          throw const ReaderVaultKeyRequired();
        }
        final options = await account.authenticatedOptions();
        if (!mounted || account.userId != user) {
          throw const ReaderVaultKeyRequired();
        }
        return options;
      },
    ),
  );

  void _scheduleReaderVault() {
    if (!mounted ||
        _vaultUi.loading ||
        _vaultUi.configuring ||
        _vaultUi.sync == null ||
        widget.account?.isOnline != true)
      return;
    if (_vaultUi.active) {
      _vaultUi.retry = true;
      return;
    }
    _vaultUi.pending?.cancel();
    _vaultUi.pending = Timer(const Duration(seconds: 2), () {
      unawaited(_syncReaderVault());
    });
  }

  Future<void> _writeVaultLocal() {
    final state = {
      'notes': [for (final item in _vaultUi.notes.values) item.toJson()],
      'shadows': Map<String, String>.of(_vaultUi.shadows),
    };
    final operation = _vaultUi.localWrites.then(
      (_) => _store.saveVaultState(state),
    );
    _vaultUi.localWrites = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> _syncReaderVault() async {
    final account = widget.account;
    final user = account?.userId;
    final sync = _vaultUi.sync;
    final snapshot = _vaultUi.committed;
    if (!mounted ||
        user == null ||
        account?.isOnline != true ||
        sync == null ||
        snapshot == null ||
        _vaultUi.active ||
        _vaultUi.configuring ||
        _loading ||
        _loadFailed)
      return;
    _vaultUi.active = true;
    try {
      await _vaultUi.localWrites;
      if (!mounted || account?.userId != user) return;
      final originals = {for (final run in snapshot.runs) run.id: run};
      final positions = snapshot.positions;
      final notes = Map<String, ReaderNote>.of(_vaultUi.notes);
      final result = await sync.synchronize(
        books: _store.importLibrary(snapshot.books),
        runs: {
          for (final run in originals.values)
            run.id: positions[run.id] == null
                ? run
                : run.moveAnchor(positions[run.id]!),
        },
        notes: notes,
        shadows: _vaultUi.shadows,
      );
      if (!mounted ||
          account?.userId != user ||
          !identical(_vaultUi.sync, sync))
        return;
      var replace = false;
      var applyNotes = false;
      final nextShadows = Map<String, String>.of(result.shadows);
      _refresh(() {
        for (final entry in result.replacements.entries) {
          final id = entry.key;
          final incoming = entry.value;
          final i = _runs.indexWhere((run) => run.id == id);
          if (i != -1 &&
              (!identical(_runs[i], originals[id]) ||
                  !identical(_positions[id], positions[id]) ||
                  (_page == _Page.reader && _run.id == id))) {
            if (_vaultUi.shadows[id] case final old?) {
              nextShadows[id] = old;
            } else {
              nextShadows.remove(id);
            }
            continue;
          }
          replace = true;
          if (i == -1) {
            _runs.add(incoming);
          } else {
            _runs[i] = incoming;
          }
          if (!_books.any((book) => bookKey(book) == bookKey(incoming.book))) {
            _books.add(incoming.book);
          }
          _positions[id] = incoming.anchor;
          if (_run.id == id) {
            if (bookKey(_book) == bookKey(_run.book)) _book = incoming.book;
            _run = incoming;
          }
        }
        for (final entry in result.notes.entries) {
          final current = _vaultUi.notes[entry.key];
          if (identical(current, notes[entry.key]) &&
              (current?.updated != entry.value.updated ||
                  current?.text != entry.value.text)) {
            _vaultUi.notes[entry.key] = entry.value;
            applyNotes = true;
          }
        }
        _vaultUi.status = result.waitingForBook == 0
            ? 'Сохранения синхронизированы'
            : 'Ожидают импорта нужной редакции книги: ${result.waitingForBook}';
      });
      final shadowsChanged = !mapEquals(_vaultUi.shadows, nextShadows);
      if (replace) {
        final commit = _readerCommit ??= Completer<void>();
        _persist();
        await commit.future;
        if (!mounted || account?.userId != user) return;
      }
      _vaultUi.shadows = nextShadows;
      if (shadowsChanged || applyNotes) await _writeVaultLocal();
    } on VaultDecryptionException {
      if (mounted)
        _refresh(
          () => _vaultUi.status =
              'Для синхронизации введите правильный ключ восстановления',
        );
    } on ReaderVaultKeyRequired {
      if (mounted)
        _refresh(
          () => _vaultUi.status = 'Нужен существующий ключ восстановления',
        );
    } catch (_) {
      if (mounted)
        _refresh(
          () => _vaultUi.status =
              'Синхронизация отложена. Чтение сохраняется на устройстве',
        );
    } finally {
      _vaultUi.active = false;
      if (_vaultUi.retry) {
        _vaultUi.retry = false;
        _scheduleReaderVault();
      }
    }
  }

  Future<void> _configureVault({String? key, required bool generate}) async {
    final account = widget.account;
    final user = account?.userId;
    if (account == null ||
        user == null ||
        _vaultUi.configuring ||
        _vaultUi.active)
      return;
    if (!account.isOnline) {
      _message('Для подключения синхронизации нужен интернет');
      return;
    }
    _refresh(() => _vaultUi.configuring = true);
    try {
      final candidate = generate ? await newReaderRecoveryKey() : key?.trim();
      if (candidate == null || !mounted || account.userId != user) return;
      final sync = _makeVaultSync(account, user, candidate);
      await sync.verifyKey(initialize: generate);
      if (!mounted || account.userId != user) return;
      await const ReaderSecureStorage().write(
        readerVaultStorageKey(account.issuer, user),
        candidate,
      );
      if (!mounted || account.userId != user) return;
      _refresh(() {
        _vaultUi.key = candidate;
        _vaultUi.sync = sync;
        _vaultUi.status = 'Синхронизация подключена';
      });
      if (generate) await _showRecoveryKey(candidate);
    } on FormatException catch (error) {
      if (mounted) _message(error.message);
    } on VaultDecryptionException {
      if (mounted) {
        _message(
          generate
              ? 'Хранилище уже настроено. Введите существующий ключ'
              : 'Этот ключ не подходит к хранилищу',
        );
      }
    } on ReaderVaultKeyRequired {
      if (mounted)
        _message(
          'Введите ключ восстановления, полученный при первом подключении',
        );
    } catch (_) {
      if (mounted) _message('Не удалось подключить синхронизацию');
    } finally {
      if (mounted) {
        _refresh(() => _vaultUi.configuring = false);
        _scheduleReaderVault();
      }
    }
  }

  Future<void> _showRecoveryKey(String key) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Ключ восстановления'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Сохраните ключ в безопасном месте. Введите его на другом устройстве, чтобы открыть зашифрованные сохранения.',
          ),
          const SizedBox(height: 12),
          SelectableText(key),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Готово'),
        ),
      ],
    ),
  );

  Future<void> _enterVaultKey() async {
    final key = await _readingTextDialog(
      'Ключ восстановления',
      limit: 64,
      obscure: true,
    );
    if (key != null && mounted)
      await _configureVault(key: key, generate: false);
  }

  Future<String?> _readingTextDialog(
    String title, {
    required int limit,
    String initial = '',
    bool obscure = false,
  }) => showDialog<String>(
    context: context,
    builder: (_) => _ReaderTextDialog(title, initial, limit, obscure),
  );

  Future<void> _editReadingNote(
    ReadingRun? source, [
    ReaderNote? previous,
  ]) async {
    final run = source == null ? null : _withPosition(source);
    if (run == null && previous == null) return;
    final text = await _readingTextDialog(
      previous == null ? 'Новая заметка' : 'Изменить заметку',
      initial: previous?.text ?? '',
      limit: 2400,
    );
    if (text != null && mounted) {
      await _saveReadingNote(
        previous?.modify(text) ?? ReaderNote.create(run!, text),
      );
    }
  }

  Future<void> _saveReadingNote(ReaderNote note) async {
    final previous = _vaultUi.notes[note.id];
    _refresh(() => _vaultUi.notes[note.id] = note);
    try {
      await _writeVaultLocal();
      _scheduleReaderVault();
    } catch (_) {
      if (mounted && identical(_vaultUi.notes[note.id], note)) {
        _refresh(() {
          if (previous == null) {
            _vaultUi.notes.remove(note.id);
          } else {
            _vaultUi.notes[note.id] = previous;
          }
        });
        _message('Не удалось сохранить заметку');
      }
    }
  }

  void _openNote(ReaderNote note) {
    final candidates = [
      ..._runs.where((run) => run.id == note.runId),
      ..._runs.where((run) => run.id != note.runId),
    ];
    for (final run in candidates) {
      if (bookKey(run.book) == (note.bookId, note.revision) &&
          !run.isBookmark &&
          run.events.containsKey(note.anchor.eventId)) {
        try {
          run.moveAnchor(note.anchor);
          _positions[run.id] = note.anchor;
          _selectRun(run);
          return;
        } catch (_) {
          continue;
        }
      }
    }
    _message('Чтобы перейти к заметке, откройте нужную редакцию книги');
  }

  String get _vaultSummary {
    if (_vaultUi.loading) return 'Проверяем настройки синхронизации';
    if (_vaultUi.key == null) {
      final status =
          _vaultUi.status ?? 'Сохранения доступны на этом устройстве.';
      return '$status Настройка синхронизации находится в «Аккаунте».';
    }
    if (widget.account?.isOnline != true) {
      return 'Сохранено на устройстве. Синхронизация продолжится при подключении к сети.';
    }
    return _vaultUi.status ?? 'Сохранения синхронизируются автоматически';
  }

  Widget _vaultAccountSettings() => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('Синхронизация сохранений'),
    subtitle: Text(_vaultSummary),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        'После настройки сохранения и заметки синхронизируются автоматически. '
        'Ключ восстановления нужен, чтобы открыть зашифрованные данные на другом устройстве.',
        style: TextStyle(color: muted),
      ),
      const SizedBox(height: 8),
      if (!_vaultUi.loading)
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            if (_vaultUi.key == null)
              OutlinedButton(
                onPressed: _vaultUi.configuring
                    ? null
                    : () => _configureVault(generate: true),
                child: const Text('Подключить впервые'),
              ),
            OutlinedButton(
              onPressed: _vaultUi.configuring ? null : _enterVaultKey,
              child: const Text('Ввести ключ восстановления'),
            ),
            if (_vaultUi.key case final key?)
              OutlinedButton(
                onPressed: () => _showRecoveryKey(key),
                child: const Text('Показать ключ восстановления'),
              ),
          ],
        ),
    ],
  );

  Widget _readingNotes(Book book, ReadingRun? run) {
    if (_vaultUi.loading) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section('Заметки'),
        if (run != null)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => _editReadingNote(run),
              child: const Text('Добавить заметку'),
            ),
          ),
        for (final note in _vaultUi.notes.values)
          if (note.text != null &&
              (note.bookId, note.revision) == bookKey(book))
            Row(
              children: [
                Expanded(
                  child: ListTile(
                    title: Text(note.text!),
                    onTap: () => _openNote(note),
                  ),
                ),
                IconButton(
                  tooltip: 'Изменить заметку',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _editReadingNote(run, note),
                ),
                IconButton(
                  tooltip: 'Удалить заметку',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () async {
                    if (await _confirm('Удалить заметку?', '', 'Удалить') &&
                        mounted) {
                      await _saveReadingNote(note.modify(null));
                    }
                  },
                ),
              ],
            ),
      ],
    );
  }
}

class _ReaderTextDialog extends StatefulWidget {
  const _ReaderTextDialog(this.title, this.initial, this.limit, this.obscure);

  final String title;
  final String initial;
  final int limit;
  final bool obscure;

  @override
  State<_ReaderTextDialog> createState() => _ReaderTextDialogState();
}

class _ReaderTextDialogState extends State<_ReaderTextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      obscureText: widget.obscure,
      enableSuggestions: !widget.obscure,
      autocorrect: !widget.obscure,
      minLines: 1,
      maxLines: widget.obscure ? 1 : 5,
      maxLength: widget.limit,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          final text = _controller.text.trim();
          if (text.isNotEmpty) Navigator.pop(context, text);
        },
        child: const Text('Сохранить'),
      ),
    ],
  );
}
