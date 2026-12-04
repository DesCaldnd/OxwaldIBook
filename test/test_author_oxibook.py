import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "skills" / "author-oxibook" / "scripts" / "oxibook.py"
PACKAGE = ROOT / "tools" / "package_author_skill.py"


def call(script, *args):
    return subprocess.run([sys.executable, "-B", str(script), *map(str, args)],
                          capture_output=True, encoding="utf-8", check=False)


class AuthorCliTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.story = {"start": "start", "scenes": [
            {"id": "start", "title": "Двор", "paragraphs": ["Ворота открыты."],
             "choices": [{"id": "leave", "label": "Уйти", "target": "end"}]},
            {"id": "end", "title": "За воротами", "paragraphs": ["Путь домой."], "ending": True},
        ]}
        self.manifest = {"format": 1, "id": "yard", "revision": "1", "title": "Двор",
                         "author": "Автор", "description": "Маленькая история."}

    def write_source(self):
        (self.root / "oxibook-manifest.json").write_text(json.dumps(self.manifest), encoding="utf-8")
        (self.root / "oxibook-story.json").write_text(json.dumps(self.story), encoding="utf-8")

    def test_existing_book_source_and_both_archive_revisions(self):
        source = call(CLI, "validate", ROOT / "assets" / "station")
        self.assertEqual(source.returncode, 0, source.stderr)
        self.assertIn("528", source.stdout)
        for name, revision in [("station.oxibook", "1.1.0"), ("station-v1.0.0.oxibook", "1.0.0")]:
            result = call(CLI, "inspect", ROOT / "assets" / name)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(f"@ {revision}", result.stdout)

    def test_deterministic_book_roundtrip_preserves_author_fields(self):
        self.story["cards"] = [{"id": "gate", "name": "Ворота", "kind": "place"}]
        self.story["scenes"][0]["paragraphs"][0] = {
            "text": "Ворота открыты.", "recap": "Вы увидели двор", "recapAfter": "Ворота",
            "reveals": [{"card": "gate", "note": "Открыты", "after": "открыты"}],
        }
        self.write_source()
        output = [self.root / "first.oxibook", self.root / "second.oxibook"]
        for path in output:
            result = call(CLI, "pack", self.root, path)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output[0].read_bytes(), output[1].read_bytes())
        with zipfile.ZipFile(output[0]) as archive:
            self.assertEqual(json.loads(archive.read("oxibook-story.json")), self.story)
        self.assertEqual(call(CLI, "inspect", output[0]).returncode, 0)
        self.assertEqual(call(CLI, "pack", self.root, output[0]).returncode, 2)
        self.assertEqual(output[0].read_bytes(), output[1].read_bytes())

    def test_cannot_use_an_editor_change_to_escape(self):
        self.story["variables"] = [{"id": "key", "label": "Ключ", "type": "boolean",
                                    "initial": True, "editable": True}]
        self.story["scenes"][0]["choices"][0]["when"] = "key"
        self.write_source()
        result = call(CLI, "validate", self.root)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Чит-правка", result.stderr)
        self.assertIn("невозможно попасть в концовку", result.stderr)

    def test_rejects_repeated_recap_marker_and_unknown_card(self):
        paragraph = {"text": "Окно. Окно.", "recap": "Вы увидели окно", "recapAfter": "Окно"}
        self.story["scenes"][0]["paragraphs"][0] = paragraph
        self.write_source()
        result = call(CLI, "validate", self.root)
        self.assertEqual(result.returncode, 2)
        self.assertIn("ровно один раз", result.stderr)
        paragraph.pop("recapAfter")
        paragraph["reveals"] = [{"card": "missing", "note": "Факт"}]
        self.write_source()
        result = call(CLI, "validate", self.root)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Неизвестная карточка", result.stderr)

    def test_schema_rejects_executable_conditions_and_invalid_effect_type(self):
        choice = self.story["scenes"][0]["choices"][0]
        self.story["variables"] = [{"id": "steps", "label": "Шаги", "type": "integer",
                                    "initial": 2, "min": 0, "max": 3}]
        choice["when"] = "steps < 2 or not (steps == 3) and true"
        choice["effects"] = ["add steps 25", "add steps -1"]
        self.write_source()
        self.assertEqual(call(CLI, "validate", self.root).returncode, 0)
        for invalid in ["open(steps)", "steps == true"]:
            choice["when"] = invalid
            self.write_source()
            self.assertEqual(call(CLI, "validate", self.root).returncode, 2)
        choice.pop("when")
        choice["effects"] = ["add steps true"]
        self.write_source()
        self.assertEqual(call(CLI, "validate", self.root).returncode, 2)

    def test_search_budget_and_missing_file_have_distinct_codes(self):
        self.assertEqual(call(CLI, "validate", self.root).returncode, 3)
        self.story["variables"] = [
            {"id": name, "label": name, "type": "integer", "initial": 0,
             "min": 0, "max": 10_000, "editable": True} for name in ("x", "y")
        ]
        self.write_source()
        result = call(CLI, "validate", self.root)
        self.assertEqual(result.returncode, 4, result.stderr)
        self.assertIn("превышен бюджет поиска", result.stderr)

    def test_archive_rejects_extra_files_before_import(self):
        self.write_source()
        output = self.root / "unexpected.oxibook"
        with zipfile.ZipFile(output, "w") as archive:
            for name in ("oxibook-manifest.json", "oxibook-story.json"):
                archive.write(self.root / name, name)
            archive.writestr("unexpected.txt", b"extra")
        self.assertEqual(call(CLI, "inspect", output).returncode, 2)

    def test_skill_asset_is_reproducible_and_requires_only_python(self):
        outputs = [self.root / f"author{index}.skill" for index in range(2)]
        for path in outputs:
            result = call(PACKAGE, "--output", path)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(call(PACKAGE, "--check", "--output", path).returncode, 0)
        self.assertEqual(outputs[0].read_bytes(), outputs[1].read_bytes())
        with zipfile.ZipFile(outputs[0]) as archive:
            self.assertTrue(all(name.endswith((".md", ".py")) for name in archive.namelist()))
            archive.extractall(self.root)
        bundled = self.root / "author-oxibook" / "scripts" / "oxibook.py"
        self.assertEqual(call(bundled, "validate", ROOT / "assets" / "station").returncode, 0)
