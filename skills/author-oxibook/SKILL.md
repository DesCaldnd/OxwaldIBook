---
name: author-oxibook
description: Write, revise, validate, and package original interactive fiction for OxwaldIBook. Use when asked to author a playable .oxibook or edit its manifest, scenes, choices, variables, or quests.
---

# Author an OxwaldIBook

Read [the v1 format and examples](references/format.md) before writing source. Preserve the current book identifier on revisions. Change the revision identifier whenever shipped content changes, since saves replay against that exact revision.

1. Establish the premise, viewpoint, approximate route length, and the promise made to the reader by the opening. Build a scene graph with clear decisions and at least one ending. Use variables only for details that actually change text, options, the journal, or conclusions.
2. Outline each route with its knowledge, chronology, costs, and irreversible exits. For a hub, read both orders of any pair of tasks and try leaving before any, after one, and after all. Show optional business before a departure if the reader knows about it. Keep unknown objectives and outcome spoilers out of labels and notices.
3. Draft complete scene prose. Start with concrete evidence or pressure, write each scene from the reader's available knowledge, and let later details reframe earlier ones. Give choices clear actions and any information the viewpoint already has about cost or eligibility. Use conditional paragraphs where shared scenes would otherwise contradict route history. Read every representative route in sequence, including different endings, immediate exits, and edited states. Check references, chronology, object ownership, character knowledge, repetition on re-entry, and whether promises from the opening receive a payoff. Time a typical route from its visible words and decisions.
4. If the reader needs a recap or character and place cards, author local evidence using [the recap and cards format](references/format.md#recap-and-cards). Test the headings, the first name mention, later paragraphs in the same scene, the unused fork, and an edited state before an ordinary choice. Preserve stable names across that prefix and avoid labels that reveal a concealed identity.
5. Save UTF-8 source together and run the included CLI. Review the exact scene, variable values, and path in any counterexample. Fix softlocks through ordinary story choices, including from every supported editable combination. If the checker runs out of budget, reduce the state space or fragmentation and rerun it. Review any unreachable scene notices for misleading conditions or unused content.
6. Pack to a new file, inspect it with the CLI, and hand over the .oxibook and source with a concise summary of routes actually reviewed. If the reader app is available, import it once, play a route, and check a fork from a decision and a save round trip. State which checks ran. The CLI proves reachability and format compatibility. Route review is needed for the writing checks in step 3.

The CLI validates the v1 source and simulates reachable reader states. Run it with Python 3.10+ and use absolute paths for the script, manuscript, and output. It requires only the Python standard library.

```text
python -B <skill-folder>/scripts/oxibook.py validate <source-folder>
python -B <skill-folder>/scripts/oxibook.py pack <source-folder> <new-output.oxibook>
python -B <skill-folder>/scripts/oxibook.py inspect <output.oxibook>
```

Exit code 2 means invalid schema, story, or book. Code 3 means a file could not be accessed. Code 4 means the validation budget was exhausted.
