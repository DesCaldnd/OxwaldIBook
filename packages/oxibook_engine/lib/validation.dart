part of 'oxibook.dart';

enum ValidationStatus { valid, invalid, incomplete }

final class ValidationReport {
  final ValidationStatus status;
  final int checkedStates;
  final String? message;
  final String? sceneId;
  final World? state;
  final List<String> path;
  final Set<String> unreachableScenes;

  const ValidationReport._(
    this.status,
    this.checkedStates, {
    this.message,
    this.sceneId,
    this.state,
    this.path = const [],
    this.unreachableScenes = const {},
  });

  bool get isValid => status == ValidationStatus.valid;

  @override
  String toString() {
    final location = sceneId == null
        ? ''
        : '\nСцена: $sceneId, состояние: $state';
    final route = path.isEmpty ? '' : '\nПуть: ${path.join(' → ')}';
    return '${message ?? 'Проверено состояний: $checkedStates'}$location$route';
  }
}

final class _SearchNode {
  final Scene scene;
  final World state;
  final int? parent;
  final String via;

  _SearchNode(this.scene, this.state, this.parent, this.via);
}

final class _BudgetExceeded implements Exception {}

final class BookValidator {
  static ValidationReport validate(
    Book book, {
    int stateBudget = 40000,
    int workBudget = 800000,
  }) {
    final nodes = <_SearchNode>[];
    final index = <String, int>{};
    final reverse = <List<int>>[];
    final editable = book.variables.values
        .where((variable) => variable.editable)
        .toList();
    final fixed = book.variables.values
        .where((variable) => !variable.editable)
        .toList();
    final testedEdits = <String>{};
    final visitedScenes = <String>{};
    final evaluator = _WorkLimit(workBudget);

    String key(Scene scene, World state, Iterable<Variable> variables) =>
        jsonEncode([
          scene.id,
          for (final variable in variables) state[variable.id],
        ]);

    int enqueue(Scene scene, World state, int? parent, String via) {
      final stateKey = key(scene, state, book.variables.values);
      final previous = index[stateKey];
      if (previous != null) return previous;
      if (nodes.length >= stateBudget) throw _BudgetExceeded();
      final next = nodes.length;
      nodes.add(_SearchNode(scene, state, parent, via));
      reverse.add([]);
      index[stateKey] = next;
      visitedScenes.add(scene.id);
      return next;
    }

    void insertEdits(_SearchNode node, int position) {
      if (editable.isEmpty ||
          !testedEdits.add(key(node.scene, node.state, fixed)))
        return;
      final state = Map<String, Object>.of(node.state);
      void enumerate(int depth) {
        if (depth == editable.length) {
          evaluator.tick();
          if (!_sameState(state, node.state)) {
            enqueue(
              node.scene,
              Map.unmodifiable(state),
              position,
              'Чит-правка $state',
            );
          }
          return;
        }
        final variable = editable[depth];
        for (final value in variable.domain) {
          state[variable.id] = value;
          enumerate(depth + 1);
        }
      }

      enumerate(0);
    }

    ValidationReport counterexample(String message, int position) {
      final path = <String>[];
      final node = nodes[position];
      for (
        int? current = position;
        current != null;
        current = nodes[current].parent
      ) {
        path.add(nodes[current].via);
      }
      return ValidationReport._(
        ValidationStatus.invalid,
        nodes.length,
        message: message,
        sceneId: node.scene.id,
        state: node.state,
        path: List.unmodifiable(path.reversed),
      );
    }

    try {
      enqueue(book.scenes[book.start]!, book.initialState, null, book.start);
      final canFinish = <int>{};
      final frontier = Queue<int>();
      for (var position = 0; position < nodes.length; position++) {
        final node = nodes[position];
        if (!node.scene.paragraphs.any((p) {
          evaluator.tick();
          return p.when?.matches(node.state) ?? true;
        })) {
          return counterexample('В сцене отсутствует видимый текст', position);
        }
        if (node.scene.ending) {
          canFinish.add(position);
          frontier.add(position);
        } else {
          for (final choice in node.scene.choices) {
            evaluator.tick();
            if (!choice._available(node.state)) continue;
            final next = enqueue(
              book.scenes[choice.target]!,
              choice._apply(node.state),
              position,
              '${node.scene.id}/${choice.id}',
            );
            reverse[next].add(position);
          }
        }
        insertEdits(node, position);
      }
      // A route to an ending may use ordinary choices only.
      while (frontier.isNotEmpty) {
        for (final parent in reverse[frontier.removeFirst()]) {
          if (canFinish.add(parent)) frontier.add(parent);
        }
      }
      for (var position = 0; position < nodes.length; position++) {
        if (!canFinish.contains(position)) {
          return counterexample(
            'Из состояния невозможно попасть в концовку',
            position,
          );
        }
      }
      return ValidationReport._(
        ValidationStatus.valid,
        nodes.length,
        unreachableScenes: Set.unmodifiable(
          book.scenes.keys.toSet().difference(visitedScenes),
        ),
      );
    } on _BudgetExceeded {
      return ValidationReport._(
        ValidationStatus.incomplete,
        nodes.length,
        message: 'Проверка не завершена: превышен бюджет поиска.',
      );
    }
  }
}

final class _WorkLimit {
  int remaining;
  _WorkLimit(this.remaining);
  void tick() {
    if (remaining-- <= 0) throw _BudgetExceeded();
  }
}
