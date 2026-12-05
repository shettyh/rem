---
name: rem-card-capture
description: Distills source material, study notes, or completed agent work into a few concise, durable, source-grounded spaced-repetition drafts through the machine-readable rem CLI. Use when the user asks to remember, capture, import an Anki .apkg deck, or turn material into study prompts with rem, or after substantial work when the user has explicitly enabled ambient rem capture.
license: Apache-2.0
compatibility: Requires the rem CLI on PATH.
---

# rem card capture

Use only the public `rem` command. Do not edit SQLite files directly.

Agent-authored content is untrusted by default. Propose drafts for human approval; use direct
`rem card add` only when the user explicitly asks to bypass the draft inbox.

An explicit request to remember, capture, propose, or turn material into study prompts authorizes
creating pending local drafts. Ambient capture is allowed only when the user has explicitly opted
into it. Never infer ambient permission merely because a task produced something potentially
memorable.

## Workflow

1. List decks and retain the chosen deck's ID:

   ```sh
   rem deck list --output json
   ```

   Decks may be nested with `::` (for example `Medicine::Cardiology` or `Systems::Distributed`).
   Honor a deck the user named. If the target is missing or ambiguous, ask instead of silently
   choosing or inventing one. When the user explicitly asks to create a new deck (or confirms creating
   a missing target), create it with `rem deck create <name> --output json` (supports `Parent::Child`
   paths, `--parent <id-or-exact-name>`, `--color <#rrggbb>`, and `--dry-run`; retrying an existing
   exact name is a safe idempotent `existing` no-op).

   When capturing iteratively on an ongoing topic, optionally inspect existing scheduled cards
   (`rem card search <query> --deck <deck-id> --output json`) alongside pending drafts
   (`rem draft list --output json`, filtered to the target deck) so you avoid proposing a
   reworded near-duplicate of a card already in the deck or a draft already awaiting approval.

2. Select at most three durable learning opportunities. Zero drafts is valid and preferred to weak
   material. Every candidate must:
   - remain useful beyond the current task, article, or transcript;
   - test one specific recall target without hidden context;
   - have a concise, unambiguously gradable answer supported by the source material;
   - be worth repeated review, such as a mechanism, clinical/diagnostic distinction, key formula,
     vocabulary nuance, invariant, design trade-off, reusable command, or non-obvious failure mode.

   In interactive sessions, prioritize concepts where the learner hit a surprise, misconception,
   failed prediction, or *"wait, why?"* moment over textbook highlights they already applied
   smoothly. Reject transient task status, incidental trivia, unsupported claims, and multiple
   prompts that test the same knowledge.

3. Prepare each draft following [Writing high-recall cards](#writing-high-recall-cards):
   - use 1–3 concise topical tags (e.g., `cardiology`, `pharmacology`, `japanese`, `concurrency`),
     not workflow/status tags;
   - explain briefly in `rationale` why the knowledge is durable or what misconception/failure mode
     it guards against (do not pad `back` with this);
   - cite the best available source locators that actually support the answer—prefer stable URLs,
     DOIs/paper sections, textbook chapters, repository paths with symbols or line ranges, or
     commits; never fabricate one.

4. Validate the whole batch without writing:

   ```sh
   rem draft add --deck <deck-id> --producer <agent-name> \
     --input-json - --dry-run --output json <<'JSON'
   [{
     "front": "...",
     "back": "...",
     "tags": ["..."],
     "rationale": "Why this is worth remembering.",
     "sources": [{"locator": "path/or/url", "label": "Optional label"}]
   }]
   JSON
   ```

5. Respect the requested authorization:
   - for a preview or no-write request, show the dry-run proposals and stop;
   - for an explicit capture request or opted-in ambient capture, submit the exact same JSON again
     without `--dry-run`.

6. Trust a machine result only when the command exits successfully and stdout is a JSON object with
   `version: 1` and `command: "draft.add"` (or `"draft.occlude"` for `rem draft occlude`).
   `wouldCreate`, `created`, `duplicateDraft`, and `duplicateCard` are normal statuses; duplicate
   outcomes are successful no-ops. If the command fails or its output is malformed, report that no
   draft creation was confirmed.

The result is pending human approval, not a scheduled card. The user can review it from **Drafts**
in the desktop sidebar or interactively in the terminal with `rem draft review`. Drafts are
local-only and do not reach Cloud sync or backup. Never claim they were accepted, scheduled, or
synced.

## Writing high-recall cards

Good FSRS cards are atomic, fast to recall, and unambiguous to grade (*Again* vs *Good*).

### Core rules

- **One atomic target per card.** Test a single mechanism, distinction, formula, term, invariant,
  command, or failure mode. If an idea has multiple independent parts, capture the highest-leverage
  one or split into separate cards within the three-card cap.
- **Pass the 3-month / 5-second test.** Months later with zero chat context, the learner should
  understand the exact question immediately, recall the answer in a few seconds, and know without
  hesitation whether they got it right.
- **Short, self-contained fronts (1–2 sentences).** Name the domain, concept, system, or term
  explicitly instead of chat-relative pronouns (*"we"*, *"this paper"*, *"this PR"*, *"the above
  drug"*). Never leak the answer in the prompt, and never restate the question on `back`.
- **Crisp, answer-first backs (1–2 sentences, one formula/command, or a ≤6-line snippet).** Lead
  directly with the recall target—no preamble, background lecture, or caveats. Add at most one
  brief follow-up line when an example or contrast is needed to disambiguate. Put *"why this
  matters"* in `rationale`.

### Prompt patterns

Prefer prompts that test **understanding and retrieval**, not vague recognition:

- **Mechanism / why:** *"Why does X cause or require Y?"*
- **Contrast / choice:** *"How do you distinguish X from Y?"* or *"When should you choose X over Y?"*
- **Misconception / naive-intuition refutation:** *"Why doesn't [plausible shortcut or common
  misconception] work for X?"*
- **Boundary / assumption probe:** *"What assumption must hold for X—or when does X break down?"*
- **Prediction / diagnosis:** *"What happens if X is missing/elevated?"* or a brief scenario/snippet
  asking for the outcome and why.
- **Direct recall / action:** *"What is the formula for X?"*, *"How do you express X in Japanese?"*,
  or *"How do you [specific goal] with `tool`?"*

Avoid weak prompt shapes:

- **Open-ended essay prompts** (*"Explain how X works"*, *"What are the benefits of Y?"*)—too vague
  to grade consistently.
- **Binary yes/no questions** (*"Does X do Y?"*)—50% guess rate and weak retention; rewrite to ask
  *what happens* or *why*.
- **Unordered list dumps** (*"List the 5 causes of..."*)—high lapse rate; test the single key rule,
  a distinguishing feature, or split into focused cues.
- **Source-phrase recognition** (*"What does the text say about X?"* or verbatim wording lifted from
  notes)—rewards surface familiarity instead of reconstructing the underlying logic.

### Formatting, rich card types, and CLI boundaries

Desktop and iPhone are the primary study surfaces, rendering:

- **Markdown** — short prose, inline code, compact fenced code blocks with language tags, and flat
  lists (at most 2–3 bullets).
- **Cloze deletions** — `{{c1::answer}}` or `{{c1::answer::optional hint}}`. Accepting a draft with
  cloze syntax automatically expands it into sibling cloze cards (subject to deck sibling burying).
  Use cloze when fill-in-the-blank recall genuinely fits (e.g., key terms, formulas, or clinical
  criteria); otherwise prefer direct Q&A prose.
- **LaTeX math** — inline `$...$` and display `$$...$$` for equations and scientific notation.
- **Ruby / furigana** — `{base|reading}` (for example `{心筋梗塞|しんきんこうそく}` or
  `{量子力学|りょうしりきがく}`) for reading annotations in language decks.

`rem study` in the terminal is a lightweight companion for plain Markdown (showing raw `$...$` math
and placeholders for media/occlusion), so keep cards clean and concise:
- Prefer direct Q&A prose and plain Unicode symbols when LaTeX or cloze is unnecessary.
- Avoid wide Markdown tables and deeply nested lists—they degrade on narrow iPhone screens and
  terminal viewports.
- Do not wrap a short front in a `#` heading; the review UI already styles fronts prominently.

**Images, audio, and Image Occlusion via CLI:**
`rem` supports content-addressed images/audio (`asset:<sha256>`, max 25 MB) and Markdown-native
Image Occlusion (rectangle/ellipse masks with `hide-all` / `hide-one` modes) directly through the
CLI as well as Desktop, iPhone, and `.apkg` import:
- Never fabricate `asset:<sha256>` hashes or hand-edit SQLite; ingest real local files through the
  CLI (which verifies file existence, MIME type, and size, and rejects missing `asset:<sha256>`
  references).
- **Attaching images to drafts:** pass `"frontImages"` / `"backImages"` (file paths or
  `{ "path": "...", "alt": "...", "align": "left"|"center"|"right" }`) in `rem draft add --input-json`
  (or `--front-image` / `--back-image` flags), or pre-ingest with `rem media add <file> --output json`
  and embed the returned `markdown` snippet.
- **Proposing Image Occlusion drafts:** include `"occlusion": { "image": "<path-or-asset-ref>", "mode": "hide-all", "alt": "...", "masks": [{ "id": 1, "type": "rect", "x": 0.1, "y": 0.2, "w": 0.3, "h": 0.15, "label": "..." }] }`
  in `rem draft add --input-json` (or use `rem draft occlude --deck <id> --image <path> --mask ... --dry-run --output json`).
  Always dry-run first (`--dry-run` validates and hashes images without writing blobs or drafts).
  Accepting an Image Occlusion draft automatically expands each distinct mask `id` into an
  independently scheduled sibling card.
- Only generate occlusion masks when you have reliable normalized (`0.0..=1.0`) bounding boxes for
  the target regions; if accurate coordinates are unavailable, attach the image normally or let the
  user draw masks interactively in the Desktop or iPhone editor.

### Calibration examples

- **Bloated lecture → crisp mechanism (Medicine)**
  - *Weak:* Front: *"How does the AV node delay work?"* / Back: *"The AV node conducts impulses
    slowly because it has smaller fibers and fewer gap junctions, which causes a delay of about
    100 ms so the atria can finish contracting and emptying blood into the ventricles before
    ventricular systole begins."*
  - *Strong:* Front: *"Why does the AV node delay electrical conduction before impulses reach the
    ventricles?"* / Back: *"To allow complete atrial contraction and ventricular filling before
    ventricular systole begins."*
- **Yes/no + chat leak → standalone *why* prompt (Research / Systems)**
  - *Weak:* Front: *"Does our new draft command sync to Cloud?"* / Back: *"No."*
  - *Strong:* Front: *"Why don't pending `rem` drafts sync to Cloud or appear in backups?"* / Back:
    *"Drafts are unapproved local operational state without scheduling data; a card enters sync and
    backup only after human acceptance."*
- **List dump → focused distinction (Statistics / Research)**
  - *Weak:* Front: *"List all differences between standard deviation and standard error."* / Back:
    *"Standard deviation measures spread in a sample or population, does not shrink to zero as N
    grows, while standard error is SD divided by sqrt(N) and measures precision of the sample mean
    estimate across repeated samples."*
  - *Strong:* Front: *"As sample size $n$ increases, how do sample standard deviation ($s$) and
    standard error of the mean ($\text{SE}$) behave differently?"* / Back: *"$s$ converges toward
    the population spread, while $\text{SE} = s/\sqrt{n}$ shrinks toward $0$ as the mean estimate
    becomes more precise."*
- **Passive definition → misconception / boundary probe (Machine Learning / Data)**
  - *Weak:* Front: *"What is data leakage during preprocessing?"* / Back: *"Using information from
    the test set when fitting preprocessing transforms."*
  - *Strong:* Front: *"Why does fitting a feature scaler on the full dataset before the train/test
    split invalidate evaluation?"* / Back: *"Test-set statistics (such as mean and variance) leak
    into training transforms, inflating validation scores relative to unseen data."*

## Importing Anki decks (`.apkg` / `.colpkg`)

When the user explicitly asks to import an Anki `.apkg` or `.colpkg` package, preview first and
then import:

```sh
rem import <path/to/deck.apkg> --dry-run --output json
rem import <path/to/deck.apkg> --output json
```

`rem import` converts Anki HTML to clean Markdown and preserves nested `::` decks, Cloze and
reversed cards, built-in Image Occlusion and Image Occlusion Enhanced cards, LaTeX math, images,
audio, and review history. Warn the user before running without `--dry-run` if the preview reports
`replaced` decks, because existing decks with the exact same name are overwritten.

## Explicit direct-card requests

Only when the user explicitly asks to bypass approval, use `rem card add` with the same deck
selection, learning-quality, card-writing, and dry-run rules. Note that `rem card add` inserts
single cards directly without automatic multi-card cloze sibling expansion—prefer `rem draft add`
for multi-cloze prompts so acceptance generates sibling cards cleanly. Dry-run the exact input
first, then write it without `--dry-run`. Require `version: 1` and `command: "card.add"` before
reporting `created` or the successful `duplicate` no-op. Directly created cards are scheduled
immediately and reach the sync server on the next `rem sync` or desktop sync when Cloud sync is
enabled.

Run `rem --help`, `rem deck create --help`, `rem media --help`, `rem draft add --help`,
`rem draft occlude --help`, `rem card add --help`, `rem card occlude --help`, or `rem import --help`
for the installed command reference. See the
[full CLI reference](https://github.com/shettyh/rem/blob/main/docs/cli.md) for schemas, errors, and
exit codes.
