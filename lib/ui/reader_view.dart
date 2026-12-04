import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../domain/oxibook.dart';
import 'styles.dart';

part 'reader_rows.dart';

typedef ReaderAnchorChanged = void Function(ReadingAnchor anchor);

enum _RowKind { heading, paragraph, decision, button, space }

class _ReaderRow {
  const _ReaderRow(
    this.kind,
    this.eventId, {
    this.text = '',
    this.caption = '',
    this.paragraph = 0,
    this.part = 0,
    this.textStart = 0,
    this.source,
    this.press,
  });

  final _RowKind kind;
  final String eventId;
  final String text;
  final String caption;
  final int paragraph;
  final int part;
  final int textStart;
  final String? source;
  final VoidCallback? press;
}

class ReaderView extends StatefulWidget {
  const ReaderView({
    super.key,
    required this.run,
    required this.settings,
    required this.togglePanels,
    required this.changeFont,
    required this.anchorChanged,
    required this.choose,
    required this.fork,
    required this.openMap,
    this.openCard,
    this.jump,
  });

  final ReadingRun run;
  final ReadingSettings settings;
  final VoidCallback togglePanels;
  final ValueChanged<double> changeFont;
  final ReaderAnchorChanged anchorChanged;
  final ValueChanged<Choice> choose;
  final ValueChanged<ReadingEvent> fork;
  final VoidCallback openMap;
  final ValueChanged<KnownCard>? openCard;
  final ReadingAnchor? jump;

  @override
  State<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends State<ReaderView> {
  late ScrollController _scroll;
  final _pointers = <int, Offset>{};
  late _ReaderRows _rows;
  late _RowOffsets _up;
  late _RowOffsets _forward;
  int _center = 0;
  int _layoutId = 0;
  static const _centerKey = ValueKey('reading-center');
  double _width = 0;
  TextStyle? _lastProse;
  TextScaler _scaler = TextScaler.noScaling;
  TextScaler _lastScaler = TextScaler.noScaling;
  Locale? _locale;
  ReadingAnchor? _pending;
  ReadingAnchor? _pinchAnchor;
  double _pinchFocus = 0;
  double _restoreFocus = 0;
  double _initialDistance = 0;
  double _initialSize = 0;
  bool _pinched = false;
  Offset? _initialPoint;
  bool _moved = false;
  ScrollHoldController? _hold;
  TextPainter? _positionPainter;
  int? _positionPainterIndex;
  Timer? _namePress;
  bool _held = false;

  @override
  void initState() {
    super.initState();
    _rows = _ReaderRows(widget.run, this);
    _pending = widget.jump ?? widget.run.anchor;
  }

  @override
  void didUpdateWidget(ReaderView old) {
    super.didUpdateWidget(old);
    if (old.run.id != widget.run.id || old.run.head.id != widget.run.head.id) {
      if (old.run.id == widget.run.id &&
          widget.run.head.previousId == old.run.head.id) {
        _rows.append(widget.run, this);
      } else {
        _rows = _ReaderRows(widget.run, this);
      }
      _pending = widget.jump ?? widget.run.anchor;
    } else if (widget.jump != null && !identical(old.jump, widget.jump)) {
      _pending = widget.jump;
    }
  }

  @override
  void dispose() {
    _hold?.cancel();
    _namePress?.cancel();
    _clearPositionPainter();
    if (_layoutId != 0) _scroll.dispose();
    super.dispose();
  }

  void _restore(ReadingAnchor anchor) {
    final (index, position) = _locationOf(anchor);
    _center = index;
    _clearPositionPainter();
    _up = _RowOffsets(_center, (i) => _measureRow(_center - i - 1));
    _forward = _RowOffsets(
      _rows.length - _center,
      (i) => _measureRow(_center + i),
    );
    final previous = _layoutId == 0 ? null : _scroll;
    previous?.removeListener(_scrolled);
    final layout = ++_layoutId;
    _scroll = ScrollController(
      initialScrollOffset: _center == 0
          ? math.max(0.0, position - _restoreFocus)
          : position - _restoreFocus,
      keepScrollOffset: false,
    )..addListener(_scrolled);
    _restoreFocus = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previous?.dispose();
      if (!mounted || _layoutId != layout || !_scroll.hasClients) return;
      _pending = null;
      final position = _scroll.position;
      final corrected = position.pixels.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (position.pixels != corrected) _scroll.jumpTo(corrected);
      _scrolled();
    });
  }

  TextPainter _layout(String text, TextStyle style, {double pad = 0}) =>
      TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: _scaler,
        locale: _locale,
      )..layout(maxWidth: math.max(1, _width - pad));

  double _measure(String text, TextStyle style, {double pad = 0}) {
    final painter = _layout(text, style, pad: pad);
    final value = painter.height;
    painter.dispose();
    return value;
  }

  void _clearPositionPainter() {
    _positionPainter?.dispose();
    _positionPainter = null;
    _positionPainterIndex = null;
  }

  TextPainter _painterFor(int index, _ReaderRow row) {
    if (_positionPainterIndex != index) {
      _clearPositionPainter();
      _positionPainter = _layout(row.text, _lastProse ?? widget.settings.prose);
      _positionPainterIndex = index;
    }
    return _positionPainter!;
  }

  TextStyle get _titleStyle => widget.settings.prose.copyWith(
    fontSize: widget.settings.size + 5,
    height: 1.16,
  );
  TextStyle get _captionStyle => const TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.bold,
    letterSpacing: 1.3,
    color: gold,
  );
  TextStyle get _decisionStyle => widget.settings.prose.copyWith(
    fontSize: 15,
    fontStyle: FontStyle.italic,
    color: gold,
  );
  TextStyle get _buttonStyle =>
      const TextStyle(fontSize: 14, height: 1.25, color: Color(0xfff3f2f8));

  double _measureRow(int index) {
    final row = _rows[index];
    return switch (row.kind) {
      _RowKind.heading =>
        (index == 0 ? 36 : 37) +
            _measure(row.text, _titleStyle) +
            (row.caption.isEmpty
                ? 0
                : 10 + _measure(row.caption.toUpperCase(), _captionStyle)),
      _RowKind.paragraph =>
        _measure(row.text, widget.settings.prose) + (row.part == 0 ? 11 : 0),
      _RowKind.decision => _measure(row.text, _decisionStyle) + 22,
      _RowKind.button =>
        math.max(48, _measure(row.text, _buttonStyle, pad: 30) + 20) + 8,
      _RowKind.space => 36,
    };
  }

  double _height(int index) => index < _center
      ? _up.extent(_center - index - 1)
      : _forward.extent(index - _center);

  double _start(int index) => index < _center
      ? -_up.start(_center - index)
      : _forward.start(index - _center);

  int _indexAt(double offset) => offset < 0 && _center != 0
      ? _center - 1 - _up.indexAt(-offset)
      : _center + _forward.indexAt(offset);

  ReadingAnchor _anchorAt(double offset, {double? focusX}) {
    final index = _indexAt(offset);
    final row = _rows[index];
    if (row.kind != _RowKind.paragraph) {
      return ReadingAnchor(eventId: row.eventId, paragraph: -1, offset: 0);
    }
    final inset = row.part == 0 ? 11 : 0;
    final y = offset - _start(index) - inset;
    final painter = _painterFor(index, row);
    final position = painter.getPositionForOffset(Offset(focusX ?? 0, y));
    final top = painter.getOffsetForCaret(position, Rect.zero).dy;
    final fraction = ((y - top) / painter.preferredLineHeight).clamp(0.0, .99);
    return ReadingAnchor(
      eventId: row.eventId,
      paragraph: row.paragraph,
      offset: row.textStart + position.offset + fraction,
    );
  }

  (int, double) _locationOf(ReadingAnchor anchor) {
    final (index, offset) = _rows.anchorRow(anchor, widget.run.head.id);
    final row = _rows[index];
    if (row.kind != _RowKind.paragraph) return (index, 0);
    final character = offset.floor();
    final painter = _layout(row.text, widget.settings.prose);
    final position = TextPosition(offset: character.clamp(0, row.text.length));
    final textY =
        painter.getOffsetForCaret(position, Rect.zero).dy +
        (offset - character) * painter.preferredLineHeight;
    painter.dispose();
    return (index, textY + (row.part == 0 ? 11 : 0));
  }

  void _scrolled() {
    if (!_scroll.hasClients || _pending != null || _width == 0) return;
    widget.anchorChanged(_anchorAt(_scroll.offset));
  }

  double _distance() =>
      (_pointers.values.first - _pointers.values.last).distance;

  void _openNameAt(Offset point) {
    _held = true;
    if (_pointers.length != 1 || _moved || !_scroll.hasClients) return;
    final offset = _scroll.offset + point.dy;
    if (offset < _scroll.position.minScrollExtent) return;
    final index = _indexAt(offset);
    final row = _rows[index];
    if (row.kind != _RowKind.paragraph) return;
    final x = point.dx - (context.size!.width - _width) / 2;
    final y = offset - _start(index) - (row.part == 0 ? 11 : 0);
    final local = Offset(x, y);
    final glyph = _painterFor(index, row).getClosestGlyphForOffset(local);
    if (glyph == null || !glyph.graphemeClusterLayoutBounds.contains(local)) {
      return;
    }
    final card = widget.run.cardAt(
      row.source ?? row.text,
      row.textStart + glyph.graphemeClusterCodeUnitRange.start,
      throughEventId: row.eventId,
      paragraph: row.paragraph,
    );
    if (card != null) widget.openCard?.call(card);
  }

  void _down(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 1) {
      _initialPoint = event.localPosition;
      _moved = false;
      _pinched = false;
      _held = false;
      if (widget.openCard != null && widget.run.book.cards.isNotEmpty) {
        _namePress = Timer(
          kLongPressTimeout,
          () => _openNameAt(event.localPosition),
        );
      }
    } else if (_pointers.length == 2 && _scroll.hasClients) {
      _namePress?.cancel();
      _pinched = true;
      _hold = _scroll.position.hold(() => _hold = null);
      _initialDistance = math.max(1, _distance());
      _initialSize = widget.settings.size;
      _pinchFocus = (_pointers.values.first.dy + _pointers.values.last.dy) / 2;
      final midpoint =
          (_pointers.values.first.dx + _pointers.values.last.dx) / 2;
      final columnStart = (context.size!.width - _width) / 2;
      _pinchAnchor = _anchorAt(
        _scroll.offset + _pinchFocus,
        focusX: midpoint - columnStart,
      );
      setState(() {});
    }
  }

  void _move(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if ((event.localPosition - (_initialPoint ?? event.localPosition))
            .distance >
        kTouchSlop / 2) {
      _namePress?.cancel();
      _moved = true;
    }
    if (_pointers.length == 2 && _initialDistance > 0) {
      final value = (_initialSize * _distance() / _initialDistance).clamp(
        14.0,
        34.0,
      );
      if ((value - widget.settings.size).abs() >= .5) widget.changeFont(value);
    }
  }

  void _end(PointerEvent event, {bool cancel = false}) {
    _namePress?.cancel();
    _pointers.remove(event.pointer);
    if (_pointers.isNotEmpty) return;
    if (_pinched) {
      _hold?.cancel();
      _hold = null;
      _initialDistance = 0;
      setState(() {});
    } else if (!_moved && !_held && !cancel && _scroll.hasClients) {
      final offset = _scroll.offset + event.localPosition.dy;
      final index = _indexAt(offset);
      final localY = offset - _start(index);
      final inColumn =
          (event.localPosition.dx - context.size!.width / 2).abs() <=
          _width / 2;
      final row = _rows[index];
      if (inColumn &&
          localY < _height(index) - 8 &&
          row.kind == _RowKind.button) {
        row.press?.call();
      } else {
        widget.togglePanels();
      }
    }
  }

  Widget _row(int index) {
    final row = _rows[index];
    Widget text(String value, TextStyle style) =>
        Text(value, style: style.copyWith(inherit: false));
    final child = switch (row.kind) {
      _RowKind.heading => Container(
        padding: const EdgeInsets.symmetric(vertical: 18),
        decoration: index == 0
            ? null
            : const BoxDecoration(
                border: Border(top: BorderSide(color: line)),
              ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (row.caption.isNotEmpty) ...[
              text(row.caption.toUpperCase(), _captionStyle),
              const SizedBox(height: 10),
            ],
            text(row.text, _titleStyle),
          ],
        ),
      ),
      _RowKind.paragraph => Padding(
        padding: EdgeInsets.only(top: row.part == 0 ? 11 : 0),
        child: text(row.text, widget.settings.prose),
      ),
      _RowKind.decision => Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: text(row.text, _decisionStyle),
      ),
      _RowKind.button => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Semantics(
          button: true,
          enabled: row.press != null,
          onTap: row.press,
          child: FocusableActionDetector(
            enabled: row.press != null,
            shortcuts: const {},
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  row.press?.call();
                  return null;
                },
              ),
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: row.press == null ? panel : const Color(0xff263454),
                border: Border.all(color: line),
                borderRadius: BorderRadius.circular(12),
              ),
              child: text(
                row.text,
                row.press == null
                    ? _buttonStyle.copyWith(color: muted)
                    : _buttonStyle,
              ),
            ),
          ),
        ),
      ),
      _RowKind.space => const SizedBox(),
    };
    return Center(
      child: SizedBox(width: _width, height: _height(index), child: child),
    );
  }

  Widget _sliver(_RowOffsets offsets, {required bool reverse, Key? key}) {
    final center = _center;
    int rowIndex(int index) => reverse ? center - index - 1 : center + index;
    return _ReaderSliver(
      key: key,
      delegate: SliverChildBuilderDelegate(
        (context, index) => _row(rowIndex(index)),
        childCount: offsets.length,
        addAutomaticKeepAlives: false,
        semanticIndexCallback: (_, index) => rowIndex(index),
      ),
      itemExtentBuilder: (index, _) =>
          index < offsets.length ? _height(rowIndex(index)) : null,
      startOf: offsets.start,
      indexAt: offsets.indexAt,
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final prose = widget.settings.prose;
      final width = math.max(
        1.0,
        math.min(
          constraints.maxWidth - 2 * widget.settings.margin,
          widget.settings.size * 34,
        ),
      );
      _locale = Localizations.maybeLocaleOf(context);
      _scaler = MediaQuery.textScalerOf(context);
      if (_width != width || _lastProse != prose || _lastScaler != _scaler) {
        if (_width != 0 && _scroll.hasClients) {
          if (_pending == null) {
            _pending = _pinchAnchor ?? _anchorAt(_scroll.offset);
            _restoreFocus = _pinchAnchor == null ? 0 : _pinchFocus;
          }
        }
        _width = width;
        _lastProse = prose;
        _lastScaler = _scaler;
      }
      if (_pending case final anchor?) _restore(anchor);
      if (_pointers.isEmpty) _pinchAnchor = null;
      return ColoredBox(
        key: const Key('reading-text'),
        color: widget.settings.paper,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: (event) => _end(event),
          onPointerCancel: (event) => _end(event, cancel: true),
          child: CustomScrollView(
            key: ValueKey(_layoutId),
            primary: false,
            controller: _scroll,
            center: _centerKey,
            physics: _pinched ? const NeverScrollableScrollPhysics() : null,
            semanticChildCount: _rows.length,
            slivers: [
              if (_center != 0) _sliver(_up, reverse: true),
              _sliver(_forward, reverse: false, key: _centerKey),
            ],
          ),
        ),
      );
    },
  );
}

// Keep cumulative extents in either direction from the restored row. Opening a
// saved position and relayout during zoom never have to measure earlier text.
class _RowOffsets {
  _RowOffsets(this.length, this.height);

  final int length;
  final double Function(int) height;
  final _prefix = <double>[0];

  double start(int index) {
    while (_prefix.length <= index) {
      _prefix.add(_prefix.last + height(_prefix.length - 1));
    }
    return _prefix[index];
  }

  double extent(int index) => start(index + 1) - start(index);

  int indexAt(double offset) {
    while (_prefix.last <= offset && _prefix.length <= length) {
      _prefix.add(_prefix.last + height(_prefix.length - 1));
    }
    var low = 0;
    var high = _prefix.length - 1;
    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;
      if (_prefix[mid] <= offset) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }
}

// Flutter's variable-extent list sums all preceding rows for each layout
// lookup. The reader's shared prefix offsets avoid rescanning the history.
class _ReaderSliver extends SliverVariedExtentList {
  const _ReaderSliver({
    super.key,
    required super.delegate,
    required super.itemExtentBuilder,
    required this.startOf,
    required this.indexAt,
  });

  final double Function(int) startOf;
  final int Function(double) indexAt;

  @override
  RenderSliverVariedExtentList createRenderObject(BuildContext context) =>
      _RenderReaderSliver(
        childManager: context as SliverMultiBoxAdaptorElement,
        itemExtentBuilder: itemExtentBuilder,
        startOf: startOf,
        indexAt: indexAt,
      );
}

class _RenderReaderSliver extends RenderSliverVariedExtentList {
  _RenderReaderSliver({
    required super.childManager,
    required super.itemExtentBuilder,
    required this.startOf,
    required this.indexAt,
  });

  final double Function(int) startOf;
  final int Function(double) indexAt;

  @override
  double indexToLayoutOffset(double itemExtent, int index) => startOf(index);

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      indexAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      indexAt(scrollOffset);

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => startOf(childManager.childCount);
}
