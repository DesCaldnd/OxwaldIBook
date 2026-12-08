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
  final bool repeated;

  const _GraphVisit(this.run, this.event, {required this.repeated});
}

class _GraphNode {
  final _GraphVisit? visit;
  final children = <_GraphNode>[];
  _GraphNode? parent;
  late int depth;
  late double column;

  _GraphNode(this.visit);

  bool get locked => visit == null;

  Rect get bounds => Rect.fromLTWH(
    _graphInset + column * _graphColumnStep,
    _graphInset + depth * _graphRowStep + (locked ? 8 : 0),
    _graphCardWidth,
    locked ? _graphLockedHeight : _graphCardHeight,
  );
}

class _GraphLayout {
  final Book book;
  final _GraphNode current;
  final Set<_GraphNode> currentPath;
  final List<List<_GraphNode>> rows;
  final Size size;

  const _GraphLayout(
    this.book,
    this.current,
    this.currentPath,
    this.rows,
    this.size,
  );

  factory _GraphLayout.build(ReadingRun current, List<ReadingRun> runs) {
    final eventsById = <String, List<_GraphNode>>{};
    final visits = <_GraphNode>[];
    final roots = <_GraphNode>[];
    final scenesSeen = <String>{};
    late final _GraphNode currentNode;
    for (final run in [current, ...runs.where((run) => run.id != current.id)]) {
      _GraphNode? parent;
      for (final event in run.history) {
        final matchingId = eventsById.putIfAbsent(event.id, () => []);
        // Imported histories can reuse an event ID. The already matched
        // parent and the event data must agree for the paths to join.
        final shared = matchingId.where((node) {
          final known = node.visit!.event;
          return identical(node.parent, parent) &&
              (identical(known, event) ||
                  (known.sceneId == event.sceneId &&
                      known.choiceId == event.choiceId &&
                      known.kind == event.kind &&
                      mapEquals(known.state, event.state)));
        }).firstOrNull;
        final node =
            shared ??
            _GraphNode(
              _GraphVisit(run, event, repeated: !scenesSeen.add(event.sceneId)),
            );
        if (shared == null) {
          matchingId.add(node);
          visits.add(node);
          node.parent = parent;
          if (parent == null) {
            roots.add(node);
          } else {
            parent.children.add(node);
          }
        }
        if (run.id == current.id && event.id == current.anchor.eventId) {
          currentNode = node;
        }
        parent = node;
      }
    }

    for (final node in visits) {
      final event = node.visit!.event;
      final followed = {
        for (final child in node.children) child.visit!.event.choiceId,
      };
      final hasUnvisitedChoice = current.book.scenes[event.sceneId]!.choices
          .any(
            (choice) =>
                !followed.contains(choice.id) &&
                (choice.visibleWhen?.matches(event.state) ?? true) &&
                (choice.when?.matches(event.state) ?? true),
          );
      if (hasUnvisitedChoice) {
        node.children.add(_GraphNode(null)..parent = node);
      }
    }

    final currentPath = <_GraphNode>{};
    for (_GraphNode? node = currentNode; node != null; node = node.parent) {
      currentPath.add(node);
    }

    final rows = <List<_GraphNode>>[];
    final visitOrder = <_GraphNode>[];
    final pending = [for (final root in roots.reversed) (root, 0)];
    var columns = 0;
    while (pending.isNotEmpty) {
      final (node, depth) = pending.removeLast();
      node.depth = depth;
      if (depth == rows.length) rows.add([]);
      rows[depth].add(node);
      visitOrder.add(node);
      if (node.children.isEmpty) node.column = (columns++).toDouble();
      pending.addAll(node.children.reversed.map((child) => (child, depth + 1)));
    }
    for (final node in visitOrder.reversed) {
      if (node.children.isNotEmpty) {
        node.column =
            (node.children.first.column + node.children.last.column) / 2;
      }
    }
    final size = Size(
      _graphInset * 2 + _graphCardWidth + (columns - 1) * _graphColumnStep,
      _graphInset + _graphCardHeight + (rows.length - 1) * _graphRowStep + 64,
    );
    return _GraphLayout(current.book, currentNode, currentPath, rows, size);
  }

  String title(_GraphNode node) => node.locked
      ? 'Не открыто'
      : book.scenes[node.visit!.event.sceneId]!.title;

  String status(_GraphNode node) {
    if (node == current) return 'Вы здесь';
    if (node.visit!.event.kind == EventKind.edit) return 'Правка состояния';
    if (node.visit!.repeated) return 'Повторное посещение';
    return 'Посещено';
  }
}

class _ReaderGraph extends StatefulWidget {
  final ReadingRun current;
  final List<ReadingRun> runs;
  final void Function(ReadingRun, ReadingEvent) continueFrom;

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
    final visit = node.visit;
    final title = _graph.title(node);
    final current = node == _graph.current;
    final status = visit == null ? null : _graph.status(node);
    final selected = await showGeneralDialog<bool>(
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
              title: title,
              status: status,
              runName: visit?.run.name,
              activeRunName: widget.current.name,
              current: current,
            ),
          ),
        ),
      ),
    );
    if (mounted && selected == true && visit != null) {
      widget.continueFrom(visit.run, visit.event);
    }
  }

  Widget _nodes(Rect view) {
    final connections = <_GraphNode>[];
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
        final parent = node.parent;
        if (parent != null &&
            view.overlaps(
              Rect.fromPoints(
                parent.bounds.bottomCenter,
                node.bounds.topCenter,
              ).inflate(2),
            )) {
          connections.add(node);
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
  final List<_GraphNode> connections;
  final Set<_GraphNode> currentPath;

  const _GraphConnections(this.connections, this.currentPath);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final node in connections) {
      final from = node.parent!.bounds.bottomCenter;
      final to = node.bounds.topCenter;
      final middle = (from.dy + to.dy) / 2;
      final path = Path()
        ..moveTo(from.dx, from.dy)
        ..cubicTo(from.dx, middle, to.dx, middle, to.dx, to.dy);
      final active = currentPath.contains(node);
      paint.color = active ? gold : const Color(0xff8292ca);
      paint.strokeWidth = active ? 2 : 1.5;
      if (node.locked) {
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
  final String? runName;
  final String activeRunName;
  final bool current;

  const _GraphSceneSheet({
    required this.landscape,
    required this.title,
    required this.status,
    required this.runName,
    required this.activeRunName,
    required this.current,
  });

  @override
  State<_GraphSceneSheet> createState() => _GraphSceneSheetState();
}

class _GraphSceneSheetState extends State<_GraphSceneSheet> {
  bool _confirming = false;

  @override
  Widget build(BuildContext context) {
    final locked = widget.status == null;
    final title = _confirming ? 'Продолжить с этой сцены?' : widget.title;
    final description = locked
        ? 'Сцена появится на карте, когда вы прочитаете её.'
        : _confirming
        ? 'Откроется новое прохождение со сцены «${widget.title}». '
              '«${widget.activeRunName}» останется в сохранениях.'
        : 'Прохождение · ${widget.runName}';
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
            Text(description, style: const TextStyle(color: muted)),
            if (!locked) ...[
              const SizedBox(height: 16),
              if (_confirming)
                OutlinedButton(
                  onPressed: () => setState(() => _confirming = false),
                  child: const Text('Назад'),
                ),
              FilledButton(
                onPressed: () {
                  if (_confirming || widget.current) {
                    Navigator.pop(context, true);
                  } else {
                    setState(() => _confirming = true);
                  }
                },
                child: Text(
                  _confirming
                      ? 'Создать ветку'
                      : widget.current
                      ? 'Вернуться к чтению'
                      : 'Продолжить отсюда',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
