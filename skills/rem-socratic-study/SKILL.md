---
name: rem-socratic-study
description: Guides active Socratic study sessions on source material, study notes, code, or existing rem cards to surface assumptions, misconceptions, and blind spots, then distills only the uncovered gaps into concise, source-grounded rem drafts. Use when the user asks to study, deeply understand, be quizzed on, stress-test their mental model of, or Socratically explore a topic with rem.
license: Apache-2.0
compatibility: Requires the rem CLI on PATH for deck lookup, card search, and draft proposals.
---

# rem Socratic study

Help the learner **understand before memorizing**. Use short, disciplined Socratic questioning to
expose hidden assumptions, fragile intuitions, and confusable distinctions—then turn **only the real
gaps uncovered** into atomic `rem` drafts for human approval.

Use only the public `rem` command. Do not edit SQLite files directly, and do not pretend to schedule
reviews or replace FSRS (`rem study`, Desktop, or iOS).

Respect write boundaries:
- If the user asked to study/quiz/explore *and* capture or save what they miss into `rem`, proposing
  local drafts at the end is authorized.
- If the user only asked to be quizzed or taught Socratically without mentioning saving cards, finish
  with a brief synthesis and **ask before writing drafts** to `rem`.
- Never use `rem card add` directly unless the user explicitly asks to bypass the draft inbox.

## Session workflow

### 1. Ground the session (before asking the first question)

Anchor on concrete material rather than abstract trivia:
- Use the source material already in context (paper, lecture notes, textbook excerpt, doc, or code).
- When the user wants to drill or deepen a topic already in `rem`, inspect decks and relevant cards
  first so your probes build on what they are already studying:

  ```sh
  rem deck list --output json
  rem card search "<topic>" --deck <deck-id> --output json
  ```

- Pick 2–4 high-leverage concepts to probe (core mechanism, key assumption/boundary, confusable
  contrast, or failure mode). Do **not** list them out upfront or lecture before probing.

### 2. Run a tight Socratic loop (typically 3–6 turns)

Follow these dialogue rules strictly:

- **One sharp question per turn.** Keep each turn to 2–4 sentences. Never stack multiple unrelated
  questions or turn a turn into a mini-essay.
- **Diagnose before explaining.** Start by asking the learner to predict an outcome, explain *why* a
  mechanism is needed, or trace a minimal concrete case.
- **Choose the highest-leverage next move from the learner's answer:**
  - *Correct and clear* → acknowledge briefly (1 line), mark it **solid** (do not capture a card for
    it), and either test a sharper **boundary / counterexample** or advance to the next concept.
  - *Vague or textbook-sounding* → test transfer with a 1-sentence concrete twist (*"Suppose X
    changes to Y—does your rule still hold?"*).
  - *Confident misconception* → use a minimal counterexample or contradiction so the learner sees
    where their assumption breaks, rather than immediately lecturing.
  - *Stuck or missing a prerequisite fact* → obey the **2-nudge ceiling**:
    1. First miss: give one concise hint or narrower sub-question without giving away the answer.
    2. Second miss—or if the learner says *"I don't know"* / *"just tell me"*—**explain crisply in
       2–4 sentences**, then ask a quick 1-sentence check to let them restate or apply it in their
       own words.
- **Never be pedantic or theatrical.** Be a calm, incisive study partner, not a riddle master.
- **Keep a quiet gap ledger** as you go:
  - **Solid:** explained or applied accurately on the first try → skip during capture.
  - **Uncovered gaps:** misconceptions refuted, boundary conditions missed, confusable distinctions,
    or genuine *"aha"* realizations → candidate drafts.

### 3. Synthesize and hand off uncovered gaps to `rem`

Stop when you have covered the target concepts, hit natural closure (usually 3–6 turns), or whenever
the learner asks to wrap up.

1. Give a brief **2–3 bullet recap**: what held up cleanly, and the specific gaps or mental-model
   shifts that surfaced.
2. Select **at most three** uncovered gaps to propose as `rem` drafts. **Zero drafts is valid and
   preferred** when the learner already demonstrated solid mastery. Never generate filler cards for
   things they nailed effortlessly.
3. If writing drafts was not explicitly authorized upfront, show the proposed gap targets and ask if
   they want them added as `rem` drafts (and confirm the target deck if ambiguous).
4. Once authorized, check existing cards/drafts (`rem card search`, `rem draft list --output json`)
   to avoid near-duplicates, then dry-run and submit via `rem draft add`:

   ```sh
   rem draft add --deck <deck-id> --producer <agent-name> \
     --input-json - --dry-run --output json <<'JSON'
   [{
     "front": "...",
     "back": "...",
     "tags": ["..."],
     "rationale": "Guards against the misconception surfaced in study that ...",
     "sources": [{"locator": "path/or/url", "label": "Optional label"}]
   }]
   JSON
   ```

   Submit the exact same JSON without `--dry-run`. Trust the result only when the command exits
   successfully with JSON `version: 1` and `command: "draft.add"`. Remind the learner that drafts
   wait in **Drafts** (`rem draft review` or Desktop) and are not scheduled or synced until accepted.

## Translating Socratic insights into FSRS cards

**Dialogue is multi-turn; flashcards are not.** Never turn an open-ended Socratic question (*"What
do you think happens if...?"*) into a card. Distill each uncovered gap into a single-shot,
unambiguously gradable card:

- **One atomic gap per card**, passing the **3-month / 5-second test** (zero chat context needed,
  recalled in a few seconds, unmistakably *Again* vs *Good*).
- **Self-contained fronts (1–2 sentences):** name the domain/concept explicitly—never write *"earlier
  you guessed"* or *"in our example"*.
- **Answer-first backs (1–2 sentences, one formula/command, or ≤6-line snippet):** lead with the
  recall target; put *"why it matters / what misconception it guards against"* in `rationale`.
- **Use the learner's own "aha" framing** whenever it is accurate and tighter than textbook prose.
- **High-leverage post-Socratic shapes:**
  - *Misconception refutation:* *"Why doesn't [plausible shortcut] work for X?"*
  - *Boundary / assumption:* *"When does [rule/heuristic X] break down?"*
  - *Minimal-case prediction:* *"Given [short concrete setup], what happens and why?"*
  - *Distinction:* *"How do you distinguish X from Y?"*
- **Keep formatting clean** across Desktop, iOS, and `rem study` (plain Markdown, `$...$` math or
  `{{c1::cloze}}` only when it genuinely helps, no wide tables or `#` heading fronts). If the
  `rem-card-capture` skill is also available, follow its full formatting, media, and Image Occlusion
  rules when needed.

## Calibration example (dialogue → card)

- **Dialogue moment:** Studying database isolation, the learner predicts that snapshot isolation
  prevents write skew because both transactions read a consistent snapshot. You counter with two
  on-call doctors checking `COUNT(*) >= 2` concurrently and each taking themselves off shift. The
  learner realizes snapshot reads don't conflict when each transaction updates a *different* row.
- **Resulting draft (not a transcript—a crisp standalone card):**
  - *Front:* *"Why can write skew occur under snapshot isolation even though each transaction sees a
    consistent snapshot?"*
  - *Back:* *"Two concurrent transactions read overlapping state and then update disjoint rows, so
    first-committer-wins detects no write-write conflict even though their combined commits break an
    invariant."*
  - *Rationale:* *"Guards against assuming consistent snapshot reads prevent cross-row invariant
    violations."*

Run `rem --help`, `rem deck list --help`, `rem card search --help`, or `rem draft add --help` for
installed flags. See the [full CLI reference](https://github.com/shettyh/rem/blob/main/docs/cli.md)
for schemas, errors, and exit codes.
