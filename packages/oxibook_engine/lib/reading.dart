part of 'oxibook.dart';

enum EventKind { start, choice, edit }

final class ReadingAnchor {
  final String eventId;
  final int paragraph;
  final double offset;

  const ReadingAnchor({
    required this.eventId,
    required this.paragraph,
    required this.offset,
  });
}

final class ReadingEvent {
  final String id;
  final ReadingEvent? _previous;
  final String sceneId;
  final String? choiceId;
  final World state;
  final EventKind kind;
  final Set<String> _closedHubs;
  final int _count;

  ReadingEvent._(
    this.id,
    this._previous,
    this.sceneId,
    this.choiceId,
    this.state,
    this.kind, {
    String? leavesHub,
  }) : _closedHubs = leavesHub == null
           ? _previous?._closedHubs ?? const {}
           : Set.unmodifiable({..._previous?._closedHubs ?? {}, leavesHub}),
       _count = (_previous?._count ?? 0) + 1;

  String? get previousId => _previous?.id;
}

final class Bookmark {
  final String id;
  final String name;
  final String eventId;
  final ReadingAnchor anchor;

  const Bookmark._(this.id, this.name, this.eventId, this.anchor);
}

final class DepartureConfirmationRequired implements Exception {
  final List<Quest> quests;
  DepartureConfirmationRequired(this.quests);

  @override
  String toString() =>
      'Подтвердите отправление: ${quests.map((quest) => quest.title).join(', ')}';
}

final _random = Random.secure();

String _newId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

ReadingAnchor _top(ReadingEvent event) =>
    ReadingAnchor(eventId: event.id, paragraph: -1, offset: 0);

final class ReadingRun {
  final Book book;
  final String id;
  final String name;
  final ReadingEvent head;
  final ReadingAnchor anchor;
  final String? parentRunId;
  final String? splitEventId;
  final bool isBookmark;
  final List<Bookmark> checkpoints;

  ReadingRun._({
    required this.book,
    required this.id,
    required this.name,
    required this.head,
    required this.anchor,
    this.parentRunId,
    this.splitEventId,
    this.isBookmark = false,
    this.checkpoints = const [],
  });

  factory ReadingRun.start(Book book, String name) {
    final event = ReadingEvent._(
      _newId(),
      null,
      book.start,
      null,
      book.initialState,
      EventKind.start,
    );
    return ReadingRun._(
      book: book,
      id: _newId(),
      name: _string(name, 120),
      head: event,
      anchor: _top(event),
    );
  }

  static const _maxHistory = 20000;

  late final List<ReadingEvent> history = _history();
  late final Map<String, ReadingEvent> events = _index(
    history,
    (event) => event.id,
  );

  List<ReadingEvent> _history() {
    final reversed = <ReadingEvent>[];
    for (ReadingEvent? event = head; event != null; event = event._previous) {
      reversed.add(event);
    }
    return List.unmodifiable(reversed.reversed);
  }

  Scene get scene => book.scenes[head.sceneId]!;
  World get state => head.state;

  List<Paragraph> visibleParagraphs(ReadingEvent event) => book
      .scenes[event.sceneId]!
      .paragraphs
      .where((paragraph) => paragraph.when?.matches(event.state) ?? true)
      .toList(growable: false);

  List<Choice> get choices => scene.choices
      .where(
        (choice) =>
            (choice.visibleWhen?.matches(state) ?? true) &&
            (choice._available(state) || choice.lockedReason != null),
      )
      .toList(growable: false);

  bool isAvailable(Choice choice) =>
      scene.choices.contains(choice) && choice._available(state);

  QuestStatus questStatus(Quest quest) {
    if (!(quest.visibleWhen?.matches(state) ?? true)) return QuestStatus.hidden;
    if (quest.completeWhen.matches(state)) return QuestStatus.completed;
    if (head._closedHubs.contains(quest.hub)) return QuestStatus.skipped;
    if (quest.availableWhen?.matches(state) ?? true)
      return QuestStatus.available;
    return QuestStatus.inactive;
  }

  List<Quest> unfinished(Choice choice) =>
      !isAvailable(choice) || choice.leavesHub == null
      ? const []
      : book.quests
            .where(
              (quest) =>
                  quest.hub == choice.leavesHub &&
                  questStatus(quest) == QuestStatus.available,
            )
            .toList(growable: false);

  ReadingRun choose(String choiceId, {bool confirmDeparture = false}) {
    final choice = scene.choices
        .where((choice) => choice.id == choiceId)
        .firstOrNull;
    if (choice == null || !isAvailable(choice))
      throw StateError('Переход недоступен');
    final remaining = unfinished(choice);
    if (remaining.isNotEmpty && !confirmDeparture)
      throw DepartureConfirmationRequired(remaining);
    _checkRoom();
    final event = ReadingEvent._(
      _newId(),
      head,
      choice.target,
      choice.id,
      choice._apply(state),
      EventKind.choice,
      leavesHub: choice.leavesHub,
    );
    return _copy(head: event, anchor: _top(event));
  }

  ReadingRun rename(String name) => _copy(name: _string(name, 120));

  ReadingRun moveAnchor(ReadingAnchor anchor) {
    _validateAnchor(
      anchor,
      anchor.eventId == head.id ? head : events[anchor.eventId],
      book,
    );
    if (this.anchor.eventId == anchor.eventId &&
        this.anchor.paragraph == anchor.paragraph &&
        this.anchor.offset == anchor.offset)
      return this;
    return _copy(anchor: anchor);
  }

  ReadingRun fork(String eventId, String name) {
    final event = eventId == head.id ? head : events[eventId];
    if (event == null) throw StateError('Точка ветвления отсутствует');
    return _fork(event, name, _top(event), false);
  }

  ReadingRun bookmark(String name) {
    final event = anchor.eventId == head.id ? head : events[anchor.eventId]!;
    return _fork(event, name, anchor, true);
  }

  /// Keeps a complete divergent history while giving it an id that both
  /// replicas can independently derive from the same head.
  ReadingRun replicaFork(String id, String splitEvent) {
    if (id == this.id || !events.containsKey(splitEvent)) {
      throw StateError('Некорректная точка слияния прохождений');
    }
    return ReadingRun._(
      book: book,
      id: _id(id),
      name: name,
      head: head,
      anchor: anchor,
      parentRunId: this.id,
      splitEventId: splitEvent,
      isBookmark: isBookmark,
      checkpoints: checkpoints,
    );
  }

  ReadingRun openCheckpoint(Bookmark checkpoint, String name) {
    if (!checkpoints.contains(checkpoint))
      throw StateError('Закладка отсутствует');
    return _fork(events[checkpoint.eventId]!, name, checkpoint.anchor, false);
  }

  ReadingRun _fork(
    ReadingEvent event,
    String name,
    ReadingAnchor anchor,
    bool isBookmark,
  ) {
    return ReadingRun._(
      book: book,
      id: _newId(),
      name: _string(name, 120),
      head: event,
      anchor: anchor,
      parentRunId: id,
      splitEventId: event.id,
      isBookmark: isBookmark,
      checkpoints: _checkpointsBefore(event),
    );
  }

  List<Bookmark> _checkpointsBefore(ReadingEvent event) {
    if (event.id == head.id || checkpoints.isEmpty) return checkpoints;
    final ancestors = <String>{};
    for (
      var current = event._previous;
      current != null;
      current = current._previous
    ) {
      ancestors.add(current.id);
    }
    return List.unmodifiable(
      checkpoints.where((checkpoint) => ancestors.contains(checkpoint.eventId)),
    );
  }

  ReadingRun edit(World requested) {
    final next = _editedState(book, state, requested);
    if (_sameState(state, next)) return this;
    _checkRoom();
    final checkpoint = Bookmark._(
      _newId(),
      'До чит-правки',
      head.id,
      anchor.eventId == head.id ? anchor : _top(head),
    );
    final event = ReadingEvent._(
      _newId(),
      head,
      head.sceneId,
      null,
      next,
      EventKind.edit,
    );
    return _copy(
      head: event,
      anchor: _top(event),
      checkpoints: List.unmodifiable([...checkpoints, checkpoint]),
    );
  }

  void _checkRoom() {
    if (head._count >= _maxHistory)
      throw StateError('Достигнут предел истории прохождения');
  }

  ReadingRun _copy({
    Book? book,
    String? name,
    ReadingEvent? head,
    ReadingAnchor? anchor,
    List<Bookmark>? checkpoints,
  }) {
    return ReadingRun._(
      book: book ?? this.book,
      id: id,
      name: name ?? this.name,
      head: head ?? this.head,
      anchor: anchor ?? this.anchor,
      parentRunId: parentRunId,
      splitEventId: splitEventId,
      isBookmark: isBookmark,
      checkpoints: checkpoints ?? this.checkpoints,
    );
  }
}

World _editedState(Book book, World current, World requested) {
  final next = Map<String, Object>.of(current);
  for (final entry in requested.entries) {
    final variable = book.variables[entry.key];
    if (variable == null ||
        !variable.accepts(entry.value) ||
        (!variable.editable && current[entry.key] != entry.value)) {
      _invalid('Недопустимая чит-правка: ${entry.key}');
    }
    next[entry.key] = entry.value;
  }
  return Map.unmodifiable(next);
}

bool _sameState(World a, World b) =>
    a.length == b.length &&
    a.entries.every((entry) => b[entry.key] == entry.value);

void _validateAnchor(ReadingAnchor anchor, ReadingEvent? event, Book book) {
  if (event == null ||
      anchor.paragraph < -1 ||
      !anchor.offset.isFinite ||
      anchor.offset < 0 ||
      anchor.offset > 10000000 ||
      (anchor.paragraph == -1 && anchor.offset != 0)) {
    _invalid('Недопустимая позиция чтения');
  }
  final count = book.scenes[event.sceneId]!.paragraphs
      .where((p) => p.when?.matches(event.state) ?? true)
      .length;
  if (anchor.paragraph >= max(1, count))
    _invalid('Абзац отсутствует в этой сцене');
}
