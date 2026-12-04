import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:grpc/grpc.dart';
import 'package:oxwald_proto/oxwald_proto.dart';
import 'package:oxwald_pulse/oxwald_pulse.dart' show OxwaldPulseClient;

import '../domain/oxibook.dart';
import 'reader_account.dart';
import 'reader_activity.dart';
import 'reader_pulse.dart';
import 'reader_update.dart';

final class ReaderEcosystemTasks extends ChangeNotifier {
  ReaderEcosystemTasks(this._account) {
    _account.addListener(_accountChanged);
    _accountChanged();
  }

  final ReaderAccount _account;
  (String, String)? _identity;
  ReaderPulse? _pulse;
  OxwaldPulseClient? _pulseClient;
  ReaderActivity? _activity;
  ReaderUpdates? _updates;
  ActivityCard? _pendingActivity;
  Set<(String, String)> _hiddenBooks = const {};
  bool _needsActivityCleanup = false;
  (ReadingRun, ReadingAnchor)? _visible;
  Timer? _activityTimer;
  DateTime? _lastChecked;
  bool _sendingActivity = false;
  bool _reading = false;
  bool _checking = false;
  bool _disposed = false;
  bool _installing = false;
  AppRelease? _update;

  AppRelease? get update => _update;
  bool get installing => _installing;

  void _accountChanged() {
    final userId = _account.userId;
    final deviceId = _account.deviceId;
    final identity =
        _account.isAuthenticated && userId != null && deviceId != null
        ? (userId, deviceId)
        : null;
    if (_identity != identity) {
      _identity = identity;
      _releaseSession();
      if (identity != null) unawaited(_openSession(identity));
      notifyListeners();
    }
    if (_account.isOnline && identity != null) {
      _queueActivity();
      unawaited(checkForUpdate());
    }
  }

  Future<void> _openSession((String, String) identity) async {
    Future<CallOptions> authorize() async {
      if (_identity != identity) throw GrpcError.unauthenticated();
      final options = await _account.authenticatedOptions();
      if (_identity != identity) throw GrpcError.unauthenticated();
      return options;
    }

    _activity = ReaderActivity(_account.channel, authorize);
    _updates = ReaderUpdates(_account.channel, authorize);
    unawaited(checkForUpdate());
    try {
      final directory = await _account.accountDirectory();
      if (_identity != identity) return;
      final pulse = openReaderPulse(
        deviceId: identity.$2,
        accountDirectory: directory,
        channel: _account.channel,
        online: () => _identity == identity && _account.isOnline,
        authenticatedOptions: authorize,
      );
      _pulseClient = pulse;
      _pulse = ReaderPulse((key, kind, value) async {
        await pulse.record(metricKey: key, kind: kind, numValue: value);
      })..setReading(_reading);
      final visible = _visible;
      if (visible != null) observeRun(visible.$1, visible.$2);
    } on FileSystemException {
      // Local storage problems must not interfere with loading or reading a book.
    } on MissingPluginException {
      // Telemetry is optional on platforms without application storage.
    }
  }

  void setReading(bool reading) {
    _reading = reading;
    _pulse?.setReading(reading);
    if (!reading) {
      unawaited(_sendActivity());
    }
  }

  void setHiddenBooks(Set<(String, String)> books) {
    if (setEquals(_hiddenBooks, books)) return;
    _hiddenBooks = Set.unmodifiable(books);
    _needsActivityCleanup = books.isNotEmpty;
    final pending = _pendingActivity;
    if (pending != null && matchesHiddenReadingBook(pending, books)) {
      _pendingActivity = null;
    }
    final visible = _visible?.$1.book;
    if (visible != null && books.contains((visible.id, visible.revision))) {
      _visible = null;
    }
    _queueActivity();
  }

  void observeRun(
    ReadingRun run,
    ReadingAnchor anchor, {
    bool shareActivity = true,
  }) {
    if (!_reading) return;
    final event = anchor.eventId == run.head.id
        ? run.head
        : run.events[anchor.eventId];
    if (event == null) return;
    final finished =
        run.book.scenes[event.sceneId]!.ending &&
        anchor.paragraph >= run.visibleParagraphs(event).length - 1;
    _pulse?.observePage(runId: run.id, eventId: event.id, finished: finished);
    if (!shareActivity) return;
    final previous = _visible;
    _visible = (run, anchor);
    final identity = _identity;
    if (identity == null ||
        (previous?.$1.id == run.id && previous?.$2.eventId == anchor.eventId)) {
      return;
    }
    _pendingActivity = readingActivityCard(run, anchor, identity.$2);
    _queueActivity();
  }

  void _queueActivity({Duration delay = const Duration(seconds: 2)}) {
    if (_disposed ||
        _activity == null ||
        (_pendingActivity == null && !_needsActivityCleanup) ||
        _activityTimer?.isActive == true ||
        !_account.isOnline)
      return;
    _activityTimer = Timer(delay, () => unawaited(_sendActivity()));
  }

  Future<void> _sendActivity() async {
    final card = _pendingActivity;
    final service = _activity;
    final identity = _identity;
    final cleanup = _needsActivityCleanup;
    final hiddenBooks = _hiddenBooks;
    if ((card == null && !cleanup) ||
        service == null ||
        identity == null ||
        !_account.isOnline ||
        _sendingActivity)
      return;
    _sendingActivity = true;
    var succeeded = false;
    try {
      if (cleanup) {
        await service.clearHidden(identity.$2, hiddenBooks);
        if (identical(_activity, service) &&
            identical(_hiddenBooks, hiddenBooks)) {
          _needsActivityCleanup = false;
        }
      }
      if (card != null &&
          identical(_activity, service) &&
          identical(_pendingActivity, card)) {
        await service.publish(card);
        if (identical(_pendingActivity, card)) _pendingActivity = null;
      }
      succeeded = true;
    } on Exception {
      // A newer position, the next reading session, or reconnect will retry.
    } finally {
      _sendingActivity = false;
      _queueActivity(
        delay: succeeded
            ? const Duration(seconds: 2)
            : const Duration(seconds: 30),
      );
    }
  }

  Future<void> checkForUpdate() async {
    final service = _updates;
    final lastChecked = _lastChecked;
    if (service == null ||
        !service.available ||
        !_account.isOnline ||
        _checking ||
        (lastChecked != null &&
            DateTime.now().difference(lastChecked) <
                const Duration(hours: 2))) {
      return;
    }
    _checking = true;
    try {
      final available = await service.check();
      if (identical(service, _updates)) {
        _lastChecked = DateTime.now();
        _update = available;
        notifyListeners();
      }
    } on Exception {
      // A temporary update-service outage does not block the reader.
    } finally {
      _checking = false;
    }
  }

  Future<ReaderInstallResult?> installUpdate() async {
    final update = _update;
    final service = _updates;
    if (update == null || service == null || _installing) return null;
    _installing = true;
    notifyListeners();
    try {
      return await service.install(update);
    } finally {
      _installing = false;
      if (!_disposed) notifyListeners();
    }
  }

  void dismissUpdate() {
    _update = null;
    notifyListeners();
  }

  void _releaseSession() {
    _activityTimer?.cancel();
    _activityTimer = null;
    _activity = null;
    _updates = null;
    _update = null;
    _lastChecked = null;
    _pendingActivity = null;
    _needsActivityCleanup = _hiddenBooks.isNotEmpty;
    _visible = null;
    _pulse?.dispose();
    _pulse = null;
    unawaited(_pulseClient?.dispose());
    _pulseClient = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _account.removeListener(_accountChanged);
    _identity = null;
    _releaseSession();
    super.dispose();
  }
}
