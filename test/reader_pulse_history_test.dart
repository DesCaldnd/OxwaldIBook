import 'dart:io';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwaldibook/ecosystem/reader_identity.dart';
import 'package:oxwaldibook/ecosystem/reader_pulse.dart' as metrics;
import 'package:oxwaldibook/ecosystem/reader_pulse_history.dart';

void main() {
  late _PulseQuery service;
  late ReaderPulseHistory history;

  setUp(() async {
    service = _PulseQuery();
    final server = Server.create(services: [service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    addTearDown(server.shutdown);
    final channel = ClientChannel(
      '127.0.0.1',
      port: server.port!,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    addTearDown(channel.shutdown);
    history = ReaderPulseHistory(
      channel,
      () async => CallOptions(metadata: {'authorization': 'Bearer test'}),
      now: () => DateTime.parse('2026-03-01T01:15:00+03:00'),
    );
  });

  test('queries only current-user IBook metrics over 30 UTC dates', () async {
    service.aggregates = [
      _aggregate(metrics.readingSeconds, 63.75),
      _aggregate(metrics.pagesRead, 13),
      _aggregate(metrics.booksFinished, 2),
      _aggregate(metrics.pagesRead, 199, appId: 'other.app'),
      _aggregate('ibook.other', 303),
    ];

    final totals = await history.totals();
    expect(totals.hasData, isTrue);
    expect(totals.readingSeconds, 63);
    expect(totals.pagesRead, 13);
    expect(totals.booksFinished, 2);

    final request = service.request!;
    expect(request.appId, readerAppId);
    expect(request.hasGroupId(), isFalse);
    expect(request.from.toDateTime(), DateTime.utc(2026, 1, 30));
    expect(request.to.toDateTime(), DateTime.utc(2026, 2, 28, 22, 15));
    expect(request.metricKeys, [
      metrics.readingSeconds,
      metrics.pagesRead,
      metrics.booksFinished,
    ]);
    expect(service.authorization, 'Bearer test');
  });

  test(
    'an empty or malformed response cannot display invented totals',
    () async {
      service.aggregates = [
        _aggregate(metrics.readingSeconds, double.infinity),
        _aggregate(metrics.pagesRead, 2.5),
        _aggregate(metrics.booksFinished, -1),
        _aggregate(metrics.booksFinished, 50, appId: 'other.app'),
      ];
      final totals = await history.totals();
      expect(totals.hasData, isFalse);
      expect(totals.readingSeconds, 0);
      expect(totals.pagesRead, 0);
      expect(totals.booksFinished, 0);
    },
  );

  test(
    'transport failure is distinguishable from a successful empty result',
    () async {
      expect((await history.totals()).hasData, isFalse);
      service.offline = true;
      await expectLater(
        history.totals(),
        throwsA(
          isA<GrpcError>().having(
            (error) => error.code,
            'code',
            StatusCode.unavailable,
          ),
        ),
      );
    },
  );
}

MetricAggregate _aggregate(
  String key,
  double sum, {
  String appId = readerAppId,
}) => MetricAggregate(appId: appId, metricKey: key, sum: sum, count: Int64(9));

class _PulseQuery extends PulseQueryServiceBase {
  List<MetricAggregate> aggregates = [];
  QuerySummaryRequest? request;
  String? authorization;
  bool offline = false;

  @override
  Future<QuerySummaryResponse> querySummary(
    ServiceCall call,
    QuerySummaryRequest request,
  ) async {
    this.request = request;
    authorization = call.clientMetadata?['authorization'];
    if (offline) throw GrpcError.unavailable();
    return QuerySummaryResponse(aggregates: aggregates);
  }

  @override
  Future<QueryTimeSeriesResponse> queryTimeSeries(
    ServiceCall call,
    QueryTimeSeriesRequest request,
  ) => throw UnimplementedError();

  @override
  Future<QueryAppBreakdownResponse> queryAppBreakdown(
    ServiceCall call,
    QueryAppBreakdownRequest request,
  ) => throw UnimplementedError();

  @override
  Future<QueryWrappedResponse> queryWrapped(
    ServiceCall call,
    QueryWrappedRequest request,
  ) => throw UnimplementedError();

  @override
  Future<GetStorageUsageResponse> getStorageUsage(
    ServiceCall call,
    GetStorageUsageRequest request,
  ) => throw UnimplementedError();
}
