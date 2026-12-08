part of 'app.dart';

typedef _RevisionImport = ({Book? previous, List<ReadingRun> copies});

extension _BookRevisions on _ShellState {
  List<Book> _revisionSources(ImportPreview preview, Book? existing) =>
      !preview.isStandaloneBook || existing != null
      ? const []
      : _books
            .where((book) => book.id == preview.book.id && _isOnShelf(book))
            .toList();

  Future<_RevisionImport?> _chooseRevisionImport(
    Book incoming,
    List<Book> sources,
  ) async {
    final selected = await showDialog<({Book? previous})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Новая редакция книги'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text('«${incoming.title}» · редакция ${incoming.revision}'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, (previous: null)),
            child: const Text('Оставить обе версии'),
          ),
          for (final source in sources)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, (previous: source)),
              child: Text('Обновить редакцию ${source.revision}'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return null;
    final previous = selected.previous;
    if (previous == null) {
      return (previous: null, copies: const <ReadingRun>[]);
    }

    while (mounted && _isOnShelf(previous)) {
      final originals = _bookRuns(previous);
      final positions = [for (final run in originals) _positions[run.id]];
      final active = _run;
      final ordered = [
        for (final run in originals)
          if (run.id != active.id) _withPosition(run),
        if (originals.contains(active)) _withPosition(active),
      ];
      final transferred = await compute(BookCodec.copyCompatibleRuns, (
        incoming,
        ordered,
      ));
      if (!mounted || !_isOnShelf(previous)) return null;
      final copies = transferred.useLocalBook(incoming).runs;
      final remaining = originals.length - copies.length;
      final confirmed = await _confirm(
        'Обновить книгу?',
        'Редакция ${incoming.revision} заменит на полке редакцию '
            '${previous.revision}.\n\n'
            'Совместимых прохождений и закладок для переноса: ${copies.length}. '
            'Доступны только в прежней редакции: $remaining. '
            'Прежняя книга и все её сохранения будут доступны через «Версии книги».',
        'Обновить',
      );
      if (!confirmed || !mounted || !_isOnShelf(previous)) return null;
      // Vault can receive a new version of a run while the dialog is open.
      final current = _bookRuns(previous);
      if (listEquals(current, originals) &&
          listEquals([
            for (final run in current) _positions[run.id],
          ], positions)) {
        return (previous: previous, copies: copies);
      }
    }
    return null;
  }

  void _applyRevisionImport(Book incoming, _RevisionImport update) {
    _refresh(() {
      if (!_books.any((book) => bookKey(book) == bookKey(incoming))) {
        _books.add(incoming);
      }
      _book = incoming;
      _runs.addAll(update.copies);
      if (update.previous case final previous?) {
        final old = bookKey(previous);
        _hiddenBooks.add(old);
        _revisionUpdates[bookKey(incoming)] = old;
        if (_preferredRun(incoming) case final run?
            when bookKey(_run.book) == old) {
          _run = run;
        }
      }
    });
  }

  List<Book> _relatedRevisions(Book book) {
    final related = {bookKey(book)};
    var changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry(key: next, value: previous)
          in _revisionUpdates.entries) {
        if (related.contains(next)) {
          changed = related.add(previous) || changed;
        } else if (related.contains(previous)) {
          changed = related.add(next) || changed;
        }
      }
    }
    related.remove(bookKey(book));
    return _books.reversed
        .where((book) => related.contains(bookKey(book)))
        .toList();
  }

  Future<void> _switchRevision(Book current) async {
    final revisions = _relatedRevisions(current);
    final target = await showDialog<Book>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Версии книги'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text('Текущая редакция: ${current.revision}'),
          ),
          for (final revision in revisions)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, revision),
              child: Text('Переключить на ${revision.revision}'),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (target == null || !mounted || _busy || !_isOnShelf(current)) return;
    _refresh(() {
      final old = bookKey(current);
      _hiddenBooks.add(old);
      _hiddenBooks.remove(bookKey(target));
      _book = target;
      if (_preferredRun(target) case final run?
          when bookKey(_run.book) == old) {
        _run = run;
      }
    });
    _persist();
  }
}
