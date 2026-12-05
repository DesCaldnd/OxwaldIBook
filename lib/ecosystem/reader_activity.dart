import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';

import '../domain/oxibook.dart';
import 'reader_identity.dart';

typedef ResumeBook = ({String bookId, String revision, String runId});

Uri readerResumeLink(ReadingRun run) => Uri(
  scheme: readerUriScheme,
  host: 'open',
  pathSegments: ['book', run.book.id],
  queryParameters: {'revision': run.book.revision, 'run': run.id},
);

ResumeBook? parseReaderResumeLink(Uri link) {
  if (link.scheme != readerUriScheme ||
      link.authority != 'open' ||
      link.hasFragment ||
      link.pathSegments.length != 2 ||
      link.pathSegments.first != 'book') {
    return null;
  }
  final bookId = link.pathSegments.last;
  final revision = link.queryParametersAll['revision'];
  final run = link.queryParametersAll['run'];
  final identifier = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}$');
  if (!identifier.hasMatch(bookId) ||
      revision?.length != 1 ||
      run?.length != 1 ||
      !identifier.hasMatch(revision!.single) ||
      !identifier.hasMatch(run!.single)) {
    return null;
  }
  return (bookId: bookId, revision: revision.single, runId: run.single);
}

ActivityCard readingActivityCard(
  ReadingRun run,
  ReadingAnchor anchor,
  String deviceId,
) {
  final event = anchor.eventId == run.head.id
      ? run.head
      : run.events[anchor.eventId];
  final scene = run.book.scenes[event?.sceneId ?? run.head.sceneId]!;
  final views = <String>{};
  for (final visited in run.history) {
    views.add(visited.sceneId);
    if (visited.id == anchor.eventId) break;
  }
  final fraction = scene.ending
      ? 1.0
      : (views.length / run.book.scenes.length).clamp(0, .99);
  return ActivityCard(
    appId: readerAppId,
    deviceId: deviceId,
    title: run.book.title,
    subtitle: scene.title,
    progress: fraction.toDouble(),
    deepLink: readerResumeLink(run).toString(),
  );
}

bool matchesHiddenReadingBook(
  ActivityCard card,
  Set<(String, String)> hiddenBooks,
) {
  final uri = Uri.tryParse(card.deepLink);
  final book = uri == null ? null : parseReaderResumeLink(uri);
  return book != null && hiddenBooks.contains((book.bookId, book.revision));
}

final class ReaderActivity {
  ReaderActivity(ClientChannel channel, this._authenticatedOptions)
    : _service = ActivityServiceClient(channel);

  final ActivityServiceClient _service;
  final Future<CallOptions> Function() _authenticatedOptions;
  ActivityCard? _sent;

  Future<void> publish(ActivityCard card) async {
    if (_sent == card) return;
    await _service.upsertActivityCard(
      UpsertActivityCardRequest(card: card),
      options: await _authenticatedOptions(),
    );
    _sent = card;
  }

  Future<void> clearHidden(
    String deviceId,
    Set<(String, String)> hiddenBooks,
  ) async {
    final options = await _authenticatedOptions();
    final active = await _service.listActiveCards(
      ListActiveCardsRequest(appId: readerAppId),
      options: options,
    );
    if (active.cards.any(
      (card) =>
          card.appId == readerAppId &&
          card.deviceId == deviceId &&
          matchesHiddenReadingBook(card, hiddenBooks),
    )) {
      await _service.clearActivityCard(
        ClearActivityCardRequest(appId: readerAppId, cardId: deviceId),
        options: await _authenticatedOptions(),
      );
    }
    final sent = _sent;
    if (sent != null && matchesHiddenReadingBook(sent, hiddenBooks))
      _sent = null;
  }
}
