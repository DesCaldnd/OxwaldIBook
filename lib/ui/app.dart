import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../domain/oxibook.dart';
import '../platform/reader_platform.dart';
import 'reader_store.dart';
import 'reader_view.dart';
import 'settings_view.dart';
import 'styles.dart';

part 'pages.dart';
part 'story_context.dart';
part 'transfer.dart';

enum _Page { library, book, reader, journal, map, saves, settings, cheat }

class OxwaldIBookApp extends StatelessWidget {
  const OxwaldIBookApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'OxwaldIBook',
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: const [Locale('ru')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: appTheme(),
    home: const _Shell(),
  );
}

class _Shell extends StatefulWidget {
  const _Shell();

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> with WidgetsBindingObserver {
  final _books = <Book>[];
  final _runs = <ReadingRun>[];
  final _positions = <String, ReadingAnchor>{};
  final _store = ReaderStore();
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
  int _journalTab = 0;
  ReadingAnchor? _jump;
  Timer? _debounce;
  bool _writing = false;
  bool _writePending = false;
  String? _storageWarning;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _debounce?.cancel();
      _persist();
    }
    if (state == AppLifecycleState.resumed && !_loading && !_loadFailed) {
      _applyWindow();
    }
  }

  Future<void> _load() async {
    try {
      final anthology = await rootBundle.load('assets/station.oxibook');
      final previous = await rootBundle.load('assets/station-v1.0.0.oxibook');
      Uint8List bytes(ByteData data) =>
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final snapshot = await _store.load(bytes(anthology), bytes(previous));
      final runs = snapshot.runs;
      if (runs.isEmpty)
        runs.add(ReadingRun.start(snapshot.books.first, 'Первое прохождение'));
      if (!mounted) return;
      setState(() {
        _books
          ..clear()
          ..addAll(snapshot.books);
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
        _loading = false;
        _loadFailed = false;
      });
      await ReaderPlatform.setOrientation(_settings.orientation);
      _applyWindow();
      if (snapshot.legacy) _persist();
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
      try {
        await _store.save((
          books: List.of(_books),
          runs: List.of(_runs),
          positions: Map.of(_positions),
          settings: _settings.toJson(),
          active: _run.id,
          legacy: false,
        ));
        if (mounted && _storageWarning != null) {
          setState(() => _storageWarning = null);
        }
      } catch (error) {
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
    _scheduleSave();
  }

  void _go(_Page page, {ReadingAnchor? jump}) {
    if (_page != page) ScaffoldMessenger.of(context).clearSnackBars();
    if (page == _Page.settings && _page != page) _previous = _page;
    if (page == _Page.cheat && _page != page) _cheatPrevious = _page;
    setState(() {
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
    _persist();
  }

  Future<void> _choose(Choice choice) async {
    final unfinished = _run.unfinished(choice);
    if (unfinished.isNotEmpty) {
      final depart = await _confirm(
        'Уехать со станции?',
        'После выхода сюда больше не вернуться. Останутся незавершённые дела:\n\n'
            '${unfinished.map((quest) => '• ${quest.title}').join('\n')}',
        'Всё равно уехать',
        cancel: 'Остаться',
      );
      if (!depart || !mounted) return;
    }
    final updated = _withPosition(_run)
        .choose(choice.id, confirmDeparture: unfinished.isNotEmpty);
    _updateRun(
      updated,
      jump: ReadingAnchor(eventId: updated.head.id, paragraph: -1, offset: 0),
    );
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

  Future<void> _mark() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          _NameDialog('Имя закладки', 'Закладка ${_runs.length + 1}'),
    );
    if (name == null || !mounted) return;
    setState(() => _runs.add(_withPosition(_run).bookmark(name)));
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
    _go(switch (_page) {
      _Page.settings => _previous,
      _Page.cheat => _cheatPrevious,
      _Page.map => _Page.reader,
      _ => _Page.library,
    });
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
      onPressed: () => _go(item.$1),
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
      child: Scaffold(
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
