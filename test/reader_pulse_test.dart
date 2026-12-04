import 'package:flutter_test/flutter_test.dart';
import 'package:oxwald_pulse/oxwald_pulse.dart';
import 'package:oxwaldibook/ecosystem/reader_pulse.dart';

void main() {
  test('counts visible scenes and a single finish per reading run', () {
    final metrics = <(String, MetricKind, double)>[];
    final clock = _Clock();
    final reader = ReaderPulse((key, kind, value) async {
      metrics.add((key, kind, value));
    }, clock: clock);

    reader.observePage(runId: 'run', eventId: 'first', finished: false);
    reader.setReading(true);
    reader.observePage(runId: 'run', eventId: 'first', finished: false);
    reader.observePage(runId: 'run', eventId: 'first', finished: false);
    reader.observePage(runId: 'run', eventId: 'final', finished: true);
    reader.observePage(runId: 'run', eventId: 'final', finished: true);
    clock.time = 7250000;
    reader.setReading(false);
    clock.time = 100000000;
    reader.observePage(runId: 'run', eventId: 'other', finished: false);
    reader.dispose();

    expect(metrics, [
      (pagesRead, MetricKind.METRIC_KIND_COUNT, 1),
      (pagesRead, MetricKind.METRIC_KIND_COUNT, 1),
      (booksFinished, MetricKind.METRIC_KIND_COUNT, 1),
      (readingSeconds, MetricKind.METRIC_KIND_DURATION_SEC, 7.25),
    ]);
  });
}

class _Clock implements Stopwatch {
  int time = 0;
  int _lastReset = 0;
  @override
  bool isRunning = false;
  @override
  int get elapsedMicroseconds => time - _lastReset;
  @override
  void start() {
    _lastReset = time;
    isRunning = true;
  }

  @override
  void stop() => isRunning = false;
  @override
  void reset() => _lastReset = time;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
