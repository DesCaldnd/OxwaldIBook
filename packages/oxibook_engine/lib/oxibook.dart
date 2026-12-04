library;

import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';

part 'book.dart';
part 'knowledge.dart';
part 'expression.dart';
part 'reading.dart';
part 'codec.dart';
part 'validation.dart';

typedef Json = Map<String, dynamic>;
typedef World = Map<String, Object>;

Never _invalid(String reason) => throw FormatException(reason);

Json _object(Object? value) =>
    value is Json ? value : _invalid('Ожидался объект JSON');
List<dynamic> _list(Object? value) =>
    value is List ? value : _invalid('Ожидался массив JSON');
String _string(Object? value, [int max = 512]) =>
    value is String && value.trim().isNotEmpty && value.length <= max
    ? value
    : _invalid('Ожидался непустой текст до $max символов');
String _id(Object? value) {
  final id = _string(value, 96);
  if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$').hasMatch(id)) {
    _invalid('Недопустимый идентификатор: $id');
  }
  return id;
}

int _integer(Object? value) =>
    value is int ? value : _invalid('Ожидалось целое число');
bool _boolean(Object? value) =>
    value is bool ? value : _invalid('Ожидалось логическое значение');
String? _optional(Object? value) => value == null ? null : _string(value);
T _enum<T extends Enum>(List<T> values, Object? value) => values.firstWhere(
  (item) => item.name == value,
  orElse: () => _invalid('Недопустимое значение: $value'),
);
List<dynamic> _limitedList(Object? value, int limit) {
  final items = _list(value);
  if (items.length > limit)
    _invalid('Слишком много элементов (максимум $limit)');
  return items;
}

List<T> _items<T>(Object? value, T Function(Json) convert, int limit) =>
    List.unmodifiable(
      _limitedList(value, limit).map((item) => convert(_object(item))),
    );

Map<String, T> _index<T>(Iterable<T> values, String Function(T) key) {
  final indexed = <String, T>{};
  for (final value in values) {
    final id = key(value);
    if (indexed.containsKey(id)) _invalid('Повторяющийся идентификатор: $id');
    indexed[id] = value;
  }
  return Map.unmodifiable(indexed);
}
