part of 'app.dart';

extension _Transfer on _ShellState {
  Future<void> _pickImport() async {
    if (_busy || _drainingExternalOpens) return;
    _refresh(() => _busy = true);
    try {
      final file = await ReaderPlatform.openFile();
      if (file == null || !mounted) return;
      final library = _store.importLibrary(_books);
      var preview = await compute(previewReaderFile, (file, library));
      if (!mounted) return;
      final existing = _books
          .where((book) => bookKey(book) == bookKey(preview.book))
          .firstOrNull;
      final canonical = library
          .where((book) => bookKey(book) == bookKey(preview.book))
          .firstOrNull;
      if (canonical != null) preview = preview.useLocalBook(canonical);
      final sources = _revisionSources(preview, existing);
      if (sources.isNotEmpty) {
        final update = await _chooseRevisionImport(preview.book, sources);
        if (update == null || !mounted) return;
        _applyRevisionImport(preview.book, update);
        _persist();
        _go(_Page.book);
        _message(
          update.previous == null ? 'Книга добавлена' : 'Книга обновлена',
        );
        return;
      }
      final selection = await showDialog<Set<String>>(
        context: context,
        builder: (_) => _ImportDialog(preview, file.name),
      );
      if (selection == null || !mounted) return;
      final imports = preview.runs
          .where((run) => selection.contains(run.id))
          .toList();
      _refresh(() {
        if (existing == null) _books.add(preview.book);
        _hiddenBooks.remove(bookKey(preview.book));
        _runs.addAll(imports);
        _book = existing ?? preview.book;
      });
      _persist();
      _go(imports.isEmpty ? _Page.book : _Page.saves, savesBook: _book);
      _message(
        imports.isEmpty
            ? 'Книга добавлена'
            : 'Импортировано прохождений: ${imports.length}',
      );
    } catch (error) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Не удалось открыть файл'),
            content: const Text(
              'Проверьте формат файла. Для сохранения в библиотеке должна быть книга нужной редакции.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) {
        _refresh(() => _busy = false);
        _resumeExternalOpens();
      }
    }
  }

  String _fileName(Book book) {
    final name = book.id.toString().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return name.isEmpty ? 'oxwald' : name;
  }

  Future<void> _exportSave(ReadingRun run) => _export(
    '${_fileName(run.book)}.oxibooksave',
    () => compute(BookCodec.writeSave, _withPosition(run)),
  );

  Future<void> _exportPack(Book book, ReadingRun? active) async {
    final runs = _bookRuns(book);
    final ids = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _PackDialog(runs, active?.id),
    );
    if (ids == null || !mounted) return;
    await _export(
      '${_fileName(book)}.oxibookpack',
      () => compute(packArchive, (
        book,
        runs.where((run) => ids.contains(run.id)).map(_withPosition).toList(),
      )),
    );
  }

  Future<void> _export(String name, Future<Uint8List> Function() bytes) =>
      _saveExternal(() async {
        final contents = await bytes();
        return mounted && await ReaderPlatform.saveFile(name, contents);
      });

  Future<void> _saveAuthorSkill() => _saveExternal(
    ReaderPlatform.saveAuthorSkill,
    message: 'Навык автора сохранён',
  );

  Future<void> _saveExternal(
    Future<bool> Function() save, {
    String message = 'Файл сохранён',
  }) async {
    if (_busy || _drainingExternalOpens) return;
    _refresh(() => _busy = true);
    try {
      final saved = await save();
      if (saved && mounted) _message(message);
    } catch (error) {
      if (mounted) _message('Не удалось сохранить файл');
    } finally {
      if (mounted) {
        _refresh(() => _busy = false);
        _resumeExternalOpens();
      }
    }
  }
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog(this.preview, this.fileName);
  final ImportPreview preview;
  final String fileName;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  late final _selected = widget.preview.runs.map((run) => run.id).toSet();

  @override
  Widget build(BuildContext context) {
    final book = widget.preview.book;
    final runs = widget.preview.runs;
    final save = widget.fileName.toLowerCase().endsWith('.oxibooksave');
    return AlertDialog(
      title: const Text('Добавить в библиотеку'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 66, child: _Cover(book)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      style: const TextStyle(fontFamily: 'serif', fontSize: 20),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${book.author}\nРедакция ${book.revision}',
                      style: const TextStyle(color: muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (runs.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('Прохождения'),
            for (final run in runs)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(run.name),
                subtitle: Text(run.scene.title),
                value: _selected.contains(run.id),
                onChanged: (checked) => setState(() {
                  if (checked == true) {
                    _selected.add(run.id);
                  } else {
                    _selected.remove(run.id);
                  }
                }),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: save && _selected.isEmpty
              ? null
              : () => Navigator.pop(context, _selected),
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}

class _PackDialog extends StatefulWidget {
  const _PackDialog(this.runs, this.active);
  final List<ReadingRun> runs;
  final String? active;

  @override
  State<_PackDialog> createState() => _PackDialogState();
}

class _PackDialogState extends State<_PackDialog> {
  late final _selected = <String>{if (widget.active case final active?) active};
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Прохождения в комплекте'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final run in widget.runs)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(run.name),
            subtitle: Text(run.scene.title),
            value: _selected.contains(run.id),
            onChanged: (checked) => setState(() {
              if (checked == true) {
                _selected.add(run.id);
              } else {
                _selected.remove(run.id);
              }
            }),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _selected),
        child: const Text('Экспорт'),
      ),
    ],
  );
}
