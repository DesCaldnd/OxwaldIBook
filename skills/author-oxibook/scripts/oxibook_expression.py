"""Parse the v1 condition/effect DSL without evaluating executable code."""

import json
import operator
import re


class FormatError(ValueError):
    pass


def text(value, limit=512):
    if not isinstance(value, str) or not value.strip():
        raise FormatError(f"Ожидался непустой текст до {limit} символов")
    try:
        length = len(value.encode("utf-16-le")) // 2
    except UnicodeEncodeError as error:
        raise FormatError("Повреждённый текст Unicode") from error
    if length > limit:
        raise FormatError(f"Ожидался непустой текст до {limit} символов")
    return value


def _reject_json_constant(value):
    raise FormatError(f"Недопустимое значение JSON: {value}")


def decode_json(source):
    return json.loads(source, parse_constant=_reject_json_constant)


_TOKEN = re.compile(r'\s+|"(?:[^"\\\r\n]|\\[^\r\n])*"|-?[0-9]+|[A-Za-z_][A-Za-z_0-9.\-]*|==|!=|<=|>=|[()<>]')
_COMPARISONS = {
    "==": operator.eq, "!=": operator.ne, "<": operator.lt,
    "<=": operator.le, ">": operator.gt, ">=": operator.ge,
}
_EFFECT = re.compile(r"(set|add)\s+([A-Za-z_][A-Za-z0-9_.-]*)\s+(?:=\s+)?([^\r\n]+)")


def always(_):
    return True


class _Expression:
    def __init__(self, source, variables):
        self.source = source
        self.variables = variables
        self.tokens = []
        self.position = 0
        offset = 0
        while offset < len(source):
            match = _TOKEN.match(source, offset)
            if match is None:
                self.fail("Неизвестный символ")
            token = match[0]
            if token.strip():
                self.tokens.append(token)
            if len(self.tokens) > 100:
                self.fail("Слишком сложное условие")
            offset = match.end()

    def fail(self, reason):
        raise FormatError(f"{reason}: {self.source}")

    def peek(self):
        return self.tokens[self.position] if self.position < len(self.tokens) else ""

    def take(self, value):
        if self.peek() != value:
            return False
        self.position += 1
        return True

    def advance(self):
        token = self.peek()
        if not token:
            self.fail("Неожиданный конец условия")
        self.position += 1
        return token

    def boolean(self, operand):
        kind, evaluate = operand
        if kind is not bool:
            self.fail("Ожидалось логическое значение")
        return evaluate

    def parse_or(self):
        result = self.parse_and()
        while self.take("or"):
            left = self.boolean(result)
            right = self.boolean(self.parse_and())
            result = bool, lambda state, left=left, right=right: left(state) or right(state)
        return result

    def parse_and(self):
        result = self.unary()
        while self.take("and"):
            left = self.boolean(result)
            right = self.boolean(self.unary())
            result = bool, lambda state, left=left, right=right: left(state) and right(state)
        return result

    def unary(self):
        if self.take("not"):
            evaluate = self.boolean(self.unary())
            return bool, lambda state: not evaluate(state)
        left_kind, left = self.atom()
        if self.peek() not in _COMPARISONS:
            return left_kind, left
        name = self.advance()
        right_kind, right = self.atom()
        if left_kind != right_kind or (name not in {"==", "!="} and left_kind is not int):
            self.fail("Несовместимые операнды в условии")
        compare = _COMPARISONS[name]
        return bool, lambda state: compare(left(state), right(state))

    def atom(self):
        token = self.advance()
        if token == "(":
            nested = self.parse_or()
            if not self.take(")"):
                self.fail("Пропущена закрывающая скобка")
            return nested
        if token in self.variables:
            return type(self.variables[token].initial), operator.itemgetter(token)
        if token in {"true", "false"}:
            literal = token == "true"
        elif token.startswith('"'):
            literal = decode_json(token)
        elif re.fullmatch(r"-?[0-9]+", token):
            literal = int(token)
            if not -(2**63) <= literal < 2**63:
                self.fail("Целое число вне диапазона")
        else:
            self.fail(f"Неизвестная переменная {token}")
        return type(literal), lambda _: literal


def condition(value, variables):
    if value is None:
        return always
    expression = _Expression(text(value), variables)
    result = expression.boolean(expression.parse_or())
    if expression.peek():
        expression.fail("Неожиданное продолжение условия")
    return result


def effect(value, variables):
    source = text(value)
    match = _EFFECT.fullmatch(source)
    if not match or match[2] not in variables:
        raise FormatError(f"Неверный эффект: {source}")
    variable = variables[match[2]]
    literal = decode_json(match[3])
    if match[1] == "add":
        if type(variable.initial) is not int or type(literal) is not int or abs(literal) > 1_000_000:
            raise FormatError(f"Недопустимое значение в эффекте: {source}")
        return variable.id, lambda state: max(variable.minimum, min(variable.maximum, state[variable.id] + literal))
    if not variable.accepts(literal):
        raise FormatError(f"Недопустимое значение в эффекте: {source}")
    return variable.id, lambda _: literal
