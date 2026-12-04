part of 'oxibook.dart';

/// A parsed expression whose names and operand types were checked on load.
final class Condition {
  final String source;
  final bool Function(World) _matches;

  Condition._(this.source, this._matches);

  bool matches(World state) => _matches(state);

  static Condition? _read(Object? value, Map<String, Variable> variables) {
    if (value == null) return null;
    final source = _string(value);
    final parser = _Expression(source, variables);
    final expr = parser.or();
    if (parser.peek.isNotEmpty || expr.type != bool) {
      _invalid('Условие должно давать логическое значение: $source');
    }
    return Condition._(source, (state) => expr.read(state) as bool);
  }
}

typedef _Operand = ({Type type, Object Function(World) read});

final class _Expression {
  final String source;
  final Map<String, Variable> variables;
  final List<String> tokens = [];
  int index = 0;

  _Expression(this.source, this.variables) {
    final token = RegExp(
      r'\s+|"(?:[^"\\\r\n]|\\.)*"|-?\d+|[A-Za-z_][A-Za-z_0-9.\-]*|==|!=|<=|>=|[()<>]',
    );
    var position = 0;
    while (position < source.length) {
      final match = token.matchAsPrefix(source, position);
      if (match == null) _invalid('Неизвестный символ в условии: $source');
      final value = match[0]!;
      if (value.trim().isNotEmpty) tokens.add(value);
      position = match.end;
    }
    if (tokens.length > 100) _invalid('Слишком сложное условие: $source');
  }

  String get peek => index == tokens.length ? '' : tokens[index];
  String advance() => peek.isEmpty
      ? _invalid('Неожиданный конец условия: $source')
      : tokens[index++];

  bool take(String token) {
    if (peek != token) return false;
    index++;
    return true;
  }

  _Operand or() {
    var result = and();
    while (take('or')) {
      final left = _bool(result);
      final right = _bool(and());
      result = (type: bool, read: (state) => left(state) || right(state));
    }
    return result;
  }

  _Operand and() {
    var result = unary();
    while (take('and')) {
      final left = _bool(result);
      final right = _bool(unary());
      result = (type: bool, read: (state) => left(state) && right(state));
    }
    return result;
  }

  _Operand unary() {
    if (take('not')) {
      final operand = _bool(unary());
      return (type: bool, read: (state) => !operand(state));
    }
    final left = atom();
    if (!const ['==', '!=', '<', '>', '<=', '>='].contains(peek)) return left;
    final op = advance();
    final right = atom();
    if (left.type != right.type ||
        (op != '==' && op != '!=' && left.type != int)) {
      _invalid('Несовместимые операнды в условии: $source');
    }
    return (
      type: bool,
      read: (state) {
        final a = left.read(state);
        final b = right.read(state);
        return switch (op) {
          '==' => a == b,
          '!=' => a != b,
          '<' => (a as int) < (b as int),
          '>' => (a as int) > (b as int),
          '<=' => (a as int) <= (b as int),
          _ => (a as int) >= (b as int),
        };
      },
    );
  }

  _Operand atom() {
    final token = advance();
    if (token == '(') {
      final nested = or();
      if (!take(')')) _invalid('Пропущена закрывающая скобка: $source');
      return nested;
    }
    final variable = variables[token];
    if (variable != null) {
      return (
        type: variable.initial.runtimeType,
        read: (state) => state[token]!,
      );
    }
    final Object? literal = switch (token) {
      'true' => true,
      'false' => false,
      _ when token.startsWith('"') => jsonDecode(token),
      _ => int.tryParse(token),
    };
    if (literal == null) _invalid('Неизвестная переменная: $token');
    return (type: literal.runtimeType, read: (_) => literal);
  }

  bool Function(World) _bool(_Operand operand) {
    if (operand.type != bool)
      _invalid('Ожидалось логическое значение: $source');
    return (state) => operand.read(state) as bool;
  }
}
