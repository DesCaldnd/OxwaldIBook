import 'dart:io';

import 'package:oxibook_engine/oxibook.dart';

const _usage = '''OxwaldIBook author tools

  dart run bin/oxibook.dart validate <source-folder>
  dart run bin/oxibook.dart pack <source-folder> <output.oxibook>
  dart run bin/oxibook.dart inspect <book.oxibook>

Source folder: oxibook-manifest.json, oxibook-story.json, optional cover.png.
Use absolute paths for source and output when running from the skill folder.
''';

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    switch (args) {
      case ['validate', final source]:
        _validate(_readSource(source));
      case ['pack', final source, final output]:
        if (!output.endsWith('.oxibook')) {
          throw const FormatException(
            'Имя книги должно оканчиваться на .oxibook',
          );
        }
        final book = _readSource(source);
        if (!_validate(book)) return;
        final bytes = BookCodec.writeBook(book);
        BookCodec.readBook(bytes);
        final file = File(output);
        if (file.existsSync()) {
          throw FormatException('Файл уже существует: ${file.absolute.path}');
        }
        file.writeAsBytesSync(bytes, flush: true);
        stdout.writeln(file.absolute.path);
      case ['inspect', final input]:
        final file = File(input);
        final book = BookCodec.readBook(_read(file, 16 * 1024 * 1024));
        _describe(book);
      default:
        stderr.write(_usage);
        exitCode = 64;
    }
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 2;
  } on FileSystemException catch (error) {
    stderr.writeln(error);
    exitCode = 3;
  }
}

List<int> _read(File file, int limit) {
  if (file.lengthSync() > limit) {
    throw FormatException('Файл слишком большой: ${file.absolute.path}');
  }
  return file.readAsBytesSync();
}

Book _readSource(String source) {
  File file(String name) => File('$source${Platform.pathSeparator}$name');
  final cover = file('cover.png');
  return BookCodec.readSource(
    _read(file('oxibook-manifest.json'), 65536),
    _read(file('oxibook-story.json'), 16 * 1024 * 1024),
    cover: cover.existsSync() ? _read(cover, 4 * 1024 * 1024) : null,
  );
}

bool _validate(Book book) {
  final report = BookValidator.validate(book);
  if (!report.isValid) {
    stderr.writeln(report);
    exitCode = report.status == ValidationStatus.incomplete ? 4 : 2;
    return false;
  }
  _describe(book);
  stdout.writeln(report);
  if (report.unreachableScenes.isNotEmpty) {
    stdout.writeln(
      'Недостижимые сцены: ${report.unreachableScenes.join(', ')}',
    );
  }
  return true;
}

void _describe(Book book) {
  final endings = book.scenes.values.where((scene) => scene.ending).length;
  stdout.writeln(
    '${book.title} — ${book.author} (${book.id} @ ${book.revision})',
  );
  stdout.writeln('Сцен: ${book.scenes.length}. Концовок: $endings.');
}
