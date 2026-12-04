#!/usr/bin/env python3
"""Build the reproducible author-oxibook.skill asset for the reader."""

import argparse
import hashlib
import io
from pathlib import Path
import zipfile


PROJECT = Path(__file__).resolve().parents[1]
SKILL = PROJECT / "skills" / "author-oxibook"
OUTPUT = PROJECT / "releases" / "author-oxibook.skill"
EXCLUDED = {"build", "coverage", "__pycache__"}


def archive_bytes(skill):
    if not (skill / "SKILL.md").is_file():
        raise ValueError(f"SKILL.md is missing in {skill}")
    names = sorted(path.relative_to(skill) for path in skill.rglob("*") if path.is_file())
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", allowZip64=False) as archive:
        for name in sorted(names, key=lambda path: path.as_posix()):
            if any(part.startswith(".") or part in EXCLUDED for part in name.parts):
                continue
            data = (skill / name).read_bytes()
            if name.suffix in {".md", ".py"}:
                data = data.replace(b"\r\n", b"\n")
            entry = zipfile.ZipInfo(f"{skill.name}/{name.as_posix()}", date_time=(2000, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data)
    return output.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--check", action="store_true", help="compare an already generated asset")
    args = parser.parse_args()
    data = archive_bytes(SKILL)
    if args.check:
        if not args.output.is_file() or args.output.read_bytes() != data:
            parser.exit(1, f"{args.output} differs from the current skill source\n")
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(data)
    print(f"{hashlib.sha256(data).hexdigest()}  {args.output.name}")


if __name__ == "__main__":
    main()
