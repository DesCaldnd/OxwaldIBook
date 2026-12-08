import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:oxwald_design/oxwald_design.dart' show OxwaldUpdateBanner;
import 'package:oxwald_vault/oxwald_vault.dart' show VaultDecryptionException;

import '../domain/oxibook.dart';
import '../domain/reader_import.dart';
import '../ecosystem/reader_account.dart';
import '../ecosystem/reader_activity.dart';
import '../ecosystem/reader_ecosystem_tasks.dart';
import '../ecosystem/reader_identity.dart';
import '../ecosystem/reader_pulse_history.dart';
import '../ecosystem/reader_update.dart';
import '../ecosystem/reader_vault.dart';
import '../platform/reader_platform.dart';
import 'reader_account_page.dart';
import 'reader_login.dart';
import 'reader_store.dart';
import 'reader_view.dart';
import 'settings_view.dart';
import 'styles.dart';

part 'pages.dart';
part 'reader_graph.dart';
part 'external_open.dart';
part 'ecosystem_tasks.dart';
part 'ecosystem_reading.dart';
part 'story_context.dart';
part 'transfer.dart';
part 'book_revisions.dart';

enum _Page {
  library,
  book,
  reader,
  journal,
  map,
  saves,
  account,
  settings,
  cheat,
}

class OxwaldIBookApp extends StatelessWidget {
  const OxwaldIBookApp({super.key, required ReaderAccount account})
    : account = account;

  @visibleForTesting
  const OxwaldIBookApp.localTesting({super.key}) : account = null;

  final ReaderAccount? account;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'OxwaldIBook',
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: const [Locale('ru')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: appTheme(),
    home: account == null ? const _Shell() : _AccountGate(account: account!),
  );
}

class _AccountGate extends StatefulWidget {
  const _AccountGate({required this.account});

  final ReaderAccount account;

  @override
  State<_AccountGate> createState() => _AccountGateState();
}

class _AccountGateState extends State<_AccountGate>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    widget.account.setForeground(
      state == null || state == AppLifecycleState.resumed,
    );
    unawaited(widget.account.restore());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.account.setForeground(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.account.setForeground(state == AppLifecycleState.resumed);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.account,
    builder: (context, _) {
      final account = widget.account;
      if (account.restoring) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      if (!account.isAuthenticated) return ReaderLogin(account: account);
      return _Shell(key: ValueKey(account.userId), account: account);
    },
  );
}

class _Shell extends StatefulWidget {
  const _Shell({super.key, this.account});

  final ReaderAccount? account;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> with WidgetsBindingObserver {
  final _books = <Book>[];
  final _hiddenBooks = <BookKey>{};
  final _revisionUpdates = <BookKey, BookKey>{};
  final _runs = <ReadingRun>[];
  final _positions = <String, ReadingAnchor>{};
  final _externalImports = <String>{};
  late final ReaderEcosystemTasks? _ecosystem;
  final _vaultUi = _ReaderVaultUi();
  bool _foreground = true;
  late final _store = ReaderStore(userId: widget.account?.userId);
  ReadingSettings _settings = ReadingSettings();
  late Book _book;
  late ReadingRun _run;
  _Page _page = _Page.library;
  _Page _previous = _Page.library;
  _Page _cheatPrevious = _Page.settings;
  bool _loading = true;
  bool _loadFailed = false;
  bool _panels = false;
  bool _busy = false;
  bool _drainingExternalOpens = false;
  bool _externalOpenPending = false;
  bool _externalAwaitingCommit = false;
  int _journalTab = 0;
  ReadingAnchor? _jump;
  Timer? _debounce;
  bool _writing = false;
  bool _writePending = false;
  Completer<void>? _readerCommit;
  String? _storageWarning;

  bool get _externalOpenAllowed => widget.account?.isAuthenticated ?? true;

  @override
  void initState() {
    super.initState();
    final account = widget.account;
    _ecosystem = account == null ? null : ReaderEcosystemTasks(account);
    account?.addListener(_scheduleReaderVault);
    WidgetsBinding.instance.addObserver(this);
    ReaderPlatform.listenForExternalOpen(_externalOpenAvailable);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ReaderPlatform.listenForExternalOpen(null);
    widget.account?.removeListener(_scheduleReaderVault);
    _vaultUi.close();
    _debounce?.cancel();
    _ecosystem?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _ecosystem?.setReading(false);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _debounce?.cancel();
      _persist();
    }
    if (state == AppLifecycleState.resumed && !_loading && !_loadFailed) {
      _applyWindow();
      _scheduleReaderVault();
      _externalOpenAvailable();
    }
  }

  Future<void> _load() async {
    try {
      final anthology = await rootBundle.load('assets/station.oxibook');
      final previous = await rootBundle.load('assets/station-v1.0.0.oxibook');
      Uint8List bytes(ByteData data) =>
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final snapshot = await _store.load(bytes(anthology), bytes(previous));
      final runs = List<ReadingRun>.of(snapshot.runs);
      if (runs.isEmpty)
        runs.add(ReadingRun.start(snapshot.books.first, 'Первое прохождение'));
      if (!mounted) return;
      setState(() {
        _books
          ..clear()
          ..addAll(snapshot.books);
        _hiddenBooks
          ..clear()
          ..addAll(snapshot.hiddenBooks);
        _revisionUpdates
          ..clear()
          ..addAll(snapshot.revisionUpdates);
        _runs
          ..clear()
          ..addAll(runs);
        _run = runs.firstWhere(
          (run) => run.id == snapshot.active,
          orElse: () => runs.first,
        );
        _book = _run.book;
        _settings = ReadingSettings.fromJson(snapshot.settings);
        _positions
          ..clear()
          ..addAll(snapshot.positions);
        _externalImports
          ..clear()
          ..addAll(snapshot.externalImports);
        _loading = false;
        _loadFailed = false;
      });
      _ecosystem?.setHiddenBooks(snapshot.hiddenBooks);
      await ReaderPlatform.setOrientation(_settings.orientation);
      _applyWindow();
      _vaultUi.committed = snapshot;
      unawaited(_loadReaderVault());
      if (snapshot.legacy) _persist();
      _externalOpenAvailable();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  ReadingRun _withPosition(ReadingRun run) {
    final anchor = _positions[run.id];
    return anchor == null ? run : run.moveAnchor(anchor);
  }

  void _persist() {
    if (_loading || _loadFailed) return;
    _writePending = true;
    if (!_writing) unawaited(_flushWrites());
  }

  Future<void> _flushWrites() async {
    _writing = true;
    while (_writePending) {
      _writePending = false;
      final commit = _readerCommit;
      _readerCommit = null;
      try {
        final snapshot = (
          books: List.of(_books),
          runs: List.of(_runs),
          positions: Map.of(_positions),
          settings: _settings.toJson(),
          externalImports: Set.of(_externalImports),
          hiddenBooks: Set.of(_hiddenBooks),
          revisionUpdates: Map.of(_revisionUpdates),
          active: _run.id,
          legacy: false,
        );
        await _store.save(snapshot);
        commit?.complete();
        _vaultUi.committed = snapshot;
        _ecosystem?.setHiddenBooks(snapshot.hiddenBooks);
        if (_externalAwaitingCommit && !_drainingExternalOpens) {
          _externalAwaitingCommit = false;
          _externalOpenAvailable();
        }
        _scheduleReaderVault();
        if (mounted && _storageWarning != null) {
          setState(() => _storageWarning = null);
        }
      } catch (error) {
        commit?.completeError(error);
        if (mounted) {
          setState(
            () => _storageWarning = 'Не удалось сохранить данные на устройстве',
          );
        }
      }
    }
    _writing = false;
  }

  void _scheduleSave() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), _persist);
  }

  void _applyWindow() {
    final reading = _foreground && _page == _Page.reader;
    _ecosystem?.setReading(reading);
    if (reading) _observeRun(_run, _jump ?? _withPosition(_run).anchor);
    final immersive = _page == _Page.reader && !_panels;
    unawaited(ReaderPlatform.setImmersive(immersive));
    unawaited(
      ReaderPlatform.setBrightness(
        _page == _Page.reader || _page == _Page.settings
            ? _settings.brightness
            : null,
      ),
    );
  }

  void _anchorChanged(ReadingAnchor anchor) {
    final old = _positions[_run.id] ?? _run.anchor;
    if (old.eventId == anchor.eventId &&
        old.paragraph == anchor.paragraph &&
        (old.offset - anchor.offset).abs() < .001)
      return;
    _positions[_run.id] = anchor;
    _observeRun(_run, anchor);
    _scheduleSave();
  }

  void _observeRun(ReadingRun run, ReadingAnchor anchor) =>
      _ecosystem?.observeRun(run, anchor, shareActivity: _isOnShelf(run.book));

  void _go(_Page page, {ReadingAnchor? jump, Book? savesBook}) {
    if (_page != page) ScaffoldMessenger.of(context).clearSnackBars();
    if (page == _Page.settings && _page != page) _previous = _page;
    if (page == _Page.cheat && _page != page) _cheatPrevious = _page;
    setState(() {
      if (page == _Page.saves) {
        _book =
            savesBook ??
            (_page == _Page.book || _page == _Page.saves ? _book : _run.book);
      }
      _page = page;
      _jump = page == _Page.reader ? jump ?? _positions[_run.id] : null;
      _panels = false;
    });
    _applyWindow();
  }

  void _togglePanels() {
    setState(() => _panels = !_panels);
    _applyWindow();
  }

  void _changeSettings(VoidCallback change) {
    final orientation = _settings.orientation;
    final brightness = _settings.brightness;
    setState(change);
    if (orientation != _settings.orientation) {
      unawaited(ReaderPlatform.setOrientation(_settings.orientation));
    }
    if (brightness != _settings.brightness) _applyWindow();
    _scheduleSave();
  }

  void _selectRun(ReadingRun run) {
    if (run.isBookmark) {
      _addRun(
        run
            .fork(run.head.id, 'Из закладки · ${_runs.length + 1}')
            .moveAnchor(run.anchor),
      );
    } else {
      setState(() {
        _run = run;
        _book = run.book;
      });
      _go(_Page.reader);
      _persist();
    }
  }

  void _addRun(ReadingRun run) {
    _runs.add(run);
    _selectRun(run);
  }

  void _updateRun(ReadingRun run, {ReadingAnchor? jump}) {
    final index = _runs.indexWhere((slot) => slot.id == run.id);
    setState(() {
      _runs[index] = run;
      _run = run;
      _positions.remove(run.id);
      _jump = jump;
    });
    _observeRun(run, jump ?? run.anchor);
    _persist();
  }

  Future<bool> _confirmDeparture(ReadingRun run, Choice choice) async {
    final unfinished = run.unfinished(choice);
    if (unfinished.isNotEmpty) {
      return _confirm(
        'Уехать со станции?',
        'После выхода сюда больше не вернуться. Останутся незавершённые дела:\n\n'
            '${unfinished.map((quest) => '• ${quest.title}').join('\n')}',
        'Всё равно уехать',
        cancel: 'Остаться',
      );
    }
    return true;
  }

  Future<void> _choose(Choice choice) async {
    final source = _run;
    if (!await _confirmDeparture(source, choice) ||
        !mounted ||
        _run.id != source.id ||
        _run.head.id != source.head.id)
      return;
    final updated = _withPosition(_run)
        .choose(choice.id, confirmDeparture: true);
    _updateRun(
      updated,
      jump: ReadingAnchor(eventId: updated.head.id, paragraph: -1, offset: 0),
    );
  }

  Future<void> _continueFromGraph(_GraphAction action) async {
    final (visit: visit, choice: choice) = action;
    if (visit.run.id == _run.id &&
        visit.event.id == _withPosition(_run).anchor.eventId &&
        choice == null) {
      _go(_Page.reader);
      return;
    }
    final active = _run;
    final atHead =
        visit.run.id == active.id && visit.event.id == active.head.id;
    final branch = atHead && choice != null
        ? _withPosition(active)
        : visit.run.fork(visit.event.id, 'Ветка ${_runs.length + 1}');
    if (choice == null) {
      _addRun(branch);
      return;
    }
    final option = branch.choices
        .where((item) => item.id == choice.id)
        .firstOrNull;
    if (option == null || !branch.isAvailable(option)) return;
    if (!await _confirmDeparture(branch, option) ||
        !mounted ||
        _page != _Page.map)
      return;
    try {
      final next = branch.choose(option.id, confirmDeparture: true);
      if (atHead) {
        if (!identical(_run, active)) return;
        _updateRun(next);
        _go(_Page.reader);
      } else {
        _addRun(next);
      }
    } on StateError catch (error) {
      if (mounted) _message('${error.message}');
    }
  }

  Future<void> _fork(ReadingEvent event) async {
    final scene = _run.book.scenes[event.sceneId]!;
    final branch = await _confirm(
      'Начать другую ветку?',
      '«${_run.name}» останется на прежнем месте. Новая ветка начнётся перед выбором в сцене «${scene.title}».',
      'Создать ветку',
    );
    if (branch && mounted)
      _addRun(_withPosition(_run).fork(event.id, 'Ветка ${_runs.length + 1}'));
  }

  Future<void> _mark(ReadingRun source) async {
    final run = _withPosition(source);
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          _NameDialog('Имя закладки', 'Закладка ${_runs.length + 1}'),
    );
    if (name == null || !mounted) return;
    setState(() => _runs.add(run.bookmark(name)));
    _persist();
  }

  Future<void> _cheats() async {
    if (await _confirm(
          'Открыть скрытые факты?',
          'Названия фактов и заданий могут раскрыть сюжет.',
          'Открыть',
        ) &&
        mounted)
      _go(_Page.cheat);
  }

  void _edit(Map<String, Object> edits) {
    try {
      final next = _withPosition(_run).edit(edits);
      _updateRun(next);
      _go(_Page.reader);
    } catch (error) {
      _message('Эти значения нельзя применить');
    }
  }

  Future<bool> _confirm(
    String title,
    String text,
    String confirm, {
    String cancel = 'Отмена',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(confirm),
            ),
          ],
        ),
      ) ??
      false;

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _refresh(VoidCallback update) => setState(update);

  void _back() {
    if (_page == _Page.reader && !_panels) {
      _togglePanels();
      return;
    }
    final destination = switch (_page) {
      _Page.settings => _previous,
      _Page.cheat => _cheatPrevious,
      _Page.map => _Page.reader,
      _ => _Page.library,
    };
    _go(destination, savesBook: destination == _Page.saves ? _book : null);
  }

  Widget _header() => Material(
    color: const Color(0xff12182a),
    child: Padding(
      padding: const EdgeInsets.only(left: 16, right: 8, top: 3, bottom: 3),
      child: Row(
        children: [
          Image.asset(
            'assets/branding/oxibook-icon.png',
            width: 32,
            height: 32,
            cacheWidth: (32 * MediaQuery.devicePixelRatioOf(context)).round(),
            excludeFromSemantics: true,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'OxwaldIBook',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          if (_page == _Page.reader)
            IconButton(
              tooltip: _recapLabel,
              icon: const Icon(Icons.subject_outlined),
              onPressed: () => _showRecap(_run),
            ),
          if (_page == _Page.reader)
            IconButton(
              tooltip: 'Карта пути',
              icon: const Icon(Icons.route_outlined),
              onPressed: () => _go(_Page.map),
            ),
          IconButton(
            tooltip: 'Настройки чтения',
            icon: const Text('Аа', style: TextStyle(fontSize: 19)),
            onPressed: () => _go(_Page.settings),
          ),
        ],
      ),
    ),
  );

  Widget _nav(bool vertical) {
    final active = switch (_page) {
      _Page.book => _Page.library,
      _Page.map => _Page.reader,
      _ => _page,
    };
    final items = [
      (_Page.library, Icons.menu_book_outlined, 'Полка'),
      (_Page.reader, Icons.chrome_reader_mode_outlined, 'Чтение'),
      (_Page.journal, Icons.list_alt_outlined, 'Журнал'),
      (_Page.saves, Icons.bookmarks_outlined, 'Сохранения'),
      if (widget.account != null)
        (_Page.account, Icons.account_circle_outlined, 'Аккаунт'),
    ];
    return Material(
      color: const Color(0xff131929),
      child: Container(
        decoration: BoxDecoration(
          border: vertical
              ? const Border(right: BorderSide(color: line))
              : const Border(top: BorderSide(color: line)),
        ),
        width: vertical ? 98 : null,
        padding: const EdgeInsets.all(5),
        child: vertical
            ? ListView(
                primary: false,
                children: [for (final item in items) _navButton(item, active)],
              )
            : Row(
                children: [
                  for (final item in items)
                    Expanded(child: _navButton(item, active)),
                ],
              ),
      ),
    );
  }

  Widget _navButton((_Page, IconData, String) item, _Page active) => Semantics(
    selected: item.$1 == active,
    child: TextButton(
      style: TextButton.styleFrom(
        backgroundColor: item.$1 == active ? selected : Colors.transparent,
        foregroundColor: item.$1 == active ? ink : muted,
        padding: const EdgeInsets.symmetric(vertical: 5),
        minimumSize: const Size.fromHeight(44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      onPressed: item.$1 != _Page.reader || _isOnShelf(_run.book)
          ? () => _go(item.$1)
          : switch (_shelfFeatured) {
              final book? => () => _readShelfBook(book),
              null => null,
            },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(item.$2, size: 20),
          Text(
            item.$3,
            style: const TextStyle(fontSize: 11),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_loading)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_loadFailed)
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Не удалось загрузить библиотеку'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    setState(() => _loading = true);
                    unawaited(_load());
                  },
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        ),
      );
    final reader = _page == _Page.reader;
    final chrome = !reader || _panels;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final view = reader
        ? ReaderView(
            run: _run,
            settings: _settings,
            jump: _jump,
            togglePanels: _togglePanels,
            changeFont: (value) =>
                _changeSettings(() => _settings.size = value),
            anchorChanged: _anchorChanged,
            choose: _choose,
            fork: _fork,
            openMap: () => _go(_Page.map),
            openCard: _showStoryCard,
          )
        : _page == _Page.map
        ? _mapPage()
        : ListView(
            key: ValueKey(_page),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 800),
                  child: _pageContent(),
                ),
              ),
            ],
          );
    return PopScope(
      canPop: _page == _Page.library,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: ReaderScaffold(
        body: SafeArea(
          child: Column(
            children: [
              if (chrome) _header(),
              if (_storageWarning case final notice?)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(notice, style: const TextStyle(color: gold)),
                ),
              Expanded(
                key: const ValueKey('page-layout'),
                child: Row(
                  children: [
                    if (landscape && chrome) _nav(true),
                    Expanded(key: const ValueKey('page-body'), child: view),
                  ],
                ),
              ),
              if (chrome && !landscape) _nav(false),
            ],
          ),
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.title, this.initial);
  final String title;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    Navigator.pop(context, name.isEmpty ? widget.initial : name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 72,
      decoration: InputDecoration(labelText: widget.title),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Сохранить')),
    ],
  );
}
