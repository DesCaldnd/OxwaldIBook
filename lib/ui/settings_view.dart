import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/reader_platform.dart';
import 'styles.dart';

class SettingsView extends StatelessWidget {
  const SettingsView({
    super.key,
    required this.settings,
    required this.change,
    required this.back,
    required this.openCheats,
  });

  final ReadingSettings settings;
  final void Function(VoidCallback) change;
  final VoidCallback back;
  final VoidCallback openCheats;

  Widget _slider(
    String name,
    double value,
    double min,
    double max,
    int divisions,
    ValueChanged<double> set,
    String display,
  ) => _field(
    '$name · $display',
    Slider(
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      label: display,
      semanticFormatterCallback: (value) => '$name ${value.toStringAsFixed(2)}',
      onChanged: (value) => change(() => set(value)),
    ),
  );

  Widget _field(String name, Widget child) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: panel,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );

  Widget _select<T>(
    String label,
    T value,
    Map<T, String> values,
    ValueChanged<T> set,
  ) => _field(
    label,
    DropdownButtonFormField<T>(
      key: ValueKey((label, value)),
      initialValue: value,
      isExpanded: true,
      items: values.entries
          .map(
            (entry) =>
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
          )
          .toList(),
      onChanged: (value) {
        if (value != null) change(() => set(value));
      },
    ),
  );

  Future<void> _editColor(
    BuildContext context,
    String name,
    Color current,
    ValueChanged<Color> set,
  ) async {
    final result = await showDialog<Color>(
      context: context,
      builder: (_) => _ColorDialog(name, current),
    );
    if (result != null) change(() => set(result));
  }

  Widget _color(
    BuildContext context,
    String label,
    Color value,
    ValueChanged<Color> set,
  ) => _field(
    label,
    OutlinedButton.icon(
      onPressed: () => _editColor(context, label, value, set),
      icon: Icon(Icons.circle, color: value),
      label: Text(_hex(value)),
    ),
  );

  static const orientationLabels = {
    ReaderOrientation.system: 'Системная',
    ReaderOrientation.portrait: 'Портретная',
    ReaderOrientation.landscape: 'Альбомная',
  };

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      TextButton.icon(
        onPressed: back,
        icon: const Icon(Icons.chevron_left),
        label: const Text('Назад'),
      ),
      const PageHeading('Настройки чтения'),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: settings.paper,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          'Часы над кассой отстали на одиннадцать минут.',
          style: settings.prose,
        ),
      ),
      LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth > 560 ? 2 : 1;
          final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
          return Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final control in [
                _select('Шрифт', settings.face, const {
                  'Книжный': 'Книжный',
                  'Системный': 'Системный',
                  'Моноширинный': 'Моноширинный',
                }, (value) => settings.face = value),
                _slider(
                  'Размер букв',
                  settings.size,
                  14,
                  34,
                  20,
                  (value) => settings.size = value,
                  settings.size.toStringAsFixed(0),
                ),
                _slider(
                  'Межстрочный интервал',
                  settings.leading,
                  1.2,
                  2.2,
                  20,
                  (value) => settings.leading = value,
                  settings.leading.toStringAsFixed(2),
                ),
                _slider(
                  'Поля',
                  settings.margin,
                  4,
                  40,
                  36,
                  (value) => settings.margin = value,
                  settings.margin.toStringAsFixed(0),
                ),
                _select('Тема', settings.palette, {
                  for (final name in readingPalettes.keys) name: name,
                  if (settings.palette == 'Своя') 'Своя': 'Своя',
                }, settings.usePalette),
                _color(
                  context,
                  'Цвет страницы',
                  settings.paper,
                  (value) => settings.paper = value,
                ),
                _color(
                  context,
                  'Цвет текста',
                  settings.text,
                  (value) => settings.text = value,
                ),
                _select('Яркость', settings.brightness == null, const {
                  true: 'Системная',
                  false: 'Ручная',
                }, (system) => settings.brightness = system ? null : .8),
                if (settings.brightness case final brightness?)
                  _slider(
                    'Уровень яркости',
                    brightness,
                    .05,
                    1,
                    95,
                    (value) => settings.brightness = value,
                    '${(brightness * 100).round()}%',
                  ),
                _select(
                  'Ориентация чтения',
                  settings.orientation,
                  orientationLabels,
                  (value) => settings.orientation = value,
                ),
                SwitchListTile(
                  title: const Text('Показывать чит-меню'),
                  value: settings.cheats,
                  onChanged: (value) => change(() => settings.cheats = value),
                  tileColor: panel,
                ),
              ])
                SizedBox(width: width, child: control),
            ],
          );
        },
      ),
      if (settings.cheats) ...[
        const SizedBox(height: 14),
        OutlinedButton(
          onPressed: openCheats,
          child: const Text('Открыть чит-меню'),
        ),
      ],
    ],
  );
}

String _hex(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

class _ColorDialog extends StatefulWidget {
  const _ColorDialog(this.title, this.color);
  final String title;
  final Color color;
  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late final TextEditingController _text;
  late Color _color;
  bool _valid = true;

  @override
  void initState() {
    super.initState();
    _color = widget.color;
    _text = TextEditingController(text: _hex(_color));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set(Color value) => setState(() {
    _color = value;
    _text.text = _hex(value);
    _valid = true;
  });

  @override
  Widget build(BuildContext context) {
    final value = _color.toARGB32();
    final red = (value >> 16) & 255;
    final green = (value >> 8) & 255;
    final blue = value & 255;
    Widget channel(String label, int value, ValueChanged<int> change) => Row(
      children: [
        SizedBox(width: 72, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            min: 0,
            max: 255,
            onChanged: (value) => change(value.round()),
            semanticFormatterCallback: (value) => '$label ${value.round()}',
          ),
        ),
      ],
    );
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: 290,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(height: 32, width: double.infinity, color: _color),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              decoration: InputDecoration(
                labelText: 'Код цвета',
                errorText: _valid ? null : 'Введите шесть цифр или букв A–F',
              ),
              inputFormatters: [LengthLimitingTextInputFormatter(7)],
              onChanged: (value) => setState(() {
                final clean = value.replaceFirst('#', '');
                final parsed = int.tryParse(clean, radix: 16);
                _valid = clean.length == 6 && parsed != null && parsed >= 0;
                if (_valid) _color = Color(0xff000000 | parsed!);
              }),
            ),
            channel(
              'Красный',
              red,
              (value) => _set(Color.fromARGB(255, value, green, blue)),
            ),
            channel(
              'Зелёный',
              green,
              (value) => _set(Color.fromARGB(255, red, value, blue)),
            ),
            channel(
              'Синий',
              blue,
              (value) => _set(Color.fromARGB(255, red, green, value)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _valid ? () => Navigator.pop(context, _color) : null,
          child: const Text('Применить'),
        ),
      ],
    );
  }
}
