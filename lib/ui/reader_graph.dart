part of 'app.dart';

const _graphCardWidth = 136.0;
const _graphCardHeight = 72.0;
const _graphLockedHeight = 52.0;
const _graphRowStep = 100.0;
const _graphColumnStep = 144.0;
const _graphInset = 12.0;
const _graphActionInset = 12.0;
const _graphCanvas = Color(0xff13192a);

class _GraphVisit {
  final ReadingRun run;
  final ReadingEvent event;
  final _GraphVisit? previous;
  final _GraphNode node;
  final followed = <String>{};

  _GraphVisit(this.run, this.event, this.previous, this.node);

  Iterable<Choice> get available =>
      run.book.scenes[event.sceneId]!.choices.where(
        (choice) =>
            (choice.visibleWhen?.matches(event.state) ?? true) &&
            (choice.when?.matches(event.state) ?? true),
      );

  String get route {
    final source = previous;
    if (source == null) return run.name;
    final scene = run.book.scenes[source.event.sceneId]!;
    final chosen = scene.choices
        .where((choice) => choice.id == event.choiceId)
        .firstOrNull;
    return chosen == null
        ? '${run.name} · из сцены «${scene.title}»'
        : '${run.name} · ${scene.title} → ${chosen.label}';
  }
}

typedef _GraphEdge = ({_GraphNode from, _GraphNode to});
typedef _GraphAction = ({_GraphVisit visit, Choice? choice});

class _GraphNode {
  final String? sceneId;
  final Choice? choice;
  final visits = <_GraphVisit>[];
  final parents = <_GraphNode>{};
  final children = <_GraphNode>{};
  int depth = 0;
  late double column;

  _GraphNode({this.sceneId, this.choice});

  bool get locked => sceneId == null && choice == null;

  Rect get bounds => Rect.fromLTWH(
    _graphInset + column * _graphColumnStep,
    _graphInset + depth * _graphRowStep + (locked ? 8 : 0),
    _graphCardWidth,
    locked ? _graphLockedHeight : _graphCardHeight,
  );

  void connect(_GraphNode child) {
    if (identical(this, child)) return;
    children.add(child);
    child.parents.add(this);
  }

  bool reaches(_GraphNode target) {
    final seen = <_GraphNode>{};
    final pending = [this];
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (identical(node, target)) return true;
      if (seen.add(node)) pending.addAll(node.children);
    }
    return false;
  }
}

class _GraphLayout {
  final Book book;
  final _GraphVisit currentVisit;
  final Set<_GraphEdge> currentPath;
  final List<_GraphEdge> longConnections;
  final List<List<_GraphNode>> rows;
  final Size size;

  const _GraphLayout(
    this.book,
    this.currentVisit,
    this.currentPath,
    this.longConnections,
    this.rows,
    this.size,
  );

  _GraphNode get current => currentVisit.node;

  factory _GraphLayout.build(ReadingRun current, List<ReadingRun> runs) {
    final eventsById = <String, List<_GraphVisit>>{};
    final scenes = <(String, int), List<_GraphNode>>{};
    final nodes = <_GraphNode>[];
    final currentPath = <_GraphEdge>{};
    late final _GraphVisit currentVisit;

    for (final run in [current, ...runs.where((run) => run.id != current.id)]) {
      final occurrences = <String, int>{};
      _GraphVisit? previous;
      var markPath = run.id == current.id;
      for (final event in run.history) {
        final parent = previous?.node;
        final edit = event.kind == EventKind.edit && parent != null;
        final occurrence = edit
            ? occurrences[event.sceneId]!
            : occurrences.update(
                event.sceneId,
                (count) => count + 1,
                ifAbsent: () => 1,
              );
        final matchingId = eventsById.putIfAbsent(event.id, () => []);
        final shared = matchingId.where((visit) {
          final known = visit.event;
          return identical(visit.previous, previous) &&
              (identical(known, event) ||
                  (known.sceneId == event.sceneId &&
                      known.choiceId == event.choiceId &&
                      known.kind == event.kind &&
                      mapEquals(known.state, event.state)));
        }).firstOrNull;

        final _GraphVisit visit;
        if (shared != null) {
          visit = shared;
        } else {
          final candidates = scenes.putIfAbsent((
            event.sceneId,
            occurrence,
          ), () => []);
          // Repeated visits stay distinct. If different tours visit the same
          // scenes in opposite order, retain a second placement to avoid a cycle.
          final node = edit
              ? parent
              : candidates
                        .where(
                          (candidate) =>
                              parent == null ||
                              parent.children.contains(candidate) ||
                              !candidate.reaches(parent),
                        )
                        .firstOrNull ??
                    _GraphNode(sceneId: event.sceneId);
          if (!edit && !candidates.contains(node)) {
            candidates.add(node);
            nodes.add(node);
          }
          parent?.connect(node);
          visit = _GraphVisit(run, event, previous, node);
          matchingId.add(visit);
          node.visits.add(visit);
        }
        if (event.choiceId case final choice?) previous?.followed.add(choice);
        if (markPath && parent != null && !identical(parent, visit.node)) {
          currentPath.add((from: parent, to: visit.node));
        }
        if (markPath && event.id == current.anchor.eventId) {
          currentVisit = visit;
          markPath = false;
        }
        previous = visit;
      }
    }

    final options = <_GraphNode>[];
    for (final node in nodes) {
      final nextScenes = node.children.map((child) => child.sceneId).toSet();
      final named = <String, _GraphNode>{};
      var concealed = false;
      for (final visit in node.visits) {
        for (final choice in visit.available) {
          if (visit.followed.contains(choice.id) ||
              nextScenes.contains(choice.target))
            continue;
          if (visit.followed.isEmpty) {
            concealed = true;
          } else {
            named
                .putIfAbsent(choice.id, () => _GraphNode(choice: choice))
                .visits
                .add(visit);
          }
        }
      }
      final branches = [...named.values, if (concealed) _GraphNode()];
      for (final branch in branches) {
        node.connect(branch);
      }
      options.addAll(branches);
    }
    nodes.addAll(options);

    final remaining = {for (final node in nodes) node: node.parents.length};
    final ready = nodes.where((node) => node.parents.isEmpty).toList();
    final rows = <List<_GraphNode>>[];
    for (var index = 0; index < ready.length; index++) {
      final node = ready[index];
      while (rows.length <= node.depth) {
        rows.add([]);
      }
      rows[node.depth].add(node);
      for (final child in node.children) {
        child.depth = math.max(child.depth, node.depth + 1);
        final count = remaining[child]! - 1;
        remaining[child] = count;
        if (count == 0) ready.add(child);
      }
    }
    final columns = rows.map((row) => row.length).reduce(math.max);
    for (final row in rows) {
      for (var index = 0; index < row.length; index++) {
        row[index].column = index + (columns - row.length) / 2;
      }
    }
    final size = Size(
      _graphInset * 2 + _graphCardWidth + (columns - 1) * _graphColumnStep,
      _graphInset + _graphCardHeight + (rows.length - 1) * _graphRowStep + 64,
    );
    final longConnections = [
      for (final node in nodes)
        for (final parent in node.parents)
          if (node.depth > parent.depth + 1) (from: parent, to: node),
    ];
    return _GraphLayout(
      current.book,
      currentVisit,
      currentPath,
      longConnections,
      rows,
      size,
    );
  }

  String title(_GraphNode node) =>
      node.choice?.label ?? book.scenes[node.sceneId]?.title ?? 'Не открыто';

  String status(_GraphNode node) {
    if (node == current) return 'Вы здесь';
    if (node.choice != null) return 'Выбор доступен';
    if (node.parents.length > 1) return 'Сходятся пути';
    if (node.visits.length > 1) return 'Есть варианты';
    return 'Посещено';
  }
}

class _ReaderGraph extends StatefulWidget {
  final ReadingRun current;
  final List<ReadingRun> runs;
  final void Function(_GraphAction) continueFrom;

  const _ReaderGraph({
    super.key,
    required this.current,
    required this.runs,
    required this.continueFrom,
  });

  @override
  State<_ReaderGraph> createState() => _ReaderGraphState();
}

class _ReaderGraphState extends State<_ReaderGraph> {
  final _transform = TransformationController();
  final _centerButton = GlobalKey();
  late _GraphLayout _graph = _GraphLayout.build(widget.current, widget.runs);
  Size? _viewport;

  @override
  void didUpdateWidget(_ReaderGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current.id != widget.current.id ||
        oldWidget.current.anchor.eventId != widget.current.anchor.eventId ||
        !listEquals(oldWidget.runs, widget.runs)) {
      _graph = _GraphLayout.build(widget.current, widget.runs);
      _viewport = null;
    }
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _centerCurrent() {
    final viewport = _viewport;
    if (viewport == null) return;
    final scale = _transform.value.getMaxScaleOnAxis();
    final current = _graph.current.bounds;
    final center = current.center * scale;
    final width = _graph.size.width * scale;
    final height = _graph.size.height * scale;
    final x =
        (width <= viewport.width
                ? (viewport.width - width) / 2
                : (viewport.width / 2 - center.dx).clamp(
                    viewport.width - width,
                    0.0,
                  ))
            .toDouble();
    var y =
        (height <= viewport.height
                ? 0.0
                : (viewport.height / 2 - center.dy).clamp(
                    viewport.height - height,
                    0.0,
                  ))
            .toDouble();
    final controlSize = _centerButton.currentContext?.size;
    if (controlSize != null) {
      final control = Rect.fromLTWH(
        viewport.width - controlSize.width - _graphActionInset,
        viewport.height - controlSize.height - _graphActionInset,
        controlSize.width,
        controlSize.height,
      );
      final card = Rect.fromLTWH(
        x + current.left * scale,
        y + current.top * scale,
        current.width * scale,
        current.height * scale,
      );
      if (card.overlaps(control)) {
        y -= math.min(math.max(0, card.top), card.bottom - control.top + 6);
      }
    }
    _transform.value = Matrix4.diagonal3Values(scale, scale, scale)
      ..setTranslationRaw(x, y, 0);
  }

  Future<void> _open(_GraphNode node) async {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final selected = await showGeneralDialog<_GraphAction>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: const Color(0xb8070a13),
      pageBuilder: (context, _, _) => SafeArea(
        child: Align(
          alignment: landscape ? Alignment.centerRight : Alignment.bottomCenter,
          child: SizedBox(
            width: landscape ? 360 : 520,
            height: landscape ? double.infinity : null,
            child: _GraphSceneSheet(
              landscape: landscape,
              title: _graph.title(node),
              status: node.locked ? null : _graph.status(node),
              visits: node.visits,
              choice: node.choice,
              current: _graph.currentVisit,
            ),
          ),
        ),
      ),
    );
    if (mounted && selected != null) widget.continueFrom(selected);
  }

  Widget _nodes(Rect view) {
    bool visible(_GraphEdge edge) => view.overlaps(
      Rect.fromPoints(
        edge.from.bounds.bottomCenter,
        edge.to.bounds.topCenter,
      ).inflate(2),
    );
    final connections = _graph.longConnections.where(visible).toList();
    final cards = <Widget>[];
    final firstRow = (view.top / _graphRowStep).floor().clamp(
      0,
      _graph.rows.length - 1,
    );
    final lastRow = (view.bottom / _graphRowStep).ceil().clamp(
      0,
      _graph.rows.length - 1,
    );
    for (var index = firstRow; index <= lastRow; index++) {
      for (final node in _graph.rows[index]) {
        for (final parent in node.parents) {
          final edge = (from: parent, to: node);
          if (node.depth == parent.depth + 1 && visible(edge))
            connections.add(edge);
        }
        if (!view.overlaps(node.bounds.inflate(2))) continue;
        cards.add(
          Positioned.fromRect(
            rect: node.bounds,
            child: _GraphCard(
              key: ValueKey(node),
              title: _graph.title(node),
              status: node.locked ? null : _graph.status(node),
              current: node == _graph.current,
              open: () => _open(node),
            ),
          ),
        );
      }
    }
    return SizedBox.fromSize(
      size: _graph.size,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _GraphConnections(connections, _graph.currentPath),
            ),
          ),
          ...cards,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 800),
      child: LayoutBuilder(builder: _page),
    ),
  );

  Widget _page(BuildContext context, BoxConstraints available) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: available.maxHeight * .42),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Карта пути',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'serif',
                  fontSize: 36,
                  height: 1.08,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '${_graph.book.title} · ${widget.current.name}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 8),
              const Wrap(
                spacing: 13,
                runSpacing: 4,
                children: [
                  _GraphLegendDot('Вы здесь', gold),
                  _GraphLegendDot('Посещено', Color(0xffa9b9ee)),
                  _GraphLegendDot('Не открыто', muted, open: true),
                ],
              ),
            ],
          ),
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (_viewport != constraints.biggest) {
                _viewport = constraints.biggest;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _centerCurrent();
                });
              }
              return DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: const Color(0xff384360)),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const CustomPaint(painter: _GraphBackground()),
                      InteractiveViewer.builder(
                        transformationController: _transform,
                        boundaryMargin: const EdgeInsets.all(240),
                        minScale: .85,
                        maxScale: 1.65,
                        trackpadScrollCausesScale: true,
                        builder: (context, viewport) {
                          final points = [
                            viewport.point0,
                            viewport.point1,
                            viewport.point2,
                            viewport.point3,
                          ];
                          return _nodes(
                            Rect.fromLTRB(
                              points.map((point) => point.x).reduce(math.min),
                              points.map((point) => point.y).reduce(math.min),
                              points.map((point) => point.x).reduce(math.max),
                              points.map((point) => point.y).reduce(math.max),
                            ),
                          );
                        },
                      ),
                      Positioned(
                        left: _graphActionInset,
                        right: _graphActionInset,
                        bottom: _graphActionInset,
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: OutlinedButton(
                            key: _centerButton,
                            onPressed: _centerCurrent,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              backgroundColor: const Color(0xff20283c),
                              side: const BorderSide(color: Color(0xff536183)),
                              shape: const StadiumBorder(),
                              elevation: 3,
                              shadowColor: const Color(0xc7080c18),
                            ),
                            child: const Text(
                              'К текущей сцене',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ],
  );
}

class _GraphLegendDot extends StatelessWidget {
  final String label;
  final Color color;
  final bool open;

  const _GraphLegendDot(this.label, this.color, {this.open = false});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: open ? null : color,
          border: open ? Border.all(color: color) : null,
        ),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label, style: const TextStyle(fontSize: 12, color: muted)),
      ),
    ],
  );
}

class _GraphCard extends StatelessWidget {
  final String title;
  final String? status;
  final bool current;
  final VoidCallback open;

  const _GraphCard({
    super.key,
    required this.title,
    required this.status,
    required this.current,
    required this.open,
  });

  @override
  Widget build(BuildContext context) {
    final locked = status == null;
    final radius = BorderRadius.circular(9);
    return Material(
      color: current
          ? const Color(0xff352a31)
          : locked
          ? const Color(0xff161d30)
          : const Color(0xff202b45),
      borderRadius: radius,
      elevation: locked ? 0 : 2,
      child: InkWell(
        borderRadius: radius,
        onTap: open,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: current ? gold : const Color(0xff526183),
              width: current ? 1.5 : 1,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: locked ? 13 : 16,
                      height: 1.12,
                      fontWeight: locked ? FontWeight.normal : FontWeight.bold,
                      fontFamily: locked ? null : 'serif',
                    ),
                  ),
                ),
                if (status case final label?) ...[
                  const SizedBox(height: 3),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.15,
                      color: current
                          ? const Color(0xffffe0af)
                          : const Color(0xffd3dcfa),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GraphBackground extends CustomPainter {
  const _GraphBackground();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawColor(_graphCanvas, BlendMode.src);
    final paint = Paint()..color = const Color(0x85536282);
    for (var x = 9.0; x < size.width; x += 18) {
      for (var y = 9.0; y < size.height; y += 18) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_GraphBackground oldDelegate) => false;
}

class _GraphConnections extends CustomPainter {
  final List<_GraphEdge> connections;
  final Set<_GraphEdge> currentPath;

  const _GraphConnections(this.connections, this.currentPath);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final edge in connections) {
      final from = edge.from.bounds.bottomCenter;
      final to = edge.to.bounds.topCenter;
      final middle = (from.dy + to.dy) / 2;
      final path = Path()
        ..moveTo(from.dx, from.dy)
        ..cubicTo(from.dx, middle, to.dx, middle, to.dx, to.dy);
      final active = currentPath.contains(edge);
      paint.color = active ? gold : const Color(0xff8292ca);
      paint.strokeWidth = active ? 2 : 1.5;
      if (edge.to.locked) {
        for (final metric in path.computeMetrics()) {
          for (var start = 0.0; start < metric.length; start += 8) {
            canvas.drawPath(
              metric.extractPath(start, math.min(metric.length, start + 3)),
              paint,
            );
          }
        }
      } else {
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_GraphConnections oldDelegate) =>
      !identical(currentPath, oldDelegate.currentPath) ||
      !listEquals(connections, oldDelegate.connections);
}

class _GraphSceneSheet extends StatefulWidget {
  final bool landscape;
  final String title;
  final String? status;
  final List<_GraphVisit> visits;
  final Choice? choice;
  final _GraphVisit current;

  const _GraphSceneSheet({
    required this.landscape,
    required this.title,
    required this.status,
    required this.visits,
    required this.choice,
    required this.current,
  });

  @override
  State<_GraphSceneSheet> createState() => _GraphSceneSheetState();
}

class _GraphSceneSheetState extends State<_GraphSceneSheet> {
  late _GraphVisit? _visit = widget.visits.contains(widget.current)
      ? widget.current
      : widget.visits.firstOrNull;
  _GraphAction? _pending;

  void _continue(_GraphVisit visit, [Choice? choice]) {
    final action = (visit: visit, choice: choice);
    if ((identical(visit, widget.current) && choice == null) ||
        (choice != null &&
            visit.run.id == widget.current.run.id &&
            visit.event.id == widget.current.run.head.id)) {
      Navigator.pop(context, action);
    } else {
      setState(() => _pending = action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visit = _visit;
    final pending = _pending;
    final choice = widget.choice;
    final title = pending == null
        ? widget.title
        : pending.choice == null
        ? 'Продолжить с этой сцены?'
        : 'Выбрать «${pending.choice!.label}»?';
    return Material(
      color: const Color(0xff20283c),
      borderRadius: widget.landscape
          ? const BorderRadius.horizontal(left: Radius.circular(16))
          : const BorderRadius.vertical(top: Radius.circular(16)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.status case final status?)
                        Text(
                          status,
                          style: const TextStyle(color: gold, fontSize: 13),
                        ),
                      Text(
                        title,
                        style: const TextStyle(
                          fontFamily: 'serif',
                          fontSize: 26,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                  tooltip: 'Закрыть',
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (visit == null)
              const Text(
                'Сцена появится на карте, когда вы прочитаете её.',
                style: TextStyle(color: muted),
              )
            else if (pending != null) ...[
              const Text(
                'Новое прохождение сохранит состояние выбранного пути. Исходное прохождение останется в сохранениях.',
                style: TextStyle(color: muted),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => setState(() => _pending = null),
                child: const Text('Назад'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, pending),
                child: const Text('Создать ветку'),
              ),
            ] else ...[
              if (widget.visits.length > 1) ...[
                const Text(
                  'С какого пути продолжить?',
                  style: TextStyle(color: muted),
                ),
                for (final (index, route) in widget.visits.indexed)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      identical(route, visit)
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                    ),
                    title: Text('Путь ${index + 1} · ${route.route}'),
                    subtitle: _visitState(route),
                    selected: identical(route, visit),
                    onTap: () => setState(() => _visit = route),
                  ),
                const SizedBox(height: 12),
              ],
              FilledButton(
                onPressed: () => _continue(visit, choice),
                child: Text(
                  choice != null
                      ? 'Сделать выбор'
                      : identical(visit, widget.current)
                      ? 'Вернуться к чтению'
                      : 'Продолжить отсюда',
                ),
              ),
              if (widget.visits.length == 1 &&
                  !identical(visit, widget.current))
                Text(visit.route, style: const TextStyle(color: muted)),
              if (choice == null && visit.followed.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text(
                  'Ответы в этой сцене',
                  style: TextStyle(color: muted),
                ),
                for (final available in visit.available)
                  OutlinedButton(
                    onPressed: () => _continue(visit, available),
                    child: Text(available.label),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

Widget? _visitState(_GraphVisit visit) {
  final state = visit.event.state;
  final indicators = visit.run.book.variables.values.where(
    (variable) =>
        variable.type == VariableType.integer &&
        (variable.when?.matches(state) ?? true),
  );
  final details = [
    if (visit.event.kind == EventKind.edit) 'Правка состояния',
    for (final variable in indicators)
      '${variable.label} ${state[variable.id]}',
  ];
  return details.isEmpty ? null : Text(details.join(' · '));
}
