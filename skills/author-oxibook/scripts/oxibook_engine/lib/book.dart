part of 'oxibook.dart';

enum VariableType { boolean, integer, enumeration }

final class Variable {
  final String id;
  final String label;
  final VariableType type;
  final Object initial;
  final int? min;
  final int? max;
  final List<String> values;
  final bool editable;
  final String? fact;
  Condition? _when;
  Condition? get when => _when;

  Variable._(Json data)
    : id = _id(data['id']),
      label = _string(data['label'], 160),
      type = _enum(VariableType.values, data['type']),
      initial = data['initial'] ?? _invalid('Отсутствует начальное значение'),
      min = data['min'] == null ? null : _integer(data['min']),
      max = data['max'] == null ? null : _integer(data['max']),
      values = List.unmodifiable(
        _limitedList(
          data['values'] ?? [],
          128,
        ).map((value) => _string(value, 96)),
      ),
      editable = _boolean(data['editable'] ?? false),
      fact = _optional(data['fact']) {
    if (RegExp(r'^[0-9]').hasMatch(id) ||
        const ['and', 'or', 'not', 'true', 'false'].contains(id)) {
      _invalid('Недопустимое имя переменной: $id');
    }
    if (type == VariableType.integer) {
      if (min == null ||
          max == null ||
          min! > max! ||
          min! < -1000000 ||
          max! > 1000000 ||
          max! - min! > 10000) {
        _invalid('Требуется целочисленный диапазон для $id');
      }
    } else if (min != null || max != null) {
      _invalid('Диапазон поддерживается только для целых чисел: $id');
    }
    if (type == VariableType.enumeration) {
      if (values.isEmpty || values.toSet().length != values.length) {
        _invalid('Требуется непустой список уникальных значений для $id');
      }
    } else if (values.isNotEmpty) {
      _invalid('Список значений поддерживается только для перечислений: $id');
    }
    if (!accepts(initial)) _invalid('Неверное начальное значение: $id');
  }

  bool accepts(Object? value) => switch (type) {
    VariableType.boolean => value is bool,
    VariableType.integer => value is int && value >= min! && value <= max!,
    VariableType.enumeration => value is String && values.contains(value),
  };

  Iterable<Object> get domain sync* {
    switch (type) {
      case VariableType.boolean:
        yield false;
        yield true;
      case VariableType.integer:
        for (var value = min!; value <= max!; value++) {
          yield value;
        }
      case VariableType.enumeration:
        yield* values;
    }
  }
}

final class Paragraph {
  final String text;
  final Condition? when;
  final _Knowledge _knowledge;
  Paragraph._(this.text, this.when, [this._knowledge = _Knowledge.empty]);

  factory Paragraph._read(Object? raw, Map<String, Variable> variables) {
    if (raw is String) return Paragraph._(_string(raw, 20000), null);
    final data = _object(raw);
    final text = _string(data['text'], 20000);
    return Paragraph._(
      text,
      Condition._read(data['when'], variables),
      _Knowledge._read(data, prose: text),
    );
  }
}

final class Choice {
  final String id;
  final String label;
  final String target;
  final Condition? when;
  final Condition? visibleWhen;
  final String? lockedReason;
  final String? leavesHub;
  final List<_Effect> _effects;
  final _Knowledge _knowledge;

  Choice._(Json data, Map<String, Variable> variables)
    : id = _id(data['id']),
      label = _string(data['label'], 240),
      target = _id(data['target']),
      when = Condition._read(data['when'], variables),
      visibleWhen = Condition._read(data['visibleWhen'], variables),
      lockedReason = _optional(data['lockedReason']),
      leavesHub = data['leavesHub'] == null ? null : _id(data['leavesHub']),
      _knowledge = _Knowledge._read(data),
      _effects = List.unmodifiable(
        _limitedList(
          data['effects'] ?? [],
          64,
        ).map((item) => _Effect._read(item, variables)),
      );

  bool _available(World state) =>
      (visibleWhen?.matches(state) ?? true) && (when?.matches(state) ?? true);

  World _apply(World state) {
    if (_effects.isEmpty) return state;
    final next = Map<String, Object>.of(state);
    for (final effect in _effects) {
      effect.apply(next);
    }
    return Map.unmodifiable(next);
  }
}

final class _Effect {
  final Variable variable;
  final bool add;
  final Object value;

  _Effect(this.variable, this.add, this.value);

  static _Effect _read(Object? value, Map<String, Variable> variables) {
    final source = _string(value);
    final match = RegExp(
      r'^(set|add)\s+([a-zA-Z_][a-zA-Z0-9_.-]*)\s+(?:=\s+)?(.+)$',
    ).firstMatch(source);
    if (match == null) _invalid('Неверный эффект: $source');
    final variable = variables[match[2]];
    if (variable == null) _invalid('Неизвестная переменная в эффекте: $source');
    final add = match[1] == 'add';
    final Object? literal = jsonDecode(match[3]!);
    if (literal == null ||
        (add
            ? variable.type != VariableType.integer ||
                  literal is! int ||
                  literal.abs() > 1000000
            : !variable.accepts(literal))) {
      _invalid('Недопустимое значение в эффекте: $source');
    }
    return _Effect(variable, add, literal);
  }

  void apply(Map<String, Object> state) {
    state[variable.id] = add
        ? ((state[variable.id] as int) + (value as int)).clamp(
            variable.min!,
            variable.max!,
          )
        : value;
  }
}

final class Scene {
  final String id;
  final String title;
  final String chapter;
  final List<Paragraph> paragraphs;
  final List<Choice> choices;
  final bool ending;
  final _Knowledge _knowledge;
  late final List<({int index, Paragraph paragraph})> _annotated = [
    for (final (index, paragraph) in paragraphs.indexed)
      if (!paragraph._knowledge.isEmpty) (index: index, paragraph: paragraph),
  ];
  late final _conditionalAnnotations = _annotated.any(
    (entry) => entry.paragraph.when != null,
  );
  late final _annotationCards = {
    for (final entry in _annotated)
      for (final reveal in entry.paragraph._knowledge.reveals) reveal.cardId,
  };

  Scene._(Json data, Map<String, Variable> variables)
    : id = _id(data['id']),
      title = _string(data['title'], 160),
      chapter = _string(data['chapter'] ?? 'Глава', 160),
      _knowledge = _Knowledge._read(data),
      paragraphs = List.unmodifiable(
        _limitedList(
          data['paragraphs'],
          512,
        ).map((item) => Paragraph._read(item, variables)),
      ),
      choices = _items(
        data['choices'] ?? [],
        (item) => Choice._(item, variables),
        128,
      ),
      ending = _boolean(data['ending'] ?? false) {
    if (paragraphs.isEmpty) _invalid('Недопустимое число абзацев: $id');
    if (ending && choices.isNotEmpty)
      _invalid('Концовка содержит варианты: $id');
    _index(choices, (choice) => choice.id);
  }
}

enum QuestStatus { hidden, available, completed, skipped, inactive }

final class Quest {
  final String id;
  final String title;
  final String hub;
  final Condition? visibleWhen;
  final Condition? availableWhen;
  final Condition completeWhen;

  Quest._(Json data, Map<String, Variable> variables)
    : id = _id(data['id']),
      title = _string(data['title'], 160),
      hub = _id(data['hub']),
      visibleWhen = Condition._read(data['visibleWhen'], variables),
      availableWhen = Condition._read(data['availableWhen'], variables),
      completeWhen =
          Condition._read(data['completeWhen'], variables) ??
          _invalid('У задания отсутствует условие завершения');
}

final class Book {
  final String id;
  final String revision;
  final String title;
  final String author;
  final String description;
  final String genre;
  final String start;
  final Map<String, Scene> scenes;
  final Map<String, Variable> variables;
  final List<Quest> quests;
  final Map<String, StoryCard> cards;
  final Uint8List? cover;
  final Json _manifest;
  final Json _story;
  final String _instanceId = _newId();

  Book._(this._manifest, this._story, this.cover, this.variables)
    : id = _id(_manifest['id']),
      revision = _id(_manifest['revision']),
      title = _string(_manifest['title'], 160),
      author = _string(_manifest['author'], 160),
      genre = _string(_manifest['genre'] ?? 'Интерактивная книга', 160),
      description = _string(_manifest['description'], 3000),
      start = _id(_story['start']),
      cards = _index(
        _items(_story['cards'] ?? [], StoryCard._, 256),
        (card) => card.id,
      ),
      scenes = _index(
        _items(_story['scenes'], (item) => Scene._(item, variables), 2000),
        (scene) => scene.id,
      ),
      quests = _items(
        _story['quests'] ?? [],
        (item) => Quest._(item, variables),
        128,
      ) {
    _index(quests, (quest) => quest.id);
    if (!scenes.containsKey(start))
      _invalid('Начальная сцена не существует: $start');
    final hubs = quests.map((quest) => quest.hub).toSet();
    for (final scene in scenes.values) {
      scene._knowledge._verify(cards);
      for (final annotation in scene._annotated) {
        annotation.paragraph._knowledge._verify(cards);
      }
      for (final choice in scene.choices) {
        choice._knowledge._verify(cards);
        if (!scenes.containsKey(choice.target))
          _invalid('Сцена ${scene.id}: неизвестный переход ${choice.target}');
        if (choice.leavesHub != null && !hubs.contains(choice.leavesHub)) {
          _invalid('Сцена ${scene.id}: неизвестный хаб ${choice.leavesHub}');
        }
      }
    }
  }

  late final _aliases = _AliasIndex(cards.values);
  late final _hasRecap = scenes.values.any(
    (scene) =>
        scene._knowledge.recap != null ||
        scene.choices.any((choice) => choice._knowledge.recap != null) ||
        scene._annotated.any(
          (entry) => entry.paragraph._knowledge.recap != null,
        ),
  );

  World get initialState => Map.unmodifiable(
    variables.map((id, variable) => MapEntry(id, variable.initial)),
  );

  static Book _read(Json manifest, Json story, Uint8List? cover) {
    if (manifest['format'] != 1)
      _invalid('Неподдерживаемая версия формата книги');
    final source = _list(story['variables'] ?? []);
    final variables = _index(
      _items(source, Variable._, 48),
      (variable) => variable.id,
    );
    for (final raw in source) {
      final data = _object(raw);
      variables[data['id']]!._when = Condition._read(data['when'], variables);
    }
    return Book._(manifest, story, cover, variables);
  }
}
