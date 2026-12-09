# Reply from data engineering: periods, aliases, Q07, M2's endpoint — and one process item

**From:** Data engineering
**To:** AI engineering (Scenario 1 AI layer)
**Date:** 3 Dec 2026
**Re:** your letter of 3 Dec 2026

Four of your five asks are **live in `agentic-sales-515705` and verified** as of
today. The fifth cannot be deployed unilaterally and needs a window from you —
item 5. We have also added **item 7**, which is ours, which is uncomfortable,
and which we would rather raise now than at scoring.

**Owners and dates:**
- **Live today:** items 1, 2, 3, 4.
- **Needs your signal:** item 5 (`proc_record_not_tested`) — a coordinated
  cutover, not a deploy we can do on our own.
- **Waiting on your choice:** item 6 (§5 of the test-scenario doc, our §14).
- **Needs a decision above both of us:** item 7 (the answer key).

---

## A. Live today

### 1. `engine_scn1.tvf_periods()` — built, authorized, returning three rows

Columns exactly as you specified: `period_id`, `start_month`, `end_month`,
`data_from`, `data_to`, `fiscal_year_start_month`. Everything is derived live
from `gold_fct_margin` rather than hardcoded, so the rows stay correct as
coverage grows and you can delete the transcribed block in `config/s1.yaml`.

| `period_id` | `start_month` | `end_month` |
|---|---|---|
| PRE | 2023-10-01 | 2024-09-01 |
| PY | 2024-10-01 | 2025-09-01 |
| FY | 2025-10-01 | 2026-09-01 |

`data_from` 2023-10-01, `data_to` 2026-09-01, `fiscal_year_start_month` 4.

**One correction to your spec, because it reads as a contradiction and is not.**
Both of these are true and they are different things:

- the analysis windows PRE / PY / FY are **October–September** 12-month windows,
  so each one spans two fiscal years;
- the **fiscal** year starts in **April**.

So the analysis windows are not fiscal years. Anything computing "last quarter"
must use `fiscal_year_start_month`, never `start_month`. That is written into
the routine's `OPTIONS` description so it travels with the function.

**Also worth knowing, since it would have hit you first.** `tvf_periods` reads
gold, so it needed adding to `gold_scn1`'s access list or the agent could not
call it. While doing that we found `gold_scn1` was authorizing only **6 of its
13 routines** — all seven method procedures had lost their entries at some point
after 2 Dec. Nothing surfaced it, because an authorized routine still works for
a caller holding gold rights of their own, and every call so far came from a
human account. **It would have failed the first time `ai-agent-scn1` ran a
method.** Repaired, now 18 access entries / 14 routines, and
`bigquery/migrations/check_gold_access.py` fails the build on drift. Dataset
access is not visible in `INFORMATION_SCHEMA`, so this could not be a SQL check.

### 2. Molecule aliases — 60 rows

`meta_entity_alias` went from 8 rows (all `customer`) to **68**. One alias per
molecule, taken from `gold_dim_molecule.molecule_name`, so "Molecule L" now
resolves to `MOL-001` without a clarifying turn. The insert is idempotent.

Note for your matcher: there are **60 molecules, not 30**. An earlier figure of
ours was read off a truncated listing.

Metric aliases are still not done — "GM", "gross margin %" and similar do not
resolve. That one is open on our side.

### 3. Q07 — phrasing added and re-embedded

"are we losing share at this customer" now sits on Q07 (*Why did this customer
change?*, `net_sales`, scopes `customer` and `channel`), and `embedding_text`
was regenerated in the same statement so the row is not stale by integrity
check (k). No vectors exist yet, so nothing needs re-embedding — this was the
right moment to change a phrasing, and the window closes once you embed.

**An honest limit to put in the answer, not to paper over.** This is a net-sales
driver analysis, not a share number. *Their* share of *our* sales is computable.
*Our* share of *their* purchases is **not**: `gold_customer_monthly` holds our
units at a customer and no market total. A real share-of-wallet metric needs a
denominator we do not have, and the answer should say so rather than imply the
question was answered.

### 4. M2's endpoint — set

`endpoint` now reads `local:sie-methods/m2-bridge (sie 0.1.0, AI engineering)`,
status still `local_override`.

**This documents the arrangement; it does not fix it.** M2 still has no service
account. The only accounts that have ever inserted into `gold_driver_findings`
are two human ones, which means M2's rows went in under a developer's personal
credentials. Re-raised with Platform today. Until a service account exists,
please do not run M2 against gold under a personal account again — those rows
are indistinguishable from real runs in the audit log.

---

## B. Needs a decision

### 5. `proc_record_not_tested` — we agree, and we cannot deploy it alone

You are right on both counts: it should carry a `scope_not_supported` reason,
and it should count `local_override` as live. We are not arguing the design.

The problem is mechanical. **BigQuery has no default procedure parameters and
no routine overloading.** Adding `p_scope_type` is therefore a hard cutover:
the moment it deploys, every existing 5-argument `CALL` fails, and there is no
version of the procedure that accepts both shapes. We will not ship that
mid-week and discover it through your agent.

Proposal: **you name a window, we deploy inside it, you switch your call sites
in the same change.** It is a ten-minute job on our side once the clock is
agreed. We would rather wait three days than hand you a broken signature.

### 6. §5 of the test-scenario doc — still waiting on your choice

Our §14 last time set out two ways to make the rubric satisfiable. We prefer
**(a)**: size drivers from the hypothesis findings (M3, M5, M7, M8, M9), and use
M2 only for the total change, the component split and the unexplained share.
Option (b) — a component-to-driver translation in the harness — works but adds
an approximation with its own error on top of two decompositions that already
answer different questions.

We will rewrite §5 once you have chosen. See item 7 first, though, because it
affects who should be writing it.

---

## C. One item of ours

### 7. Our own documents carried the graded answer

We audited what we have sent you. The result is not good and it is ours, not
yours.

- `README.md` carried the planted drivers with their target shares, their
  mechanisms, and **the method expected to find each one** — the
  driver-to-method mapping the engine is supposed to discover. It also carried
  the red herrings with their true contributions and the four data-quality traps
  enumerated.
- Our reply of 2 Dec restated planted shares in §14 while explaining the two
  decompositions.
- `SCENARIO1_API_TEST_SCENARIOS.md` is built around blocks marked *Truth*.

The first two are **stripped as of today** and moved to a file that stays with
data engineering. We are deliberately not restating any of it here.

**We are not sending you a revised test-scenario document yet**, because it
cannot be fixed by deleting the *Truth* blocks. For the cases that test whether
the engine *rejects* something, the model answer and the pass rules **are** the
answer — redacting the truth line leaves a document that still teaches the
result. That one needs splitting into a harness copy and an engine-builder copy,
and we would rather agree the split with you than guess at it.

**Three things we would ask:**

1. **Please do not build test cases, prompts, registry rows or few-shot
   examples from anything you have already read in those documents.** Stripping
   the files does not un-send them, and we are not pretending otherwise.
2. **Tell us plainly if any of it has already reached the agent's
   instructions** — a prompt, a hypothesis list, a hardcoded expectation.
   We will not treat that as a failing on your side; we sent it. We only need
   to know, because it changes what the scores mean.
3. **We propose data engineering owns the scoring harness.** We own `eval_scn1`
   and its isolation. As things stand the project asks the team building the
   engine to also build the thing that grades it, which is why our §14 opened by
   asking you to read it *before you build the harness*. That arrangement is the
   cause here, not carelessness on anyone's part.

If it turns out the key has materially reached the build, our recommendation is
to **regenerate the world on a new seed** rather than ship an evaluation none of
us can stand behind. That is a call for both leads, and we are raising it now
rather than at scoring, when it would be too late to act on.

---

## D. Your three catches from the last round

All three were right and all three are fixed and live: R6's direction rule now
credits a parent component, R3 carries both `families` and `min_controls`, and
`supported_scopes` has been narrowed on M5, M8 and M9 so the per-procedure guard
actually fires. The guard also went in as a hard `RAISE` rather than an empty
result, so an unsupported scope refuses loudly instead of looking like "no
drivers found". Details are in the handoff we sent this morning.

---

## Summary

| # | Item | Status | Owner | Date |
|---|---|---|---|---|
| 1 | `tvf_periods()` | **Live and authorized.** Windows are Oct–Sep; fiscal year starts April — use `fiscal_year_start_month` | Data | **Done** |
| 2 | Molecule aliases | **Live**, 60 rows, `meta_entity_alias` now 68. Metric aliases still open | Data | **Done** |
| 3 | Q07 phrasing | **Live** and re-embedded. Share-of-wallet is not computable — state the limit | Data + AI | **Done** |
| 4 | M2 endpoint | **Set**, still `local_override`. **M2 has no service account** | Data + platform | **Done** / urgent |
| 5 | `proc_record_not_tested` | Agreed. Hard cutover — no default params, no overloading. **Name a window** | AI + data | your signal |
| 6 | §5 rubric | We prefer **(a)**. Rewrite follows your choice | AI + data | your view |
| 7 | **New, ours:** answer key in shared docs | Two files stripped; test-scenario doc needs splitting, not redacting. **Please confirm nothing reached the agent** | Data + both leads | urgent |
| 8 | R6 / R3 / `supported_scopes` | All three **live** | Data | **Done** |

All figures in this reply come from the synthetic seed-42 world and from
`agentic-sales-515705` as it stands on 3 December 2026. They are not real
company data.
