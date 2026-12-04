"""Read and validate the source structures and reachable states of v1 books."""

from collections import deque
from dataclasses import dataclass
from itertools import product
import re
import unicodedata

from oxibook_expression import FormatError, condition, effect, text


class ValidationIncomplete(FormatError):
    pass


def identifier(value):
    value = text(value, 96)
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*", value):
        raise FormatError(f"Недопустимый идентификатор: {value}")
    return value


def object_value(value):
    if not isinstance(value, dict):
        raise FormatError("Ожидался объект JSON")
    return value


def items(value, limit):
    if not isinstance(value, list) or len(value) > limit:
        raise FormatError(f"Ожидался массив JSON до {limit} элементов")
    return value


def get(data, name, default):
    value = data.get(name)
    return default if value is None else value


def boolean(value):
    if type(value) is not bool:
        raise FormatError("Ожидалось логическое значение")
    return value


def optional_text(value, limit=512):
    if value is not None:
        return text(value, limit)


def index(values):
    indexed = {}
    for value in values:
        key = value.id
        if key in indexed:
            raise FormatError(f"Повторяющийся идентификатор: {key}")
        indexed[key] = value
    return indexed


@dataclass(frozen=True)
class Variable:
    id: str
    initial: object
    minimum: int | None
    maximum: int | None
    values: tuple
    editable: bool

    def accepts(self, value):
        if type(value) is not type(self.initial):
            return False
        if self.minimum is not None:
            return self.minimum <= value <= self.maximum
        return not self.values or value in self.values

    @property
    def domain(self):
        if self.minimum is not None:
            return range(self.minimum, self.maximum + 1)
        return self.values or (False, True)


def parse_variable(data):
    name = identifier(data.get("id"))
    if name[0].isdigit() or name in {"and", "or", "not", "true", "false"}:
        raise FormatError(f"Недопустимое имя переменной: {name}")
    text(data.get("label"), 160)
    optional_text(data.get("fact"))
    kind = data.get("type")
    initial = data.get("initial")
    minimum, maximum = data.get("min"), data.get("max")
    values = tuple(text(value, 96) for value in items(get(data, "values", []), 128))
    types = {"boolean": bool, "integer": int, "enumeration": str}
    if not isinstance(kind, str) or type(initial) is not types.get(kind):
        raise FormatError(f"Неверный тип или начальное значение: {name}")
    if kind == "integer":
        if (type(minimum) is not int or type(maximum) is not int
                or not -1_000_000 <= minimum <= maximum <= 1_000_000
                or maximum - minimum > 10_000):
            raise FormatError(f"Требуется целочисленный диапазон для {name}")
    elif minimum is not None or maximum is not None:
        raise FormatError(f"Диапазон поддерживается только для целых чисел: {name}")
    if kind == "enumeration":
        if not values or len(set(values)) != len(values):
            raise FormatError(f"Требуется непустой список уникальных значений для {name}")
    elif values:
        raise FormatError(f"Список значений поддерживается только для перечислений: {name}")
    variable = Variable(name, initial, minimum, maximum, values, boolean(get(data, "editable", False)))
    if not variable.accepts(initial):
        raise FormatError(f"Неверное начальное значение: {name}")
    return variable


def card_ids(story):
    def word(char):
        return char == "_" or unicodedata.category(char)[0] in "LMN"

    known = set()
    for raw in items(get(story, "cards", []), 256):
        card = object_value(raw)
        key = identifier(card.get("id"))
        if key in known:
            raise FormatError(f"Повторяющийся идентификатор: {key}")
        known.add(key)
        if card.get("kind") not in ("character", "place"):
            raise FormatError(f"Недопустимый вид карточки: {key}")
        for value in [card.get("name"), *items(get(card, "aliases", []), 32)]:
            alias = text(value, 120)
            if not (word(alias[0]) and word(alias[-1])):
                raise FormatError(f"Имя и варианты упоминания карточки {key} должны начинаться и заканчиваться словом")
    return known


def marker(value, prose):
    if value is None:
        return
    if prose is None:
        raise FormatError("Текстовая метка возможна только внутри абзаца")
    excerpt = text(value, 240)
    offset = prose.find(excerpt)
    if offset == -1 or prose.find(excerpt, offset + 1) != -1:
        raise FormatError(f"Текстовая метка должна встречаться в абзаце ровно один раз: {excerpt}")


def knowledge(data, cards, prose=None):
    recap = optional_text(data.get("recap"), 400)
    recap_after = data.get("recapAfter")
    if recap is None and recap_after is not None:
        raise FormatError("Метка резюме указана без текста резюме")
    marker(recap_after, prose)
    for raw in items(get(data, "reveals", []), 32):
        reveal = object_value(raw)
        card = identifier(reveal.get("card"))
        text(reveal.get("note"), 600)
        marker(reveal.get("after"), prose)
        if card not in cards:
            raise FormatError(f"Неизвестная карточка: {card}")


@dataclass(frozen=True)
class Choice:
    id: str
    target: str
    hub: str | None
    available: object
    visible: object
    effects: list

    def apply(self, world):
        if not self.effects:
            return world
        next_world = world.copy()
        for key, update in self.effects:
            next_world[key] = update(next_world)
        return next_world


def parse_choice(data, variables, cards):
    text(data.get("label"), 240)
    optional_text(data.get("lockedReason"))
    knowledge(data, cards)
    raw_hub = data.get("leavesHub")
    return Choice(
        identifier(data.get("id")), identifier(data.get("target")),
        None if raw_hub is None else identifier(raw_hub),
        condition(data.get("when"), variables),
        condition(data.get("visibleWhen"), variables),
        [effect(value, variables) for value in items(get(data, "effects", []), 64)],
    )


@dataclass(frozen=True)
class Scene:
    id: str
    paragraphs: list
    choices: dict
    ending: bool


def parse_scene(data, variables, cards):
    key = identifier(data.get("id"))
    text(data.get("title"), 160)
    text(get(data, "chapter", "Глава"), 160)
    knowledge(data, cards)
    ending = boolean(get(data, "ending", False))
    choices = index(parse_choice(object_value(raw), variables, cards)
                    for raw in items(get(data, "choices", []), 128))
    if ending and choices:
        raise FormatError(f"Концовка содержит варианты: {key}")
    paragraphs = []
    for raw in items(data.get("paragraphs"), 512):
        if isinstance(raw, str):
            text(raw, 20_000)
            paragraphs.append(condition(None, variables))
        else:
            paragraph = object_value(raw)
            prose = text(paragraph.get("text"), 20_000)
            knowledge(paragraph, cards, prose)
            paragraphs.append(condition(paragraph.get("when"), variables))
    if not paragraphs:
        raise FormatError(f"Недопустимое число абзацев: {key}")
    return Scene(key, paragraphs, choices, ending)


@dataclass(frozen=True)
class Book:
    manifest: dict
    start: str
    variables: dict
    scenes: dict


def parse_book(manifest, story):
    if manifest.get("format") != 1 or isinstance(manifest.get("format"), bool):
        raise FormatError("Неподдерживаемая версия формата книги")
    identifier(manifest.get("id"))
    identifier(manifest.get("revision"))
    text(manifest.get("title"), 160)
    text(manifest.get("author"), 160)
    text(manifest.get("description"), 3_000)
    text(get(manifest, "genre", "Интерактивная книга"), 160)
    variable_data = [object_value(raw) for raw in items(get(story, "variables", []), 48)]
    variables = index(parse_variable(raw) for raw in variable_data)
    for raw in variable_data:
        condition(raw.get("when"), variables)
    cards = card_ids(story)
    start = identifier(story.get("start"))
    scenes = index(parse_scene(object_value(raw), variables, cards)
                   for raw in items(story.get("scenes"), 2_000))
    if start not in scenes:
        raise FormatError(f"Начальная сцена не существует: {start}")
    hubs = set()
    quests = set()
    for raw in items(get(story, "quests", []), 128):
        quest = object_value(raw)
        key = identifier(quest.get("id"))
        if key in quests:
            raise FormatError(f"Повторяющийся идентификатор: {key}")
        quests.add(key)
        text(quest.get("title"), 160)
        hubs.add(identifier(quest.get("hub")))
        if quest.get("completeWhen") is None:
            raise FormatError("У задания отсутствует условие завершения")
        for field in ("completeWhen", "visibleWhen", "availableWhen"):
            condition(quest.get(field), variables)
    for scene in scenes.values():
        for choice in scene.choices.values():
            if choice.target not in scenes:
                raise FormatError(f"Сцена {scene.id}: неизвестный переход {choice.target}")
            if choice.hub is not None and choice.hub not in hubs:
                raise FormatError(f"Сцена {scene.id}: неизвестный хаб {choice.hub}")
    return Book(manifest, start, variables, scenes)


@dataclass(frozen=True)
class Node:
    scene: Scene
    world: dict
    parent: int | None
    via: str


def validate_routes(book, state_budget=40_000, work_budget=800_000):
    nodes, index_by_state, reverse = [], {}, []
    visited, tested_edits, can_finish = set(), set(), set()
    frontier = deque()
    editable = [variable for variable in book.variables.values() if variable.editable]
    fixed = [variable.id for variable in book.variables.values() if not variable.editable]

    def key(scene, world, variables):
        return scene.id, tuple(world[name] for name in variables)

    def exhausted():
        raise ValidationIncomplete("Проверка не завершена: превышен бюджет поиска.")

    def tick():
        nonlocal work_budget
        if work_budget == 0:
            exhausted()
        work_budget -= 1

    def enqueue(scene, world, parent, via):
        state = key(scene, world, book.variables)
        previous = index_by_state.get(state)
        if previous is not None:
            return previous
        if len(nodes) == state_budget:
            exhausted()
        position = len(nodes)
        nodes.append(Node(scene, world, parent, via))
        index_by_state[state] = position
        reverse.append([])
        visited.add(scene.id)
        return position

    def reject(message, position):
        node = nodes[position]
        path = []
        while position is not None:
            path.append(nodes[position].via)
            position = nodes[position].parent
        route = ' → '.join(reversed(path))
        raise FormatError(f"{message}\nСцена: {node.scene.id}, состояние: {node.world}\nПуть: {route}")

    def insert_edits(node, position):
        if not editable:
            return
        state = key(node.scene, node.world, fixed)
        if state in tested_edits:
            return
        tested_edits.add(state)
        for values in product(*(variable.domain for variable in editable)):
            tick()
            edited = node.world.copy()
            edited.update((variable.id, value) for variable, value in zip(editable, values))
            if edited != node.world:
                enqueue(node.scene, edited, position, f"Чит-правка {edited}")

    initial = {name: variable.initial for name, variable in book.variables.items()}
    enqueue(book.scenes[book.start], initial, None, book.start)
    for position, node in enumerate(nodes):
        for paragraph in node.scene.paragraphs:
            tick()
            if paragraph(node.world):
                break
        else:
            reject("В сцене отсутствует видимый текст", position)
        if node.scene.ending:
            frontier.append(position)
            can_finish.add(position)
        for choice in node.scene.choices.values():
            tick()
            if not choice.visible(node.world) or not choice.available(node.world):
                continue
            child = enqueue(book.scenes[choice.target], choice.apply(node.world), position,
                            f"{node.scene.id}/{choice.id}")
            reverse[child].append(position)
        insert_edits(node, position)

    # Editor changes must never be the only escape from a reachable state.
    while frontier:
        for parent in reverse[frontier.popleft()]:
            if parent not in can_finish:
                can_finish.add(parent)
                frontier.append(parent)
    for position in range(len(nodes)):
        if position not in can_finish:
            reject("Из состояния невозможно попасть в концовку", position)
    return len(nodes), [name for name in book.scenes if name not in visited]
