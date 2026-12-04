part of 'reader_view.dart';

// Only one text index per distinct presentation of a scene. History holds
// compact visit indexes and the row widgets are built around the viewport.
class _ReaderRows {
  _ReaderRows(ReadingRun run, _ReaderViewState state) {
    final history = run.history;
    for (var i = 0; i + 1 < history.length; i++) {
      final event = history[i];
      _addVisit(
        run,
        event,
        _decisionRows(
          run.book.scenes[event.sceneId]!,
          event,
          history[i + 1],
          state,
        ),
      );
    }
    _addVisit(run, run.head, _activeRows(run, state));
  }

  void append(ReadingRun run, _ReaderViewState state) {
    final previous = _visits.last;
    previous.tail = _decisionRows(
      run.book.scenes[previous.event.sceneId]!,
      previous.event,
      run.head,
      state,
    );
    length = previous.start + previous.length;
    _addVisit(run, run.head, _activeRows(run, state));
  }

  void _addVisit(ReadingRun run, ReadingEvent event, List<_ReaderRow> tail) {
    final scene = run.book.scenes[event.sceneId]!;
    final display = _scenes.putIfAbsent(scene.id, () => _SceneText(scene));
    final visit = _VisitRows(
      length,
      event,
      scene,
      display.visible(event),
      tail,
    );
    _visits.add(visit);
    _events[event.id] = visit;
    length += visit.length;
  }

  static List<_ReaderRow> _activeRows(ReadingRun run, _ReaderViewState state) {
    final eventId = run.head.id;
    return [
      for (final choice in run.choices)
        _ReaderRow(
          _RowKind.button,
          eventId,
          text: run.isAvailable(choice)
              ? '${choice.label} →'
              : '${choice.label} · ${choice.lockedReason}',
          press: run.isAvailable(choice)
              ? () => state.widget.choose(choice)
              : null,
        ),
      if (run.scene.ending)
        _ReaderRow(
          _RowKind.button,
          eventId,
          text: 'Посмотреть пройденный путь',
          press: () => state.widget.openMap(),
        ),
      _ReaderRow(_RowKind.space, eventId),
    ];
  }

  static List<_ReaderRow> _decisionRows(
    Scene scene,
    ReadingEvent event,
    ReadingEvent next,
    _ReaderViewState state,
  ) {
    final choice = scene.choices
        .where((choice) => choice.id == next.choiceId)
        .firstOrNull;
    if (choice == null) return const [];
    return [
      _ReaderRow(_RowKind.decision, event.id, text: choice.label),
      _ReaderRow(
        _RowKind.button,
        event.id,
        text: 'Другая ветка отсюда',
        press: () => state.widget.fork(event),
      ),
    ];
  }

  final _events = <String, _VisitRows>{};
  final _visits = <_VisitRows>[];
  final _scenes = <String, _SceneText>{};
  int length = 0;

  (int, double) anchorRow(ReadingAnchor anchor, String head) {
    final visit = _events[anchor.eventId] ?? _events[head]!;
    if (anchor.paragraph < 0 ||
        anchor.paragraph >= visit.text.paragraphs.length)
      return (visit.start, 0);
    final chunk = visit.text.paragraphs[anchor.paragraph];
    final character = anchor.offset.floor();
    final fragment = _lastAt(
      chunk.starts.length,
      (i) => chunk.starts[i] <= character,
    );
    return (
      visit.start + 1 + visit.text.starts[anchor.paragraph] + fragment,
      anchor.offset - chunk.starts[fragment],
    );
  }

  _ReaderRow operator [](int index) {
    final visit =
        _visits[_lastAt(_visits.length, (i) => _visits[i].start <= index)];
    final relative = index - visit.start - 1;
    if (relative < 0) return visit.heading;
    if (relative >= visit.text.length)
      return visit.tail[relative - visit.text.length];
    final p = _lastAt(
      visit.text.starts.length,
      (i) => visit.text.starts[i] <= relative,
    );
    final fragment = relative - visit.text.starts[p];
    final paragraph = visit.text.paragraphs[p];
    return _ReaderRow(
      _RowKind.paragraph,
      visit.event.id,
      text: paragraph.fragments[fragment],
      paragraph: p,
      part: fragment,
      textStart: paragraph.starts[fragment],
      source: paragraph.source,
    );
  }
}

int _lastAt(int length, bool Function(int) atOrBefore) {
  var low = 0;
  var high = length;
  while (low + 1 < high) {
    final middle = (low + high) ~/ 2;
    if (atOrBefore(middle)) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return low;
}

class _VisitRows {
  _VisitRows(this.start, this.event, Scene scene, this.text, this.tail)
    : heading = _ReaderRow(
        _RowKind.heading,
        event.id,
        text: scene.title,
        caption: event.kind == EventKind.edit
            ? 'Правка состояния'
            : scene.ending
            ? 'Концовка'
            : scene.chapter,
      );

  final int start;
  final ReadingEvent event;
  final _ReaderRow heading;
  final _SceneRows text;
  List<_ReaderRow> tail;
  int get length => 1 + text.length + tail.length;
}

final _fragmentsByParagraph = Expando<_ParagraphFragments>();

class _SceneText {
  _SceneText(Scene scene)
    : _paragraphs = scene.paragraphs,
      _unconditional = scene.paragraphs.every((p) => p.when == null)
          ? _SceneRows(scene.paragraphs)
          : null;

  final List<Paragraph> _paragraphs;
  final _SceneRows? _unconditional;
  final _variants = <String, _SceneRows>{};

  _SceneRows visible(ReadingEvent event) {
    if (_unconditional case final rows?) return rows;
    final indexes = [
      for (final (i, paragraph) in _paragraphs.indexed)
        if (paragraph.when?.matches(event.state) ?? true) i,
    ];
    return _variants.putIfAbsent(
      String.fromCharCodes(indexes),
      () => _SceneRows(indexes.map((i) => _paragraphs[i])),
    );
  }
}

class _SceneRows {
  _SceneRows(Iterable<Paragraph> visible) {
    for (final paragraph in visible) {
      final entry = _fragmentsByParagraph[paragraph] ??= _ParagraphFragments(
        paragraph.text,
      );
      starts.add(length);
      paragraphs.add(entry);
      length += entry.fragments.length;
    }
  }

  final starts = <int>[];
  final paragraphs = <_ParagraphFragments>[];
  int length = 0;
}

class _ParagraphFragments {
  _ParagraphFragments(this.source) {
    final text = source;
    const limit = 2400;
    var start = 0;
    while (start + limit < text.length) {
      final cutoff = start + limit;
      var end = text.lastIndexOf(_whitespace, cutoff);
      if (end <= start + limit ~/ 2) end = cutoff;
      // Do not break a surrogate pair when no recent whitespace is present.
      if (text.codeUnitAt(end) >= 0xdc00 && text.codeUnitAt(end) <= 0xdfff)
        end++;
      starts.add(start);
      fragments.add(text.substring(start, end));
      start = end;
    }
    starts.add(start);
    fragments.add(start == 0 ? text : text.substring(start));
  }

  static final _whitespace = RegExp(r'\s');
  final String source;
  final starts = <int>[];
  final fragments = <String>[];
}
