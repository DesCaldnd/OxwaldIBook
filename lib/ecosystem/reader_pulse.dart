import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:oxwald_pulse/oxwald_pulse.dart';

import 'reader_identity.dart';

const readingSeconds = 'ibook.reading_sec';
const pagesRead = 'ibook.pages_read';
const booksFinished = 'ibook.books_finished';

typedef ReadingMetric = Future<void> Function(
  String key,
  MetricKind kind,
  double value,
);

/// Measures visible reading time and scene visits without attaching book data.
final class ReaderPulse {
  ReaderPulse(this._record, {Stopwatch? clock}) : _clock = clock ?? Stopwatch();

  final ReadingMetric _record;
  final Stopwatch _clock;
  final _finishedRuns = <String>{};
  Timer? _timer;
  (String, String)? _visiblePage;

  void setReading(bool reading) {
    if (_clock.isRunning == reading) return;
    if (reading) {
      _clock.start();
      _timer = Timer.periodic(
        const Duration(seconds: 30),
        (_) => _recordTime(),
      );
    } else {
      _clock.stop();
      _timer?.cancel();
      _timer = null;
      _recordTime();
    }
  }

  void observePage({
    required String runId,
    required String eventId,
    required bool finished,
  }) {
    if (!_clock.isRunning) return;
    final visible = (runId, eventId);
    if (_visiblePage != visible) {
      _visiblePage = visible;
      unawaited(_recordSafely(pagesRead, MetricKind.METRIC_KIND_COUNT, 1));
    }
    if (finished && _finishedRuns.add(runId)) {
      unawaited(_recordSafely(booksFinished, MetricKind.METRIC_KIND_COUNT, 1));
    }
  }

  void _recordTime() {
    final elapsed = _clock.elapsedMicroseconds;
    _clock.reset();
    if (elapsed > 0) {
      unawaited(
        _recordSafely(
          readingSeconds,
          MetricKind.METRIC_KIND_DURATION_SEC,
          elapsed / Duration.microsecondsPerSecond,
        ),
      );
    }
  }

  Future<void> _recordSafely(String key, MetricKind kind, double value) async {
    try {
      await _record(key, kind, value);
    } on PulseQueueException {
      // Reading remains available if a full or unavailable disk loses a metric.
    } on FileSystemException {
      // A local storage failure must not interrupt reading.
    }
  }

  void dispose() => setReading(false);
}

OxwaldPulseClient openReaderPulse({
  required String deviceId,
  required Directory accountDirectory,
  required ClientChannel channel,
  required bool Function() online,
  required Future<CallOptions> Function() authenticatedOptions,
}) => OxwaldPulseClient(
  appId: readerAppId,
  deviceId: deviceId,
  queueStore: FilePulseQueueStore(
    File.fromUri(accountDirectory.uri.resolve('pulse.jsonl')),
  ),
  policy: FlushPolicy(isNetworkAvailable: online),
  transport: _AuthenticatedPulseTransport(
    PulseIngestServiceClient(channel),
    authenticatedOptions,
  ),
);

final class _AuthenticatedPulseTransport implements PulseTransport {
  _AuthenticatedPulseTransport(this._client, this._authenticatedOptions);

  final PulseIngestServiceClient _client;
  final Future<CallOptions> Function() _authenticatedOptions;

  @override
  Future<IngestBatchResponse> ingestBatch(List<PulseEvent> events) async {
    final options = await _authenticatedOptions();
    return _client.ingestBatch(
      IngestBatchRequest(events: events),
      options: options,
    );
  }
}
