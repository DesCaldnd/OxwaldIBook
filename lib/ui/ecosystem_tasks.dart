part of 'app.dart';

extension _EcosystemTasks on _ShellState {
  Widget _updateBanner(ReaderEcosystemTasks tasks) => ListenableBuilder(
    listenable: tasks,
    builder: (context, _) {
      final update = tasks.update;
      if (update == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: OxwaldUpdateBanner(
          version: update.version,
          message: 'Доступна версия ${update.version}',
          actionLabel: 'Обновить',
          onUpdate: () => unawaited(_installReaderUpdate(tasks)),
          onDismiss: tasks.installing ? null : tasks.dismissUpdate,
          isUpdating: tasks.installing,
        ),
      );
    },
  );

  Future<void> _installReaderUpdate(ReaderEcosystemTasks tasks) async {
    try {
      final result = await tasks.installUpdate();
      if (mounted && result == ReaderInstallResult.permissionRequired) {
        _message(
          'Разрешите установку из этого источника и нажмите «Обновить» ещё раз',
        );
      }
    } on Exception {
      if (mounted) _message('Не удалось установить обновление');
    }
  }
}
