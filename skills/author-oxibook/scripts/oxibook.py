#!/usr/bin/env python3
"""Validate, pack, and inspect OxwaldIBook v1 books with Python 3.10+."""

import argparse
import io
import json
from pathlib import Path
import struct
import sys
import zipfile
import zlib

from oxibook_expression import FormatError, decode_json
from oxibook_story import ValidationIncomplete, object_value, parse_book, validate_routes


MANIFEST = "oxibook-manifest.json"
STORY = "oxibook-story.json"
COVER = "cover.png"
BOOK_LIMIT = 16 * 1024 * 1024
ENTRY_LIMITS = {MANIFEST: 64 * 1024, STORY: BOOK_LIMIT, COVER: 4 * 1024 * 1024}


def read_bounded(path, limit):
    with path.open("rb") as source:
        data = source.read(limit + 1)
    if len(data) > limit:
        raise FormatError(f"Файл слишком большой: {path.resolve()}")
    return data


def read_json(data):
    source = data.decode("utf-8-sig")
    depth = 0
    quoted = escaped = False
    for char in source:
        if quoted:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                quoted = False
        elif char == '"':
            quoted = True
        elif char in "[{":
            depth += 1
            if depth > 24:
                raise FormatError("Слишком глубокая вложенность JSON")
        elif char in "]}":
            depth -= 1
    return object_value(decode_json(source))


def check_cover(data):
    if len(data) < 33 or not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise FormatError("Обложка должна быть PNG размером до 4 МиБ")
    length, name, width, height = struct.unpack_from(">I4sII", data, 8)
    if length != 13 or name != b"IHDR":
        raise FormatError("Повреждён заголовок PNG")
    if not (1 <= width <= 2048 and 1 <= height <= 2048):
        raise FormatError("Размер обложки должен быть до 2048 × 2048")


def source_entries(folder):
    entries = {name: read_bounded(folder / name, ENTRY_LIMITS[name]) for name in (MANIFEST, STORY)}
    path = folder / COVER
    if path.exists():
        entries[COVER] = read_bounded(path, ENTRY_LIMITS[COVER])
    return entries


def _archive_layout(data):
    """Check the app's non-ZIP64, single-volume layout before decompression."""
    if not 22 <= len(data) <= BOOK_LIMIT:
        raise FormatError("Недопустимый размер ZIP")
    end = len(data) - 22
    earliest = max(0, end - 65535)
    while True:
        end = data.rfind(b"PK\x05\x06", earliest, end + 4)
        if end < 0:
            raise FormatError("Повреждён или не поддерживается ZIP")
        comment_length, = struct.unpack_from("<H", data, end + 20)
        if end + 22 + comment_length == len(data):
            break
        end -= 1
    disk, catalog_disk, count_here, count, size, start = struct.unpack_from("<HHHHII", data, end + 4)
    if disk or catalog_disk or count_here != count or not 1 <= count <= 3 or start + size != end:
        raise FormatError("Недопустимое оглавление ZIP")
    cursor, names, expanded = start, set(), 0
    for _ in range(count):
        if cursor + 46 > end or data[cursor:cursor + 4] != b"PK\x01\x02":
            raise FormatError("Недопустимая запись ZIP")
        flags, method = struct.unpack_from("<HH", data, cursor + 8)
        compressed, uncompressed = struct.unpack_from("<II", data, cursor + 20)
        name_size, extra_size, comment_size, disk = struct.unpack_from("<HHHH", data, cursor + 28)
        mode, local = struct.unpack_from("<II", data, cursor + 38)
        name_start = cursor + 46
        cursor = name_start + name_size + extra_size + comment_size
        if (cursor > end or flags & ~0x080E or method not in (0, 8)
                or (mode >> 16) & 0xF000 not in (0, 0x8000) or disk
                or method == 0 and uncompressed != compressed
                or local + 30 > start or data[local:local + 4] != b"PK\x03\x04"
                or flags & 8 and (uncompressed == 0 or compressed == 0)):
            raise FormatError("Недопустимое содержимое ZIP")
        local_flags, local_method = struct.unpack_from("<HH", data, local + 6)
        local_name, local_extra = struct.unpack_from("<HH", data, local + 26)
        if flags != local_flags or method != local_method or local + 30 + local_name + local_extra + compressed > start:
            raise FormatError("Недопустимое содержимое ZIP")
        name = data[name_start:name_start + name_size].decode("ascii")
        if name not in ENTRY_LIMITS or name in names:
            raise FormatError(f"Неизвестный файл или дубликат в ZIP: {name}")
        if uncompressed > ENTRY_LIMITS[name]:
            raise FormatError(f"Файл {name} слишком большой")
        names.add(name)
        expanded += uncompressed
        if expanded > BOOK_LIMIT:
            raise FormatError("ZIP превышает допустимый размер после распаковки")
    if cursor != end:
        raise FormatError("Недопустимое оглавление ZIP")


def archive_entries(data):
    _archive_layout(data)
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        entries = {}
        for info in archive.infolist():
            with archive.open(info) as entry:
                content = entry.read(ENTRY_LIMITS[info.filename] + 1)
            if len(content) != info.file_size:
                raise FormatError(f"Повреждён размер файла {info.filename}")
            entries[info.filename] = content
        return entries


def parse_entries(entries):
    for name in (MANIFEST, STORY):
        if name not in entries:
            raise FormatError(f"В архиве отсутствует {name}")
    if sum(map(len, entries.values())) > BOOK_LIMIT:
        raise FormatError("Файл книги слишком большой")
    if COVER in entries:
        check_cover(entries[COVER])
    manifest = read_json(entries[MANIFEST])
    story = read_json(entries[STORY])
    return parse_book(manifest, story)


def encode_archive(entries):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", allowZip64=False) as archive:
        for name in (MANIFEST, STORY, COVER):
            if name in entries:
                info = zipfile.ZipInfo(name, date_time=(2000, 1, 1, 0, 0, 0))
                info.create_system = 3
                info.external_attr = 0o100644 << 16
                archive.writestr(info, entries[name], compress_type=zipfile.ZIP_DEFLATED)
    return output.getvalue()


def describe(book):
    manifest = book.manifest
    endings = sum(scene.ending for scene in book.scenes.values())
    print(f"{manifest['title']} — {manifest['author']} ({manifest['id']} @ {manifest['revision']})")
    print(f"Сцен: {len(book.scenes)}. Концовок: {endings}.")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(64, f"{message}\n")


def main(argv=None):
    parser = Parser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("validate").add_argument("source", type=Path)
    pack = commands.add_parser("pack")
    pack.add_argument("source", type=Path)
    pack.add_argument("output", type=Path)
    commands.add_parser("inspect").add_argument("archive", type=Path)
    arguments = sys.argv[1:] if argv is None else argv
    if not arguments:
        parser.print_help()
        return 0
    args = parser.parse_args(arguments)
    try:
        if args.command == "inspect":
            book = parse_entries(archive_entries(read_bounded(args.archive, BOOK_LIMIT)))
            validate_routes(book)
            describe(book)
            return 0
        if args.command == "pack" and args.output.suffix != ".oxibook":
            raise FormatError("Имя книги должно оканчиваться на .oxibook")
        entries = source_entries(args.source)
        book = parse_entries(entries)
        count, unreachable = validate_routes(book)
        describe(book)
        print(f"Проверено состояний: {count}")
        if unreachable:
            print(f"Недостижимые сцены: {', '.join(unreachable)}")
        if args.command == "pack":
            data = encode_archive(entries)
            if archive_entries(data) != entries:
                raise FormatError("Ошибка контрольного чтения архива")
            with args.output.open("xb") as output:
                output.write(data)
            print(args.output.resolve())
        return 0
    except ValidationIncomplete as error:
        print(error, file=sys.stderr)
        return 4
    except (FormatError, UnicodeError, json.JSONDecodeError, FileExistsError, ValueError,
            zipfile.BadZipFile, NotImplementedError, zlib.error, EOFError) as error:
        print(error, file=sys.stderr)
        return 2
    except OSError as error:
        print(error, file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", errors="backslashreplace")
    sys.stderr.reconfigure(encoding="utf-8", errors="backslashreplace")
    sys.exit(main())
