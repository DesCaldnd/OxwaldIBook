# OxwaldIBook format v1

## Source and archive

The source directory contains UTF-8 `oxibook-manifest.json` and `oxibook-story.json`, optionally `cover.png` (PNG, up to 4 MiB and 2048 × 2048 pixels). The .oxibook is a ZIP containing those entries at its root. Use the CLI to build it and check its round trip. The supported ZIP subset uses ordinary stored or Deflate entries. The reader caps compressed and total expanded book size at 16 MiB.

**`oxibook-manifest.json`**

```json
{
  "format": 1,
  "id": "ferry-at-dawn",
  "revision": "1.0.0",
  "title": "Переправа на рассвете",
  "author": "Имя автора",
  "genre": "Мистический рассказ",
  "description": "Привратник закроет переправу, как только услышит звон с другого берега."
}
```

All fields except `genre` are required. IDs are case-sensitive. Use letters and digits from ASCII, underscores, periods, and hyphens, starting with a letter, digit, or underscore. Variable names start with a letter or underscore.

**`oxibook-story.json`**

```json
{
  "start": "pier",
  "variables": [
    {
      "id": "facts.bell",
      "label": "Колокол найден",
      "type": "boolean",
      "initial": false,
      "editable": true,
      "fact": "Лодочник хранит свой колокол под трапом."
    }
  ],
  "quests": [
    {"id": "bell", "title": "Осмотреть трап", "hub": "pier", "completeWhen": "facts.bell"}
  ],
  "scenes": [
    {
      "id": "pier",
      "chapter": "Глава I",
      "title": "Старая пристань",
      "paragraphs": [
        "За перилами вода дышала через щель между брёвнами.",
        {"when": "facts.bell", "text": "Из кармана пахло промокшей медью."}
      ],
      "choices": [
        {
          "id": "find",
          "label": "Осмотреть трап",
          "target": "pier",
          "visibleWhen": "not facts.bell",
          "effects": ["set facts.bell = true"]
        },
        {"id": "go", "label": "Войти в лодку", "target": "river", "leavesHub": "pier"}
      ]
    },
    {
      "id": "river",
      "title": "На воде",
      "chapter": "Концовка",
      "ending": true,
      "paragraphs": ["Лодочник отвязал канат и поднял пустую ладонь."]
    }
  ]
}
```

The snippet illustrates syntax. Develop the premise and outcomes as a manuscript before distributing it.

## Scenes and choices

`start` names a scene ID. `scenes` contains unique IDs and every target must exist. Each scene has an `id`, `title`, `paragraphs` array, optional `chapter`, optional `ending` (false by default), and optional `choices`. A paragraph is a plain string or an object with `text` and optional `when`. At least one paragraph must remain visible in each reachable state. Plain text renders with paragraph spacing. Preserve one actual paragraph per entry.

A choice requires an `id` unique in its scene, a `label` and a `target`. Optional fields have distinct roles.

- `visibleWhen` gates whether the reader knows about the choice. Omit it for a publicly known option.
- `when` gates availability. If false, the reader sees the disabled option only when it also satisfies visibility and has a `lockedReason` string. Use the reason to name the practical obstacle when the viewpoint can know it.
- `effects` is an ordered array of zero or more DSL statements applied after the reader chooses and confirms any departure.
- `leavesHub` is the ID of a hub named by at least one quest. This is a permanent departure in that history. The reader sees the titles of currently visible, available, unfinished quests in that hub. Choosing to stay does not change state. The author must connect the departing route without a route back to abandoned quests.

An ending has `ending: true` and no choices. Cycles without endings are allowed only if each state in the cycle has an ordinary route to an ending.

## State, conditions, and effects

`variables` can be omitted. Each variable has a unique `id`, a `label`, a `type`, and an `initial` value of that type. `editable` defaults to false. Truth values use `"type": "boolean"`. Enumerations use `"type": "enumeration"` with nonempty distinct string `values`. Integers use `"type": "integer"` with inclusive `min` and `max`. Numbers are between -1,000,000 and 1,000,000 with a domain width of at most 10,000 between its endpoints. An `add` effect clamps at the declared bounds. Give a variable an optional journal `fact` string and a `when` condition for the known fact. Without a condition the fact is visible when that variable is true.

Conditions admit variable names, `true`, `false`, integer literals, double-quoted JSON strings, parentheses, comparisons, `not`, `and`, and `or`. Comparisons bind tighter than `not`, then `and`, then `or`. Equality and inequality compare operands of the same type. Ordering comparisons are for integers. No functions or executable expressions are accepted.

```text
facts.ticket and (chapter == "train" or trust >= 3)
not facts.keeper
set facts.ticket = true
set chapter = "train"
add trust 1
add trust -1
```

Quest entries in the optional `quests` array require unique `id`, `title`, `hub`, and `completeWhen`. Optional `visibleWhen` hides discoveries until the viewpoint knows of them. Optional `availableWhen` controls whether a known incomplete quest can currently be pursued. The journal reports a visible completed quest as completed, otherwise a visible quest in a closed hub as skipped.

Keep the Cartesian product small. Each numerical, enumerated, or boolean variable multiplies the possible states. The validator uses at most 40,000 distinct (scene, state) pairs and 800,000 checks. For each reachable setting of the non-editable variables, it tries each combination of editable values in that scene and follows their legal transitions. It then traces backward from endings via ordinary choices. Editing itself cannot provide a required escape. The checker also reports unreachable scene IDs and rejects states with no visible text.

## Reader files

A .oxibooksave is versioned UTF-8 JSON. It names the book ID and revision and contains the saved visit, location within the visit, and the full event ancestry for the branch. The reader checks the state at each recorded choice and verifies editor events against the editable schema. A .oxibookpack is a ZIP with `book.oxibook` plus zero or more `saves/<run-id>.oxibooksave` entries. Use the app to generate saves and packs from real playthroughs.

## Recap and cards

The optional top-level story array `cards` declares up to 256 people and places. Each entry has an `id`, `name`, `kind` (`character` or `place`) and up to 32 optional `aliases`. The name and aliases match full words or literal multiword phrases without case sensitivity. Provide inflected forms used in the prose, especially in Russian. A long press displays the phrase that was pressed. A card list uses the declared name.

Card declarations carry no facts by themselves. A card becomes available only after an authored `reveals` entry with a `card` ID and one short, already supported `note`. Optional `recap` text describes a concrete beat. Add both fields only where the prose or action has supplied the evidence.

```json
{
  "id": "ferryman",
  "name": "Лодочник",
  "kind": "character",
  "aliases": ["лодочника", "лодочнику", "лодочником"]
}
```

**Paragraph inside a scene**

```json
{
  "text": "У трапа стоял лодочник. Письмо он держал рукавицей.",
  "recap": "Вы встретили лодочника у трапа.",
  "recapAfter": "У трапа стоял лодочник.",
  "reveals": [
    {"card": "ferryman", "note": "Он стоит у трапа.", "after": "У трапа стоял лодочник"},
    {"card": "ferryman", "note": "Он держит письмо рукавицей."}
  ]
}
```

- On a paragraph, omit the marker for information available by the paragraph end. Put `after` on a reveal or `recapAfter` on a summary to place it immediately after a verbatim phrase that occurs exactly once in that paragraph. Use a narrow marker at or before the name to make the first note available on that first mention. A fact supplied later in a sentence belongs after the later phrase. Readers can reach an early name while the rest of that paragraph is still unread.
- On a choice, `recap` and `reveals` become available once the reader actually takes the choice. Describe the action the choice commits to. In the target scene, put consequences and surprises beside the prose where they occur. Do not repeat prospective action as a confirmed outcome.
- On a scene, `recap` and `reveals` take effect on ordinary entry. Use entry metadata only for context visible from the opening of the scene and independently true on every route into it. Put discoveries and endings on paragraphs or choices.
- A note can summarize a visible conditional paragraph. Do not hedge disclosures with conditions on metadata alone or let a world-variable toggle count as a discovery. The engine uses only the chosen history and saved reading position. A cheat edit adds no knowledge event, and a shared scene can expose different details on different routes.
- Use a name that is already safe at the earliest possible reveal. If a figure is introduced as «Лодочник» before a hidden identity is confirmed, declare only the stable public name and add the confirmed identity as a later evidence note. If separate cards represent distinct people with the same name, use distinct identifying aliases when available. An equally good ambiguous match between known cards opens neither. Avoid generic or revealing aliases such as an undisclosed nickname that equates two identities.
- Prefer a few useful, specific beats over one summary per page. Review sequential display after a long pause at the chapter heading, at the first and last mention in each lengthy paragraph, after a fork before divergence, and after taking a different route through a shared scene. For a past visit, verify that the latest knowledge in another branch or later scene cannot appear via its prose.

Existing v1 books can omit all these fields. The CLI checks the schema, references and marker placement. Manual reading is needed to verify that authored summaries, labels and notes disclose only what their evidence supports.
