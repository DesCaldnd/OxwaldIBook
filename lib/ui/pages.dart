part of 'app.dart';

extension _Pages on _ShellState {
  Widget _pageContent() => switch (_page) {
    _Page.library => _libraryPage(),
    _Page.book => _bookPage(),
    _Page.journal => _journalPage(),
    _Page.map => const SizedBox.shrink(),
    _Page.saves => _savesPage(),
    _Page.account => _accountPage(),
    _Page.settings => SettingsView(
      settings: _settings,
      change: _changeSettings,
      back: _back,
      openCheats: _cheats,
    ),
    _Page.cheat => _CheatView(run: _run, apply: _edit, back: _back),
    _Page.reader => const SizedBox.shrink(),
  };

  Widget _accountPage() {
    final account = widget.account;
    final userId = account?.userId;
    if (account == null || userId == null) return const SizedBox.shrink();
    return ReaderAccountPage(
      userId: userId,
      email: account.email,
      online: account.isOnline,
      loadTotals: () => ReaderPulseHistory(account.channel, () async {
        if (!mounted || account.userId != userId) {
          throw StateError('Account changed');
        }
        final options = await account.authenticatedOptions();
        if (!mounted || account.userId != userId) {
          throw StateError('Account changed');
        }
        return options;
      }).totals(),
      signOut: () async {
        final confirmed = await _confirm(
          'Выйти из OxwaldPass?',
          'Сохранения останутся на этом устройстве. Чтобы открыть их, снова войдите в этот аккаунт.',
          'Выйти',
        );
        if (!confirmed || !mounted || account.userId != userId) return;
        if (_debounce?.isActive == true || _writing) {
          _debounce?.cancel();
          final commit = _readerCommit ??= Completer<void>();
          _persist();
          try {
            await commit.future;
          } catch (_) {
            // A storage failure must still allow explicit sign-out.
          }
        }
        if (mounted && account.userId == userId) await account.signOut();
      },
    );
  }

  Widget _stack(List<Widget> children) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: children,
  );

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 10),
    child: Text(
      title,
      style: const TextStyle(fontFamily: 'serif', fontSize: 24),
    ),
  );

  Widget _hero(Book book) {
    final candidate = _preferredRun(book);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xff3c486d)),
        gradient: const RadialGradient(
          center: Alignment.topLeft,
          radius: 1.3,
          colors: [Color(0xff344775), Color(0xff1c2746)],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            SizedBox(
              width: (constraints.maxWidth * .35).clamp(58.0, 150.0),
              child: _Cover(book),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (book.genre.isNotEmpty) Eyebrow(book.genre),
                  const SizedBox(height: 8),
                  Text(
                    book.title,
                    style: const TextStyle(
                      fontFamily: 'serif',
                      fontSize: 25,
                      height: 1.08,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    candidate?.scene.title ?? book.author,
                    style: const TextStyle(color: muted),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => candidate == null
                        ? _addRun(ReadingRun.start(book, 'Первое прохождение'))
                        : _selectRun(candidate),
                    child: Text(
                      candidate == null ? 'Читать →' : 'Продолжить →',
                    ),
                  ),
                  if (candidate != null)
                    TextButton(
                      onPressed: () => _showRecap(candidate),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        alignment: Alignment.centerLeft,
                      ),
                      child: const Text(_recapLabel),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  ReadingRun? _preferredRun(Book book) {
    if (bookKey(_run.book) == bookKey(book) && !_run.isBookmark) return _run;
    for (final run in _runs.reversed) {
      if (!run.isBookmark && bookKey(run.book) == bookKey(book)) return run;
    }
    return null;
  }

  List<ReadingRun> _bookRuns(Book book) =>
      _runs.where((run) => bookKey(run.book) == bookKey(book)).toList();

  bool _isOnShelf(Book book) => !_hiddenBooks.contains(bookKey(book));

  Book? get _shelfFeatured => _isOnShelf(_run.book)
      ? _run.book
      : _runs.reversed
                .where((run) => !run.isBookmark && _isOnShelf(run.book))
                .firstOrNull
                ?.book ??
            _books.where(_isOnShelf).firstOrNull;

  void _readShelfBook(Book book) {
    final run = _preferredRun(book);
    if (run == null) {
      _addRun(ReadingRun.start(book, 'Первое прохождение'));
    } else {
      _selectRun(run);
    }
  }

  Future<void> _hideFromShelf(Book book) async {
    if (_busy || !_isOnShelf(book)) return;
    final confirmed = await _confirm(
      'Убрать с полки?',
      '«${book.title}» исчезнет с полки. Прохождения и файлы сохранятся. '
          'Чтобы вернуть книгу на полку, импортируйте эту редакцию снова.',
      'Убрать с полки',
    );
    if (!confirmed || !mounted || _busy) return;
    _refresh(() => _hiddenBooks.add(bookKey(book)));
    if (_page == _Page.book) _go(_Page.library);
    _persist();
  }

  Widget _libraryPage() {
    final shelf = _books.where(_isOnShelf).toList();
    final featured = _shelfFeatured;
    return _stack([
      const PageHeading('Библиотека'),
      if (_ecosystem case final tasks?) _updateBanner(tasks),
      if (featured != null) _hero(featured),
      _section('Моя полка'),
      if (shelf.isEmpty) const Text('На полке пока нет книг.'),
      for (final book in shelf)
        Tile(
          book.title,
          '${book.id == _books.first.id ? 'Демокнига' : book.author} · редакция ${book.revision} · '
          '${_bookRuns(book).where((run) => !run.isBookmark).length} прохожд.',
          icon: Icons.auto_stories_outlined,
          onLongPress: () => _hideFromShelf(book),
          onTap: () {
            _book = book;
            _go(_Page.book);
          },
        ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _pickImport,
              icon: const Icon(Icons.add),
              label: const Text('Добавить в библиотеку'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _saveAuthorSkill,
              icon: const Icon(Icons.download_outlined),
              label: const Text('Скачать навык автора'),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _bookPage() => _stack([
    TextButton.icon(
      style: TextButton.styleFrom(alignment: Alignment.centerLeft),
      onPressed: _back,
      icon: const Icon(Icons.chevron_left),
      label: const Text('Полка'),
    ),
    Eyebrow(identical(_book, _books.first) ? 'Демокнига' : _book.author),
    const SizedBox(height: 8),
    _hero(_book),
    const SizedBox(height: 12),
    Text(_book.description, style: const TextStyle(color: muted)),
    const SizedBox(height: 6),
    Text(
      '${_book.author} · редакция ${_book.revision}',
      style: const TextStyle(color: muted),
    ),
    _section('Прохождения'),
    for (final run in _bookRuns(_book).where((run) => !run.isBookmark))
      _runTile(run),
    const SizedBox(height: 10),
    Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: () => _addRun(
              ReadingRun.start(
                _book,
                'Прохождение ${_bookRuns(_book).length + 1}',
              ),
            ),
            child: const Text('Начать сначала'),
          ),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () {
                    final book = _book;
                    _export(
                      '${_fileName(book)}.oxibook',
                      () => compute(BookCodec.writeBook, book),
                    );
                  },
            child: const Text('Экспорт .oxibook'),
          ),
          if (_isOnShelf(_book))
            OutlinedButton(
              onPressed: _busy ? null : () => _hideFromShelf(_book),
              child: const Text('Убрать с полки'),
            ),
        ],
      ),
    ),
  ]);

  Widget _runTile(ReadingRun run) => Tile(
    run.name,
    '${run.scene.title}${run.id == _run.id
        ? ' · открыто'
        : run.isBookmark
        ? ' · закладка'
        : ''}',
    icon: run.isBookmark ? Icons.bookmark_outline : Icons.history,
    onTap: () => _selectRun(run),
    action: IconButton(
      tooltip: _recapLabel,
      icon: const Icon(Icons.subject_outlined),
      onPressed: () => _showRecap(run),
    ),
  );

  Widget _journalPage() {
    const names = ['Задания', 'Факты', 'Показатели'];
    final quests = _run.book.quests.where(
      (quest) => _run.questStatus(quest) != QuestStatus.hidden,
    );
    final facts = _run.book.variables.values.where(
      (variable) =>
          variable.fact != null &&
          (variable.when?.matches(_run.state) ??
              _run.state[variable.id] == true),
    );
    final scores = _run.book.variables.values.where(
      (variable) =>
          variable.type == VariableType.integer &&
          (variable.when?.matches(_run.state) ?? true),
    );
    return _stack([
      const PageHeading('Журнал'),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (var i = 0; i < names.length; i++)
            ChoiceChip(
              label: Text(names[i]),
              selected: i == _journalTab,
              selectedColor: selected,
              showCheckmark: false,
              onSelected: (_) => _refresh(() => _journalTab = i),
            ),
        ],
      ),
      const SizedBox(height: 12),
      switch (_journalTab) {
        0 =>
          quests.isEmpty
              ? const Text('Известные задания появятся здесь.')
              : _stack([
                  for (final quest in quests)
                    Tile(
                      quest.title,
                      switch (_run.questStatus(quest)) {
                        QuestStatus.completed => 'Завершено',
                        QuestStatus.available => 'Доступно',
                        QuestStatus.skipped => 'Пропущено',
                        _ => 'Недоступно',
                      },
                      icon: _run.questStatus(quest) == QuestStatus.completed
                          ? Icons.check_circle_outline
                          : Icons.circle_outlined,
                    ),
                ]),
        1 =>
          facts.isEmpty
              ? const Text('Известные факты появятся здесь.')
              : _stack([
                  for (final variable in facts)
                    Tile(
                      variable.fact!,
                      variable.label,
                      icon: Icons.info_outline,
                    ),
                ]),
        _ =>
          scores.isEmpty
              ? const Text('Известные показатели появятся здесь.')
              : _stack([
                  for (final score in scores)
                    Tile(
                      score.label,
                      '${_run.state[score.id]}',
                      icon: Icons.bar_chart,
                    ),
                ]),
      },
    ]);
  }

  Widget _mapPage() {
    final history = _run.history;
    final source = _runs
        .where((candidate) => candidate.id == _run.parentRunId)
        .firstOrNull;
    final branches = <String, List<ReadingRun>>{};
    for (final other in _runs) {
      if (other.parentRunId == _run.id && other.splitEventId != null) {
        branches.putIfAbsent(other.splitEventId!, () => []).add(other);
      }
    }
    String subtitle(int index, ReadingEvent event) {
      if (event.kind == EventKind.edit) return 'Правка состояния';
      if (index + 1 == history.length) return 'Вы здесь';
      final choices = _run.book.scenes[event.sceneId]!.choices;
      return choices
              .where((choice) => choice.id == history[index + 1].choiceId)
              .firstOrNull
              ?.label ??
          'Посещено';
    }

    Widget column(Widget content) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: SizedBox(width: double.infinity, child: content),
      ),
    );

    return ListView.builder(
      key: const ValueKey(_Page.map),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      itemCount: history.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return column(
            _stack([
              const PageHeading('Карта пути'),
              Text(
                '${_run.name} · посещённые сцены',
                style: const TextStyle(color: muted),
              ),
              if (source != null)
                Tile(
                  source.name,
                  'Исходное прохождение',
                  icon: Icons.account_tree_outlined,
                  onTap: () => _selectRun(source),
                ),
              const SizedBox(height: 12),
            ]),
          );
        }
        if (index == history.length + 1) {
          return column(
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton(
                onPressed: () => _go(_Page.saves),
                child: const Text('Все ветки и закладки'),
              ),
            ),
          );
        }
        final event = history[index - 1];
        return column(
          Container(
            margin: const EdgeInsets.only(left: 6),
            padding: const EdgeInsets.only(left: 12),
            decoration: const BoxDecoration(
              border: Border(
                left: BorderSide(color: Color(0xff536895), width: 2),
              ),
            ),
            child: _stack([
              Tile(
                _run.book.scenes[event.sceneId]!.title,
                subtitle(index - 1, event),
                icon: event.kind == EventKind.edit
                    ? Icons.edit_note
                    : Icons.timeline,
                onTap: () => _go(
                  _Page.reader,
                  jump: ReadingAnchor(
                    eventId: event.id,
                    paragraph: -1,
                    offset: 0,
                  ),
                ),
              ),
              for (final branch in branches[event.id] ?? const <ReadingRun>[])
                Padding(
                  padding: const EdgeInsets.only(left: 16),
                  child: Tile(
                    branch.name,
                    branch.isBookmark ? 'Закладка' : 'Ответвление',
                    icon: Icons.subdirectory_arrow_right,
                    onTap: () => _selectRun(branch),
                  ),
                ),
            ]),
          ),
        );
      },
    );
  }

  Widget _savesPage() => _stack([
    const PageHeading('Сохранения'),
    const Eyebrow('Прохождения и закладки'),
    const SizedBox(height: 8),
    for (final run in _runs) ...[
      _runTile(run),
      for (final checkpoint in run.checkpoints)
        Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Tile(
            checkpoint.name,
            'Контрольная точка · ${run.name}',
            icon: Icons.bookmark_border,
            onTap: () => _addRun(
              run.openCheckpoint(
                checkpoint,
                'Из закладки · ${_runs.length + 1}',
              ),
            ),
          ),
        ),
    ],
    const SizedBox(height: 14),
    Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        FilledButton(onPressed: _mark, child: const Text('Создать закладку')),
        OutlinedButton(
          onPressed: _busy ? null : _exportSave,
          child: const Text('Экспорт .oxibooksave'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _pickImport,
          child: const Text('Импорт .oxibooksave'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _exportPack,
          child: const Text('Экспорт .oxibookpack'),
        ),
      ],
    ),
    if (widget.account != null) _readerVaultPanel(),
  ]);
}

class _Cover extends StatelessWidget {
  const _Cover(this.book);
  final Book book;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 2 / 3,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xff8d806e)),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff223b5c), Color(0xff101a31)],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x80080e21),
            offset: Offset(3, 5),
            blurRadius: 14,
          ),
        ],
      ),
      child: book.cover != null
          ? Padding(
              padding: const EdgeInsets.all(1),
              child: LayoutBuilder(
                builder: (context, constraints) => Image.memory(
                  book.cover!,
                  cacheWidth:
                      (constraints.maxWidth *
                              MediaQuery.devicePixelRatioOf(context))
                          .ceil()
                          .clamp(1, 768),
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => _fallback(),
                ),
              ),
            )
          : _fallback(),
    ),
  );

  Widget _fallback() => LayoutBuilder(
    builder: (context, constraints) => Padding(
      padding: const EdgeInsets.all(7),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0x99bb9c70)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: Column(
            children: [
              const SizedBox(height: 6),
              Expanded(
                child: FittedBox(
                  alignment: Alignment.topCenter,
                  fit: BoxFit.scaleDown,
                  child: SizedBox(
                    width: math.max(1, constraints.maxWidth - 28),
                    child: Text(
                      book.title.toUpperCase(),
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: const Color(0xffebd3af),
                        fontSize: (constraints.maxWidth / 9)
                            .clamp(9, 17)
                            .toDouble(),
                        fontFamily: 'serif',
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: constraints.maxHeight * .37,
                width: double.infinity,
                child: CustomPaint(painter: _CoverIllustration()),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CoverIllustration extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = const Color(0xffc5a277)
      ..strokeWidth = .8
      ..style = PaintingStyle.stroke;
    final w = size.width;
    final h = size.height;
    final station = Path()
      ..moveTo(w * .02, h * .42)
      ..lineTo(w * .5, h * .07)
      ..lineTo(w * .98, h * .42)
      ..lineTo(w * .98, h * .95)
      ..lineTo(w * .02, h * .95)
      ..close();
    canvas.drawPath(station, ink);
    canvas.drawLine(Offset(w * .02, h * .45), Offset(w * .98, h * .45), ink);
    for (var i = 1; i < 5; i++) {
      canvas.drawLine(
        Offset(w * i / 5, h * .45),
        Offset(w * i / 5, h * .95),
        ink,
      );
    }
    for (var i = 0; i < 3; i++) {
      final inset = i * .075;
      canvas.drawArc(
        Rect.fromLTWH(
          w * (.19 + inset),
          h * (.26 + inset),
          w * (.62 - 2 * inset),
          h,
        ),
        math.pi,
        math.pi,
        false,
        ink,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CoverIllustration oldDelegate) => false;
}

class _CheatView extends StatefulWidget {
  const _CheatView({
    required this.run,
    required this.apply,
    required this.back,
  });
  final ReadingRun run;
  final ValueChanged<Map<String, Object>> apply;
  final VoidCallback back;

  @override
  State<_CheatView> createState() => _CheatViewState();
}

class _CheatViewState extends State<_CheatView> {
  final _form = GlobalKey<FormState>();
  final _edits = <String, Object>{};

  @override
  Widget build(BuildContext context) => Form(
    key: _form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PageHeading('Чит-меню'),
        const Text(
          'Изменения применяются к текущей сцене. Прежнее состояние сохранится отдельной закладкой.',
          style: TextStyle(color: muted),
        ),
        const SizedBox(height: 14),
        for (final variable in widget.run.book.variables.values.where(
          (variable) => variable.editable,
        ))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _field(variable),
          ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: () {
                if (_form.currentState!.validate()) {
                  _form.currentState!.save();
                  widget.apply(_edits);
                }
              },
              child: const Text('Применить'),
            ),
            TextButton(onPressed: widget.back, child: const Text('Назад')),
          ],
        ),
      ],
    ),
  );

  Widget _field(Variable variable) {
    final current = widget.run.state[variable.id]!;
    return switch (variable.type) {
      VariableType.boolean => SwitchListTile(
        tileColor: panel,
        title: Text(variable.label),
        value: (_edits[variable.id] ?? current) as bool,
        onChanged: (value) => setState(() => _edits[variable.id] = value),
      ),
      VariableType.enumeration => DropdownButtonFormField<String>(
        initialValue: (_edits[variable.id] ?? current) as String,
        decoration: InputDecoration(labelText: variable.label),
        items: [
          for (final value in variable.values)
            DropdownMenuItem(value: value, child: Text(value)),
        ],
        onChanged: (value) => setState(() => _edits[variable.id] = value!),
      ),
      VariableType.integer => TextFormField(
        initialValue: current.toString(),
        keyboardType: const TextInputType.numberWithOptions(signed: true),
        decoration: InputDecoration(
          labelText: '${variable.label} (${variable.min}–${variable.max})',
        ),
        validator: (value) {
          final number = int.tryParse(value ?? '');
          if (number == null ||
              number < variable.min! ||
              number > variable.max!)
            return 'Число вне диапазона';
          return null;
        },
        onSaved: (value) => _edits[variable.id] = int.parse(value!),
      ),
    };
  }
}
