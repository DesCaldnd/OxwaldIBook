part of 'oxibook.dart';

enum StoryCardKind { character, place }

final class StoryCard {
  final String id;
  final String name;
  final StoryCardKind kind;
  final List<String> aliases;

  StoryCard._(Json data)
    : id = _id(data['id']),
      name = _string(data['name'], 120),
      kind = _enum(StoryCardKind.values, data['kind']),
      aliases = List.unmodifiable(
        _limitedList(
          data['aliases'] ?? [],
          32,
        ).map((value) => _string(value, 120)),
      ) {
    for (final value in [name, ...aliases]) {
      final words = _word.allMatches(value).toList();
      if (words.isEmpty ||
          words.first.start != 0 ||
          words.last.end != value.length) {
        _invalid(
          'Имя и варианты упоминания карточки $id должны начинаться и заканчиваться словом',
        );
      }
    }
  }
}

final class LearnedNote {
  final String text;
  final String eventId;
  final String sceneId;

  const LearnedNote._(this.text, this.eventId, this.sceneId);
}

final class KnownCard {
  final StoryCard card;
  final List<LearnedNote> notes;
  final String displayName;

  KnownCard._(this.card, Iterable<LearnedNote> notes, {String? displayName})
    : notes = List.unmodifiable(notes),
      displayName = displayName ?? card.name;
}

final class RecapEntry {
  final String eventId;
  final String sceneId;
  final String sceneTitle;
  final String text;

  const RecapEntry._(this.eventId, this.sceneId, this.sceneTitle, this.text);
}

final class _Reveal {
  final String cardId;
  final String note;
  final int after;
  const _Reveal(this.cardId, this.note, this.after);
}

final class _Knowledge {
  final String? recap;
  final int recapAfter;
  final List<_Reveal> reveals;

  const _Knowledge(this.recap, this.recapAfter, this.reveals);
  static const empty = _Knowledge(null, 0, []);

  bool get isEmpty => recap == null && reveals.isEmpty;

  static _Knowledge _read(Json data, {String? prose}) {
    final recap = data['recap'] == null ? null : _string(data['recap'], 400);
    if (recap == null && data['recapAfter'] != null)
      _invalid('Метка резюме указана без текста резюме');
    final reveals = _items(
      data['reveals'] ?? [],
      (entry) => _Reveal(
        _id(entry['card']),
        _string(entry['note'], 600),
        _after(entry['after'], prose),
      ),
      32,
    );
    if (recap == null && reveals.isEmpty) return empty;
    return _Knowledge(recap, _after(data['recapAfter'], prose), reveals);
  }

  static int _after(Object? marker, String? prose) {
    if (marker == null) return prose?.length ?? 0;
    if (prose == null)
      _invalid('Текстовая метка возможна только внутри абзаца');
    final excerpt = _string(marker, 240);
    final index = prose.indexOf(excerpt);
    if (index == -1 || prose.indexOf(excerpt, index + 1) != -1)
      _invalid(
        'Текстовая метка должна встречаться в абзаце ровно один раз: $excerpt',
      );
    return index + excerpt.length;
  }

  void _verify(Map<String, StoryCard> cards) {
    for (final reveal in reveals) {
      if (!cards.containsKey(reveal.cardId)) {
        _invalid('Неизвестная карточка: ${reveal.cardId}');
      }
    }
  }
}

typedef _Evidence = ({
  ReadingEvent event,
  Scene scene,
  _Knowledge knowledge,
  int offset,
});

extension ReadingKnowledge on ReadingRun {
  /// Chronological authored beats in the prefix at the saved reading position.
  List<RecapEntry> recap({String? throughEventId, int limit = 8}) {
    if (limit <= 0 || !book._hasRecap) return const [];
    final seen = <String>{};
    final entries = <RecapEntry>[];
    for (final point in _readEvidence(throughEventId)) {
      final text = point.knowledge.recap;
      if (text == null ||
          point.offset < point.knowledge.recapAfter ||
          !seen.add(text))
        continue;
      entries.add(
        RecapEntry._(point.event.id, point.scene.id, point.scene.title, text),
      );
      if (entries.length == limit) break;
    }
    return List.unmodifiable(entries.reversed);
  }

  /// Cards and only the notes learned in this reading prefix.
  List<KnownCard> learnedCards({String? throughEventId}) =>
      _learnedCards(throughEventId);

  KnownCard? cardForWord(String word, {String? throughEventId}) {
    final text = word.trim();
    if (text.isEmpty || book.cards.isEmpty) return null;
    return _cardFromHits(
      text,
      book._aliases
          .at(text, 0)
          .where((hit) => hit.start == 0 && hit.end == text.length)
          .toList(),
      throughEventId,
      null,
    );
  }

  /// Finds a known card at a UTF-16 position in the visible paragraph.
  ///
  /// [paragraph] is the visible paragraph index in [throughEventId]. Omitting
  /// it searches names against the saved knowledge, without advancing it.
  KnownCard? cardAt(
    String text,
    int offset, {
    String? throughEventId,
    int? paragraph,
  }) {
    if (book.cards.isEmpty) return null;
    if (paragraph != null) {
      final event = _eventForKnowledge(throughEventId);
      if (event == null || paragraph < 0) return null;
      final scene = book.scenes[event.sceneId]!;
      final raw = _rawParagraph(scene, event.state, paragraph);
      if (raw < 0 || text != scene.paragraphs[raw].text) return null;
    }
    return _cardFromHits(
      text,
      book._aliases.at(text, offset),
      throughEventId,
      paragraph,
    );
  }

  KnownCard? _cardFromHits(
    String text,
    List<_AliasHit> hits,
    String? throughEventId,
    int? paragraph,
  ) {
    if (hits.isEmpty) return null;
    final cards = _learnedCards(
      throughEventId,
      paragraph: paragraph,
      offset: hits.map((hit) => hit.end).reduce(max),
      only: hits.map((hit) => hit.cardId).toSet(),
    );
    final byId = {for (final card in cards) card.card.id: card};
    int? longest;
    KnownCard? result;
    for (final hit in hits) {
      final card = byId[hit.cardId];
      if (card == null) continue;
      final length = hit.end - hit.start;
      if (longest == null || length > longest) {
        longest = length;
        result = KnownCard._(
          card.card,
          card.notes,
          displayName: text.substring(hit.start, hit.end),
        );
      } else if (length == longest && result?.card.id != card.card.id) {
        result = null;
      }
    }
    return result;
  }

  List<KnownCard> _learnedCards(
    String? eventId, {
    int? paragraph,
    int offset = 0,
    Set<String>? only,
  }) {
    if (book.cards.isEmpty) return const [];
    final known = <String, List<LearnedNote>>{};
    final seen = <(String, String)>{};
    for (final point in _readEvidence(
      eventId,
      paragraph: paragraph,
      offset: offset,
      cards: only,
    )) {
      for (final reveal in point.knowledge.reveals.reversed) {
        if (point.offset < reveal.after ||
            (only != null && !only.contains(reveal.cardId)) ||
            !seen.add((reveal.cardId, reveal.note))) {
          continue;
        }
        (known[reveal.cardId] ??= []).add(
          LearnedNote._(reveal.note, point.event.id, point.scene.id),
        );
      }
    }
    return List.unmodifiable([
      for (final entry in known.entries)
        KnownCard._(book.cards[entry.key]!, entry.value.reversed),
    ]);
  }

  Iterable<_Evidence> _readEvidence(
    String? eventId, {
    int? paragraph,
    int offset = 0,
    Set<String>? cards,
  }) sync* {
    final target = _eventForKnowledge(eventId);
    if (target == null) return;
    ReadingEvent? successor;
    final editLimits = {
      for (final checkpoint in checkpoints)
        checkpoint.eventId: checkpoint.anchor,
    };
    final visitedComplete = <(Scene, World?)>{};
    final visitedEntrances = <Scene>{};
    final visitedChoices = <Choice>{};
    for (ReadingEvent? visit = target; visit != null; visit = visit._previous) {
      final current = visit;
      final scene = book.scenes[current.sceneId]!;
      if (current.kind != EventKind.edit) {
        final complete = successor?.kind == EventKind.choice;
        final position = successor?.kind == EventKind.edit
            ? editLimits[current.id]
            : current.id == anchor.eventId
            ? anchor
            : null;
        final visibleLimit = current == target && paragraph != null
            ? paragraph
            : position?.paragraph ?? -1;
        final character = current == target && paragraph != null
            ? offset
            : position?.offset.floor() ?? 0;
        final relevant =
            cards == null || cards.any(scene._annotationCards.contains);
        final repeated =
            complete &&
            relevant &&
            scene._annotated.isNotEmpty &&
            !visitedComplete.add((
              scene,
              scene._conditionalAnnotations ? current.state : null,
            ));
        if (!repeated &&
            relevant &&
            scene._annotated.isNotEmpty &&
            (complete || visibleLimit >= 0)) {
          final rawLimit = complete
              ? scene.paragraphs.length
              : _rawParagraph(scene, current.state, visibleLimit);
          for (final entry in scene._annotated.reversed) {
            if (entry.index > rawLimit ||
                !(entry.paragraph.when?.matches(current.state) ?? true))
              continue;
            yield (
              event: current,
              scene: scene,
              knowledge: entry.paragraph._knowledge,
              offset: entry.index == rawLimit
                  ? character
                  : entry.paragraph.text.length,
            );
          }
        }
        if (!scene._knowledge.isEmpty && visitedEntrances.add(scene)) {
          yield (
            event: current,
            scene: scene,
            knowledge: scene._knowledge,
            offset: 0,
          );
        }
      }
      final previous = current._previous;
      if (current.kind == EventKind.choice && previous != null) {
        final before = book.scenes[previous.sceneId]!;
        final choice = before.choices.firstWhere(
          (choice) => choice.id == current.choiceId,
        );
        if (!choice._knowledge.isEmpty && visitedChoices.add(choice)) {
          yield (
            event: current,
            scene: before,
            knowledge: choice._knowledge,
            offset: 0,
          );
        }
      }
      successor = current;
    }
  }

  ReadingEvent? _eventForKnowledge(String? eventId) {
    final id = eventId ?? anchor.eventId;
    return id == head.id ? head : events[id];
  }

  int _rawParagraph(Scene scene, World state, int visibleIndex) {
    var count = -1;
    for (final (index, paragraph) in scene.paragraphs.indexed) {
      if ((paragraph.when?.matches(state) ?? true) && ++count == visibleIndex) {
        return index;
      }
    }
    return -1;
  }
}

final _word = RegExp(r'[\p{L}\p{M}\p{N}_]+', unicode: true);
final _wordEnds = RegExp(r'[\p{L}\p{M}\p{N}_]$', unicode: true);

typedef _Alias = ({String cardId, String text, int wordStart});
typedef _AliasHit = ({String cardId, int start, int end});

final class _AliasIndex {
  final _entries = <String, List<_Alias>>{};

  _AliasIndex(Iterable<StoryCard> cards) {
    for (final card in cards) {
      final aliases = {
        card.name.toLowerCase(),
        ...card.aliases.map((alias) => alias.toLowerCase()),
      };
      for (final alias in aliases) {
        for (final word in _word.allMatches(alias)) {
          (_entries[word[0]!] ??= []).add((
            cardId: card.id,
            text: alias,
            wordStart: word.start,
          ));
        }
      }
    }
  }

  List<_AliasHit> at(String text, int offset) {
    if (text.isEmpty || offset < 0 || offset > text.length) return const [];
    final point = min(offset, text.length - 1);
    final token = _word
        .allMatches(text)
        .takeWhile((word) => word.start <= point)
        .where((word) => word.end > point)
        .firstOrNull;
    if (token == null) return const [];
    final candidates = _entries[token[0]!.toLowerCase()];
    if (candidates == null) return const [];
    return [
      for (final candidate in candidates)
        if (_match(text, token.start, candidate) case final hit?) hit,
    ];
  }

  _AliasHit? _match(String text, int tokenStart, _Alias candidate) {
    final start = tokenStart - candidate.wordStart;
    final end = start + candidate.text.length;
    if (start < 0 ||
        end > text.length ||
        text.substring(start, end).toLowerCase() != candidate.text ||
        (start != 0 &&
            _wordEnds.hasMatch(text.substring(max(0, start - 2), start))) ||
        _word.matchAsPrefix(text, end) != null) {
      return null;
    }
    return (cardId: candidate.cardId, start: start, end: end);
  }
}
