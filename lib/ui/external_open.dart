part of 'app.dart';

extension _ExternalOpen on _ShellState {
  void _externalOpenAvailable() {
    _externalOpenPending = true;
    _resumeExternalOpens();
  }

  void _resumeExternalOpens() {
    if (!_externalOpenPending ||
        _drainingExternalOpens ||
        !mounted ||
        _loading ||
        _loadFailed ||
        _busy ||
        !_externalOpenAllowed) {
      return;
    }
    _drainingExternalOpens = true;
    unawaited(_drainExternalOpens());
  }

  Future<void> _drainExternalOpens() async {
    _externalOpenPending = false;
    try {
      while (mounted && !_busy && _externalOpenAllowed) {
        try {
          final request = await ReaderPlatform.takeExternalOpen();
          if (request == null || !mounted) break;
          if (!_externalImports.contains(request.id)) {
            await _handleExternalOpen(request);
          }
          if (!mounted || !_externalOpenAllowed) break;
          if (_externalImports.contains(request.id) &&
              !await _commitExternalImport(request.id)) {
            break;
          }
          await ReaderPlatform.finishExternalOpen(request.id);
        } on MissingPluginException {
          break;
        } on PlatformException {
          if (mounted) _message('Не удалось получить доступ к книге');
          break;
        }
      }
    } finally {
      _drainingExternalOpens = false;
      _resumeExternalOpens();
    }
  }

  Future<void> _handleExternalOpen(
    ({String id, Uri? file, Uri? link, String? mimeType}) request,
  ) async {
    if (request.file case final uri?) {
      await _runExternalImport(
        () =>
            ReaderPlatform.readExternalContent(uri, mimeType: request.mimeType),
        request.id,
      );
    } else if (request.link case final link?) {
      if (link.host == 'open') {
        _openResumeLink(link);
        return;
      }
      try {
        await _importBookAction(parseImportBookLink(link), request.id);
      } on FormatException {
        _message('Не удалось открыть ссылку на книгу');
      }
    }
  }

  void _rememberExternalImport(String id) {
    _externalImports.add(id);
    if (_externalImports.length > 128) {
      _externalImports.remove(_externalImports.first);
    }
  }

  Future<bool> _commitExternalImport(String id) async {
    if (_vaultUi.committed?.externalImports.contains(id) == true) return true;
    final commit = _readerCommit ??= Completer<void>();
    _persist();
    try {
      await commit.future;
      return true;
    } catch (_) {
      _externalAwaitingCommit = true;
      return false;
    }
  }

  void _openResumeLink(Uri link) {
    final target = parseReaderResumeLink(link);
    if (target == null) {
      _message('Не удалось открыть ссылку на книгу');
      return;
    }
    final book = _books
        .where(
          (book) =>
              book.id == target.bookId && book.revision == target.revision,
        )
        .firstOrNull;
    if (book == null) {
      _message('Этой версии книги пока нет на устройстве');
      return;
    }
    if (!_isOnShelf(book)) {
      _message('Эта книга убрана с полки на этом устройстве');
      return;
    }
    final exact = _runs
        .where(
          (run) => run.id == target.runId && bookKey(run.book) == bookKey(book),
        )
        .firstOrNull;
    final run = exact ?? _preferredRun(book);
    if (run != null) {
      _selectRun(run);
    } else {
      _refresh(() => _book = book);
      _go(_Page.book);
    }
  }

  Future<bool> _importBookAction(
    Map<String, Object?> payload,
    String id,
  ) async {
    final uri = importBookContentUri(payload);
    if (uri == null) {
      if (mounted) _message('Передайте файл книги через системное меню');
      return false;
    }
    return _runExternalImport(
      () => ReaderPlatform.readExternalContent(uri),
      id,
    );
  }

  Future<bool> _runExternalImport(
    Future<PickedReaderFile> Function() receive,
    String id,
  ) async {
    if (!mounted || _busy || _loading || _loadFailed || !_externalOpenAllowed) {
      return false;
    }
    final page = _page;
    _refresh(() => _busy = true);
    try {
      final file = await receive();
      if (!mounted || !_externalOpenAllowed) return false;
      final library = _store.importLibrary(_books);
      final preview = await compute(previewReaderFile, (file, library));
      if (!mounted || !_externalOpenAllowed) return false;
      final book = _books
          .where((book) => bookKey(book) == bookKey(preview.book))
          .firstOrNull;
      if (preview.runs.isEmpty) {
        final sources = _revisionSources(preview, book);
        if (sources.isNotEmpty) {
          final update = await _chooseRevisionImport(preview.book, sources);
          if (update == null || !mounted || !_externalOpenAllowed) return false;
          _applyRevisionImport(preview.book, update);
        }
        _rememberExternalImport(id);
        final imported = book ?? preview.book;
        if (book == null && sources.isEmpty) _books.add(imported);
        _hiddenBooks.remove(bookKey(imported));
        final previous = _preferredRun(imported);
        if (previous != null) {
          _selectRun(previous);
        } else {
          _addRun(ReadingRun.start(imported, 'Первое прохождение'));
        }
        return true;
      }
      // Saves and bundles may carry multiple runs. Keep their usual preview
      // and selection step before changing the library.
      final canonical = library
          .where((book) => bookKey(book) == bookKey(preview.book))
          .firstOrNull;
      final bound = canonical == null
          ? preview
          : preview.useLocalBook(canonical);
      if (page != _page) return false;
      final ids = await showDialog<Set<String>>(
        context: context,
        builder: (_) => _ImportDialog(bound, file.name),
      );
      if (ids == null || !mounted || !_externalOpenAllowed) return false;
      final runs = bound.runs.where((run) => ids.contains(run.id)).toList();
      _rememberExternalImport(id);
      _refresh(() {
        if (book == null) _books.add(bound.book);
        _hiddenBooks.remove(bookKey(bound.book));
        _runs.addAll(runs);
        _book = book ?? bound.book;
      });
      _persist();
      _go(runs.isEmpty ? _Page.book : _Page.saves, savesBook: _book);
      return true;
    } on Exception {
      if (mounted) _message('Не удалось открыть файл книги');
      return false;
    } finally {
      if (mounted) {
        _refresh(() => _busy = false);
        _resumeExternalOpens();
      }
    }
  }
}
