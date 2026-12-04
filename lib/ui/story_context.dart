part of 'app.dart';

const _recapLabel = 'На чём я остановился';

extension _StoryContext on _ShellState {
  Future<void> _showRecap(ReadingRun run) async {
    final positioned = _withPosition(run);
    final recap = positioned.recap();
    final event = positioned.anchor.eventId == positioned.head.id
        ? positioned.head
        : positioned.events[positioned.anchor.eventId];
    final scene = positioned.book.scenes[event?.sceneId];
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(_recapLabel),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(run.name, style: const TextStyle(color: muted)),
              if (scene != null)
                Text(
                  'Место чтения · ${scene.title}',
                  style: const TextStyle(color: gold),
                ),
              const SizedBox(height: 14),
              if (recap.isEmpty)
                const Text('На этом месте краткого пересказа пока нет.'),
              for (final entry in recap)
                Padding(
                  padding: const EdgeInsets.only(bottom: 13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.sceneTitle,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(entry.text),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [_closeStoryDialog(context)],
      ),
    );
  }

  Future<void> _showStoryCard(KnownCard known) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(known.displayName),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Eyebrow(switch (known.card.kind) {
              StoryCardKind.character => 'Персонаж',
              StoryCardKind.place => 'Место',
            }),
            for (final note in known.notes)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(note.text),
              ),
          ],
        ),
      ),
      actions: [_closeStoryDialog(context)],
    ),
  );

  Widget _closeStoryDialog(BuildContext context) => TextButton(
    onPressed: () => Navigator.pop(context),
    child: const Text('Закрыть'),
  );
}
