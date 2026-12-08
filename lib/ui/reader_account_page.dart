import 'package:flutter/material.dart';

import '../ecosystem/reader_pulse_history.dart';
import 'styles.dart';

class ReaderAccountPage extends StatefulWidget {
  const ReaderAccountPage({
    super.key,
    required this.userId,
    required this.email,
    required this.online,
    required this.loadTotals,
    required this.signOut,
    this.synchronization,
  });

  final String userId;
  final String? email;
  final bool online;
  final Future<ReaderPulseTotals> Function() loadTotals;
  final Future<void> Function() signOut;
  final Widget? synchronization;

  @override
  State<ReaderAccountPage> createState() => _ReaderAccountPageState();
}

class _ReaderAccountPageState extends State<ReaderAccountPage> {
  Future<ReaderPulseTotals>? _totals;
  bool _signingOut = false;

  @override
  void initState() {
    super.initState();
    _requestTotals();
  }

  @override
  void didUpdateWidget(ReaderAccountPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.userId != oldWidget.userId ||
        widget.online != oldWidget.online) {
      _requestTotals();
    }
  }

  void _requestTotals() {
    _totals = widget.online ? Future.sync(widget.loadTotals) : null;
  }

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      await widget.signOut();
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  String _duration(int seconds) {
    if (seconds < 60) return '$seconds с';
    final hours = seconds ~/ 3600;
    final minutes = seconds ~/ 60 % 60;
    if (hours == 0) return '$minutes мин';
    return minutes == 0 ? '$hours ч' : '$hours ч $minutes мин';
  }

  Widget _statistics() {
    final totals = _totals;
    if (totals == null) {
      return const Text(
        'Статистика доступна после подключения к OxwaldPass.',
        style: TextStyle(color: muted),
      );
    }
    return FutureBuilder<ReaderPulseTotals>(
      key: ObjectKey(totals),
      future: totals,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Align(
            alignment: Alignment.centerLeft,
            child: CircularProgressIndicator(
              semanticsLabel: 'Загружаем статистику Pulse',
            ),
          );
        }
        if (snapshot.hasError) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Не удалось загрузить статистику Pulse'),
              TextButton(
                onPressed: () => setState(_requestTotals),
                child: const Text('Повторить'),
              ),
            ],
          );
        }
        final value = snapshot.requireData;
        if (!value.hasData) {
          return const Text(
            'За этот период данных пока нет.',
            style: TextStyle(color: muted),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Tile(
              'Время чтения',
              _duration(value.readingSeconds),
              icon: Icons.schedule_outlined,
            ),
            Tile(
              'Прочитано страниц',
              '${value.pagesRead}',
              icon: Icons.chrome_reader_mode_outlined,
            ),
            Tile(
              'Книги дочитаны',
              '${value.booksFinished}',
              icon: Icons.auto_stories_outlined,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const PageHeading('Аккаунт'),
      Tile(
        widget.email ?? widget.userId,
        widget.online ? 'OxwaldPass · в сети' : 'OxwaldPass · без сети',
        icon: Icons.account_circle_outlined,
      ),
      if (widget.synchronization case final panel?) panel,
      const SizedBox(height: 24),
      const Text(
        'Статистика Pulse',
        style: TextStyle(fontFamily: 'serif', fontSize: 24),
      ),
      const Text(
        'Последние ${ReaderPulseHistory.days} дней',
        style: TextStyle(color: muted),
      ),
      const SizedBox(height: 12),
      _statistics(),
      const SizedBox(height: 24),
      OutlinedButton.icon(
        onPressed: _signingOut ? null : _signOut,
        icon: const Icon(Icons.logout),
        label: const Text('Выйти из OxwaldPass'),
      ),
    ],
  );
}
