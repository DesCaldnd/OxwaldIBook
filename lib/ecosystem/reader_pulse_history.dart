import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';

import 'reader_identity.dart';
import 'reader_pulse.dart' as metrics;

final class ReaderPulseTotals {
  const ReaderPulseTotals({
    required this.readingSeconds,
    required this.pagesRead,
    required this.booksFinished,
    required this.hasData,
  });

  final int readingSeconds;
  final int pagesRead;
  final int booksFinished;
  final bool hasData;
}

/// Reads only the signed-in user's OxwaldIBook totals. Results live in memory.
final class ReaderPulseHistory {
  ReaderPulseHistory(
    ClientChannel channel,
    this._authorize, {
    DateTime Function()? now,
  }) : _service = PulseQueryServiceClient(channel),
       _now = now ?? DateTime.now;

  static const days = 30;
  static const _largestExactDoubleInteger = 9007199254740991;
  static const _metricKeys = [
    metrics.readingSeconds,
    metrics.pagesRead,
    metrics.booksFinished,
  ];

  final PulseQueryServiceClient _service;
  final Future<CallOptions> Function() _authorize;
  final DateTime Function() _now;

  Future<ReaderPulseTotals> totals() async {
    final today = _now().toUtc();
    final startOfToday = DateTime.utc(today.year, today.month, today.day);
    final from = startOfToday.subtract(const Duration(days: days - 1));
    final options = await _authorize();
    final response = await _service.querySummary(
      QuerySummaryRequest(
        appId: readerAppId,
        from: Timestamp.fromDateTime(from),
        to: Timestamp.fromDateTime(today),
        metricKeys: _metricKeys,
      ),
      options: options.mergedWith(
        CallOptions(timeout: const Duration(seconds: 15)),
      ),
    );

    final values = <String, int>{};
    for (final total in response.aggregates) {
      if (total.appId != readerAppId ||
          !_metricKeys.contains(total.metricKey) ||
          !total.sum.isFinite ||
          total.sum < 0 ||
          total.sum > _largestExactDoubleInteger ||
          (total.metricKey != metrics.readingSeconds &&
              total.sum != total.sum.truncateToDouble())) {
        continue;
      }
      values.putIfAbsent(total.metricKey, total.sum.toInt);
    }
    return ReaderPulseTotals(
      readingSeconds: values[metrics.readingSeconds] ?? 0,
      pagesRead: values[metrics.pagesRead] ?? 0,
      booksFinished: values[metrics.booksFinished] ?? 0,
      hasData: values.isNotEmpty,
    );
  }
}
