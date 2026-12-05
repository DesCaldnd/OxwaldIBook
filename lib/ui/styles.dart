import 'package:flutter/material.dart';
import 'package:oxwald_design/oxwald_design.dart';

import '../platform/reader_platform.dart';

const base = Color(0xff101320);
const panel = Color(0xff1b2133);
const line = Color(0xff333b53);
const selected = Color(0xff303f79);
const gold = Color(0xffe7ba87);
const muted = Color(0xffafb6ca);
const ink = Color(0xfff0f0f6);

const readingPalettes = <String, (Color, Color)>{
  'Ночная': (Color(0xff171b28), Color(0xffe6e1db)),
  'Светлая': (Color(0xfffaf7f3), Color(0xff29231e)),
  'Сепия': (Color(0xffeddbc1), Color(0xff412d1f)),
  'Чёрная': (Color(0xff000000), Color(0xffffffff)),
};

ThemeData appTheme() {
  final design = OxwaldTheme.dark(
    accent: OxwaldAccents.ibook,
    colors: OxwaldColors.dark.copyWith(
      bg: base,
      surface1: panel,
      surfaceInset: base,
      sheet: const Color(0xff20283c),
      divider: line,
      outline: line,
      textPrimary: ink,
      textSecondary: muted,
    ),
  );
  // Keep the existing Material defaults for reader controls. Shared ecosystem
  // widgets use the OxwaldDesign palette and component tokens from extensions.
  return ThemeData(
    extensions: design.extensions.values,
    brightness: Brightness.dark,
    colorScheme: const ColorScheme.dark(
      primary: gold,
      onPrimary: Color(0xff211a16),
      surface: panel,
      onSurface: ink,
      secondary: Color(0xffb6bfee),
      outline: line,
    ),
    scaffoldBackgroundColor: base,
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xff20283c),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OxwaldRadius.card),
        side: const BorderSide(color: Color(0xff536183)),
      ),
    ),
    dividerColor: line,
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: ink,
        backgroundColor: panel,
        side: const BorderSide(color: line),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OxwaldRadius.md),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OxwaldRadius.md),
        ),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: base,
      border: OutlineInputBorder(),
    ),
  );
}

/// Keep the reader's existing navigation, with the shared scaffold as its shell.
class ReaderScaffold extends StatelessWidget {
  const ReaderScaffold({super.key, required this.body});

  final Widget body;

  @override
  Widget build(BuildContext context) => OxwaldScaffold(
    destinations: const [],
    selectedIndex: 0,
    onDestinationSelected: (_) {},
    showBgGlow: false,
    body: body,
  );
}

class ReadingSettings {
  double size = 20;
  double leading = 1.65;
  double margin = 8;
  String face = 'Книжный';
  Color paper = readingPalettes['Ночная']!.$1;
  Color text = readingPalettes['Ночная']!.$2;
  double? brightness;
  ReaderOrientation orientation = ReaderOrientation.system;
  bool cheats = false;

  String? get family => switch (face) {
    'Книжный' => 'serif',
    'Моноширинный' => 'monospace',
    _ => null,
  };

  TextStyle get prose => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: leading,
    color: text,
  );

  String get palette {
    for (final entry in readingPalettes.entries) {
      if (entry.value == (paper, text)) return entry.key;
    }
    return 'Своя';
  }

  void usePalette(String name) {
    final colors = readingPalettes[name];
    if (colors != null) {
      paper = colors.$1;
      text = colors.$2;
    }
  }

  Map<String, Object?> toJson() => {
    'size': size,
    'leading': leading,
    'margin': margin,
    'face': face,
    'paper': paper.toARGB32(),
    'text': text.toARGB32(),
    'brightness': brightness,
    'orientation': orientation.name,
    'cheats': cheats,
  };

  factory ReadingSettings.fromJson(Map<String, dynamic> json) {
    double bounded(String key, double fallback, double min, double max) =>
        (json[key] is num ? (json[key] as num).toDouble() : fallback).clamp(
          min,
          max,
        );
    final result = ReadingSettings()
      ..size = bounded('size', 20, 14, 34)
      ..leading = bounded('leading', 1.65, 1.2, 2.2)
      ..margin = bounded('margin', 8, 4, 40)
      ..cheats = json['cheats'] == true;
    if (const ['Книжный', 'Системный', 'Моноширинный'].contains(json['face'])) {
      result.face = json['face'] as String;
    }
    if (json['paper'] is int) result.paper = Color(json['paper'] as int);
    if (json['text'] is int) result.text = Color(json['text'] as int);
    if (json['brightness'] is num)
      result.brightness = bounded('brightness', .8, .05, 1);
    for (final orientation in ReaderOrientation.values) {
      if (orientation.name == json['orientation'])
        result.orientation = orientation;
    }
    return result;
  }

  ReadingSettings();
}

class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Text(
      title,
      style: const TextStyle(fontFamily: 'serif', fontSize: 36, height: 1.08),
    ),
  );
}

class Eyebrow extends StatelessWidget {
  const Eyebrow(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label.toUpperCase(),
    style: const TextStyle(
      color: gold,
      letterSpacing: 1.3,
      fontSize: 11,
      fontWeight: FontWeight.bold,
    ),
  );
}

class Tile extends StatelessWidget {
  const Tile(
    this.title,
    this.subtitle, {
    super.key,
    required this.icon,
    this.onTap,
    this.onLongPress,
    this.action,
  });
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Material(
      color: panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: line),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Container(
          width: 42,
          height: 46,
          decoration: BoxDecoration(
            color: const Color(0xff253454),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xff4a5678)),
          ),
          child: Icon(icon, color: gold, size: 20),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: const TextStyle(color: muted)),
        trailing:
            action ?? (onTap == null ? null : const Icon(Icons.chevron_right)),
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    ),
  );
}
