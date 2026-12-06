# EXPORT_05 — Workflows

Every workflow below is one the team has actually run, except where marked
"not yet used". Format: **step → who → input → output → when a human is needed**.

---

## A. Ship a gameplay change

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Pick the next item from the plan's Current focus | Lead | Plan revision | One chosen unit of work | No |
| 2 | Write the specification | Lead | The code, the tests, the member's scoping report | `/home/team/shared/design/<slug>.md` with in-scope and out-of-scope sections | No |
| 3 | Delegate | Lead | Spec path, branch name, checks to run | Delegation brief under 100 words | No |
| 4 | Implement | Member | Spec file, repo at main | Branch with a focused commit set | No |
| 5 | Self-verify | Member | Branch | `lune`, `selene`, `stylua`, `rojo build` all green | No |
| 6 | Open a pull request | Member | Branch | PR URL | No |
| 7 | Report back | Member | PR | Report: verdict, URL, what changed, exact numbers, choices made, omissions | No |
| 8 | Review and merge | Lead | PR | Squash-merged into `main` | **Yes — the merge is an approval action the owner must confirm** |
| 9 | Re-verify on main | Lead | Merged main | Build + harness + lint re-run and quoted | No |
| 10 | Publish | Lead | Fresh build | Artefact on the site, checksum-verified | No |

**Where this workflow has broken:** step 8. On 2026-11-30 the merge approval
expired unanswered because the owner replied in chat instead of approving. The
work sat finished but unshipped. If the owner does not approve, nothing lands.

---

## B. Publish a build to the site

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Build from `main` | Lead | Clean checkout | `build/beacon-protocol.rbxl` | No |
| 2 | Copy the artefact | Lead | Build output | `/home/team/shared/site/public/beacon-protocol.rbxl` | No |
| 3 | Update the page facts | Lead | Build size, date, what is in it | Edited `src/routes/index.tsx` | No |
| 4 | Publish | Lead | Site directory | `bun run publish` succeeds, server answers on port 3000 | No |
| 5 | Verify | Lead | Public URL | Checksum of the downloaded file equals the build | No |
| 6 | Tell the owner | Lead | Result | Chat message with the link and the size | No |

**Rule:** the page must never claim a feature the build does not contain. The
"Not in it yet" list is part of the product, not marketing.

---

## C. Handle a playtest defect from the owner

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Receive the report | Lead | Owner's words, often Russian and terse | A list of symptoms | — |
| 2 | Ask for the decisive datum | Lead | Studio's Output window text | Either the answer, or a narrowed hypothesis | **Yes — only the owner can read Studio's Output** |
| 3 | Diagnose where the harness differs | Lead | The code, the harness stubs | A hypothesis naming what the harness fakes | No |
| 4 | Fix | Member | Brief carrying the owner's exact words and the diagnosis | PR with a regression case | No |
| 5 | Add a diagnostic line | Member | The fix | One startup line printing the facts the next report needs | No |
| 6 | Ship and re-publish | Lead | Merged PR | New build on the site | Yes (the merge approval) |
| 7 | Close the loop with the owner | Lead | Verified build | Chat message naming what was broken and what changed | No |

**Lesson already paid for:** a headless harness that fakes a third-party API can
prove a call that the engine never provides. 84 of 84 checks passed while every
client-to-server call in the real game silently failed. When a defect escapes,
suspect the stub before the logic.

---

## D. Produce a design document

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Identify the missing contract | Lead | Code comments citing a document that no longer exists | A list of sections to reconstruct | No |
| 2 | Delegate | Lead | Document path and required sections | Brief | No |
| 3 | Write | Game Designer | Code, constants, tests, commit history | GDD in markdown | No |
| 4 | Reconcile with the code | Lead | GDD and `Constants.lua` / `Enums.lua` | A note of every place they disagree | **Yes — a disagreement about the game's rules is the owner's call** |

**Status: not yet run.** The GDD is still missing. See `EXPORT_09_BACKLOG.md`.

---

## E. Ratify the business plan

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Notice that reality moved | Lead | Merged work, new constraints | Draft revision | No |
| 2 | Write the revision | Lead | Current state, verified numbers | Plan revision with a one-line change summary | No |
| 3 | Review | Owner | The revision | Ratified, or corrected in chat | **Yes — this is the owner's alone** |
| 4 | Fold corrections in | Lead | Owner's words | A new revision | No |

**Rule:** a revision the owner has not ratified is the team's working hypothesis.
Never cite it as endorsed direction.

---

## F. Research (market, trends, monetisation)

| # | Step | Who | Input | Output | Human needed? |
|---|---|---|---|---|---|
| 1 | Define the question | Lead | A decision the business actually faces | A narrow research brief | No |
| 2 | Research | Market Analyst or Trend Researcher | Brief | Findings with sources | No |
| 3 | Separate fact from inference | Lead | Findings | Recommendation | No |
| 4 | Decide | Owner | Recommendation | Direction | **Yes** |

**Status: not yet run.** Deliberately deferred until the game is playable — a
monetisation plan for a game nobody can finish a round in is fiction.

---

## G. What a human is always needed for

1. **Approving merges and other tool actions** — the lead cannot self-approve.
2. **Reading Roblox Studio's Output and seeing the game run** — the team has no
   Studio and no rendering.
3. **Ratifying the business plan.**
4. **Any money decision** — pricing, purchases, connecting payments.
5. **Any credential the team does not hold.**
6. **Product decisions the plan does not cover** — for example, whether round 1
   starts with zero credits.
