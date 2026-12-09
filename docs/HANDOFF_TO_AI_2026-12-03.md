# Scenario 1 — data engineering handoff

**From:** Data engineering · **To:** AI engineering · **Date:** 3 Dec 2026
**Project:** `agentic-sales-515705` · `asia-south1`

Everything below is deployed and verified live, not planned. Three of the four
items from your 3 Dec note are in. One is declined with a reason. There is also
one **behavioural change that will break code that doesn't expect it** — see
§2.1 first.

---

## 1. What is now in the registries

### 1.1 `meta_selection_rule.params` — your item 1

All four rows set. R3 first went in with only `min_controls`, which we had
mistaken for the row already being complete — your `families` list was missing
and has now been added.

| Rule | `params` |
|---|---|
| R2 | `{"families":["Exclusivity loss","Competition","Gross-to-net","Contracts"]}` |
| R3 | `{"families":["Competition","Exclusivity loss"],"min_controls":1}` |
| R4 | `{"scope_types":["customer","channel"]}` |
| R5 | `{"families_to_methods":{"Launches":["M8"],"Absorption":["M9"],"FX":["M9"]}}` |

All family strings validate against `meta_hypothesis.family`. All scope strings
validate against the scope vocabulary.

Key vocabulary, recorded so it doesn't drift: `families` (array of family),
`scope_types` (array of scope type), `families_to_methods` (object,
family → array of `method_id`). Pre-existing keys: `min_controls` on R3,
`max_residual_share` and `max_rounds` on R6.

No routine in `engine_scn1` reads `meta_selection_rule` at all. These rows exist
only for your planner.

### 1.2 `meta_driver_tree` — mix children, your item 2

Nine rows added, three components × three metrics, all `sign = 1`,
`method_id = 'M2'`, levels mirroring where `mix` already sat:

| `metric_id` | `component_id` | `parent` | `level` |
|---|---|---|---|
| `net_sales` | `mix_molecule`, `mix_pack`, `mix_customer` | `mix` | 2 |
| `gm_pct` | `mix_molecule`, `mix_pack`, `mix_customer` | `mix` | 3 |
| `gross_profit` | `mix_molecule`, `mix_pack`, `mix_customer` | `mix` | 3 |

Tree is now 60 rows, 0 orphans.

**H1 and H2 still claim `mix`.** We did not re-point them at `mix_molecule`.
Instead R6 was reworded to give parent credit — see §1.2a, which is the fix for
the 48% unexplained you reported. Re-pointing H1/H2 would have left `mix_pack`
and `mix_customer` with no owning hypothesis and a permanent residual.

### 1.2a R6 now gives parent credit — this is the 48% fix

You were right and we were wrong. The live R6 text credited a hypothesis that
*"lists it … **or lists a child of it**"*. M2 contributes `mix_molecule`, and H1
and H2 list `mix` — its **parent**. The clause credits a child, not a parent, so
neither hypothesis explained any of the three children. We advised leaving
H1/H2 on `mix` for precisely the reason the text does not support.

R6's `condition` now reads *"lists it in `explains_components` (or lists a
**parent** of it, or a child of it, in `meta_driver_tree`)"*.

Rewording beats re-pointing H1/H2 at `mix_molecule`: one `mix` claim now covers
all three children, and `mix_pack` and `mix_customer` keep an owning hypothesis
instead of becoming permanent residual.

Nothing is needed from you beyond implementing parent credit as you proposed.
Worth knowing: **M2 is already writing the three children** — 12 rows each of
`mix_molecule`, `mix_pack` and `mix_customer`, alongside 31 legacy `mix` rows
from earlier runs — so the credit should flow as soon as your side reads the new
text, and the 48% should drop without any further registry work.

### 1.3 M2 callable — your item 4

`meta_method.status` for M2 is now `local_override`.

**R9's `condition` was reworded in the same change**, because the status flip
alone contradicted it. R9 said a hypothesis with no `live` method is recorded
not-tested / grade D. It now reads:

> No method in the hypothesis `method_ids` has status live or local_override in
> `meta_method` (amended 3 Dec 2026: a `local_override` method is callable on
> the AI methods service, not in BigQuery)

**M2's `endpoint` is still the placeholder** `https://<cloud-run-url>/m2-bridge`.
Send us the real URL and it's a one-line update. Same for M6, M10 and M12 —
**all four `cloud_run_python` endpoints are placeholders today.**

---

## 2. Behavioural changes — act on these

### 2.1 An unsupported scope now RAISES. It used to return nothing.

All nine procedures — `proc_checks`, `proc_m1_reconcile`, `proc_m3_gtn`,
`proc_m4_pareto`, `proc_m5_entry_event`, `proc_m7_contract`, `proc_m8_cohort`,
`proc_m9_cost_fx`, `proc_metric_value` — now read their own
`meta_method.supported_scopes` row before touching any data:

```sql
IF (SELECT COUNT(*) FROM meta_scn1.meta_method
    WHERE method_id = '<MID>'
      AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
  RAISE USING MESSAGE = FORMAT(
    '<MID> does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
    IFNULL(p_scope_type, 'NULL'));
END IF;
```

- It **fails closed** — a missing `meta_method` row raises too.
- A NULL `p_scope_type` is read as `portfolio`, matching `engine_scn1.in_scope`.
- It runs **before the idempotency DELETE**, so a refused call cannot
  half-destroy a prior run's findings. Verified: 0 rows written on refusal.

**What this means for your planner:** a scope the method doesn't support now
comes back as a **failed BigQuery job**, not an empty result set. Handle the
error as a refusal and record it as such — don't retry it, and don't let it
surface as "no drivers found".

### 2.2 `molecule_customer` is refused by every method right now

`supported_scopes` contains `molecule_customer` for **zero methods**. You asked
for it after the PoC demo, and until then every method refuses it with the
message above. This is the registry becoming authoritative, not a regression —
nothing had ever sent a pair scope (all 14 jobs mentioning it were ours).

When it lands it goes to **M1, M3, M4, M7 and CHECKS only**. See §3.

### 2.3 `supported_scopes` no longer overstates M5, M8 and M9

Also your catch. Every method had claimed all five scope types, so the guard
never fired for the three that needed it and they returned empty or
portfolio-wide results instead — your TC05 symptom, where M9's portfolio-wide
under-absorption was offered as a cause of one molecule's decline.

The honest sets come from each procedure's own `in_scope` arguments:

| Method | `supported_scopes` now | Why |
|---|---|---|
| M5, M8 | `portfolio, molecule, segment` | pass `(molecule_id, NULL, molecule_segment, NULL)` — a NULL customer axis makes `customer` and `channel` unsatisfiable |
| M9 | `portfolio` | reads `gold_plant_monthly` with no scope filter at all, calls `tvf_base(…, NULL, NULL)`, and labels its findings `portfolio` / `line: SITE/LINE` whatever was requested |

**This makes the guard a backstop, not the path.** Filter on `supported_scopes`
before you call — which you already do — and route a scope no method supports
through R9 / `proc_record_not_tested` for a graded D. A call that reaches the
guard fails the job instead of returning a finding.

Expect test expectations to shift: calls that previously "succeeded" with empty
or portfolio-wide output now refuse. TC05's H6 attribution disappears, which is
the intent.

### 2.4 `market_share` now refuses a customer or channel scope

`supported_scopes` is per-method; VALUE's problem was per-metric. VALUE is
correct at a customer scope for sales metrics and empty for `market_share`,
because `gold_market_monthly` has no customer column.

`meta_metric.allowed_dimensions` already recorded this correctly —
`market_share` is `month, analysis_period, molecule_id` — and **no routine read
the column.** `proc_metric_value` now carries a second guard that maps the scope
type to its dimension column and requires it:

```
VALUE market_share / customer  ->  Metric market_share has no customer dimension
VALUE market_share / molecule  ->  runs
VALUE net_sales    / customer  ->  runs
```

---

## 3. `molecule_customer` — your item 3, declined for now with the real reason

Our first reply to you said this needed a contract decision and nine procedure
rewrites. **That was wrong, and you were right.** For the record:

- `engine_scn1.in_scope` **already** implements `molecule_customer` with `|`,
  molecule first — its own description documents the contract.
- Every data-reading procedure routes scope through `in_scope`, directly or via
  `tvf_base`. Nobody hand-rolls a scope comparison. There is no parser to write.
- Your `CUS-W1` format is correct; our `CUST-003` example was not.

Verified live through `tvf_base`, FY24–FY26 net sales INR:

| Scope | Net sales |
|---|---|
| `portfolio` | 197.70 bn |
| `molecule` / `MOL-001` | 49.01 bn |
| `customer` / `CUS-W1` | 42.99 bn |
| `molecule_customer` / `MOL-001\|CUS-W1` | **10.19 bn** |

A proper intersection. A malformed id fails loud —
`('molecule_customer','MOL-001')` raises
*"scope_id for molecule_customer must be MOLECULE|CUSTOMER"* rather than
silently widening to the portfolio.

### 3.1 Why three methods can never support it

Three `in_scope` call sites pass **`NULL` for the customer axis**:

| Procedure | Panel |
|---|---|
| `proc_m5_entry_event` | market panel |
| `proc_m8_cohort` | cohort panel |
| `proc_metric_value` | second call site — the `market_share` branch |

Not an oversight: their source tables have no customer column at all.
`gold_market_monthly` is `month, analysis_period, molecule_id, market_units,
our_share_pct, n_competitors, market_price_index, months_since_entry`.
`gold_dim_molecule` is molecule-grain by definition.

At a pair scope `in_scope` then evaluates `molecule = X AND customer = NULL`
→ NULL → `IFNULL(…, FALSE)`. Proven:

```
in_scope('molecule_customer','MOL-001|CUS-W1','MOL-001',NULL,…) = FALSE
in_scope('molecule',         'MOL-001',       'MOL-001',NULL,…) = TRUE
```

Every row filtered out. Before the guard this returned an **empty result**; now
it refuses. That is the whole reason the guard was prioritised ahead of your
requested timing.

### 3.2 So R6's narrowing will stay partial

R6 takes its pairs from M4's loss cells, and **M4 will support the pair.** But
if that round then wants M5 for competition or M8 for launches on the same cell,
those will refuse — permanently, not pending work. Round 2's conclusions are
correspondingly narrower, and your planner should expect a refusal on a question
it considers supported.

### 3.3 M9 is a separate case

`proc_m9_cost_fx` reads `gold_plant_monthly` with **no scope filter whatsoever**
— `GROUP BY line_id`, no `in_scope` — and calls `tvf_base(…, NULL, NULL)`, so it
ignores the requested scope on the sales side too. Absorption is portfolio-wide
at *every* scope, not just the pair. The output is honest about it: those
findings write `scope = 'portfolio'` and `scope = 'line: SITE/LINE'` literally,
whatever was requested.

As of §2.3, **M9 declares `portfolio` only** and refuses anything narrower, so
this can no longer reach a finding that looks molecule-specific.

---

## 4. What we need from you

1. **The real M2 service URL**, and the URLs for M6, M10, M12 when they exist.
2. **The service account email your methods service runs as.** M2 has already
   written 202 rows to `gold_driver_findings` while `planned`. It needs an
   explicit grant on `gold_scn1`, and it must not be the agent's account. This
   is overdue on our side only because we don't have the identity.
3. **The `pp_basis` rule.** You said every M2 row carries one of two values. Our
   nine procedures all emit `pct_of_comparison_net_sales`, so one run's
   `drivers[]` now genuinely mixes bases. Which rows get which, and does the
   agent group by `pp_basis` before it adds anything?
4. **Write the three mix children instead of the `mix` row**, never alongside —
   R6 divides by the sum of `|contribution|` across all components, so a parent
   plus its children double-counts.
5. **Confirm RH1 came from the scenario brief, not `eval_scn1`.** That dataset
   must stay unreadable to the agent and methods accounts in every environment.
6. **The embedding account**, if it differs from the above — we owe it a write
   grant on `meta_scn1.meta_question`.

---

## 5. Still open on your side, as we understand it

- **The orchestrator, all of it.** `engine_scn1` has fifteen routines and none
  sequences anything; there are no scheduled queries. Matching, metric and scope
  resolution, the hypothesis plan, method-availability filtering, R1→R10 in
  `rule_order`, issuing the calls, composing the answer.
- **The 17 embeddings.** `embedding_text` has been populated and correct on all
  17 questions since 2 Dec. Current state: **17 empty vectors, 17 NULL
  `embedding_model`, 17 NULL `embedded_at`.** Nothing has been written yet. Note
  that the text must be filled before the vector or every row is instantly stale
  by integrity check (k) — that ordering is already right, so you're clear to go.
- **A similarity floor and a `no_match` refusal path.** Cosine similarity always
  returns a nearest neighbour, and no rule has a `no_match` trigger, so an
  unrecognised question still matches the least-unlike of the 17 and gets a full
  driver analysis.
- **The four `cloud_run_python` methods** — M2, M6, M10, M12. They don't execute
  in BigQuery, so they can't inherit an authorized routine's access; each needs
  its own gold grant.
- **Binding the eight arguments as `@parameters`**, and reading the routine from
  `meta_method.endpoint` switching on `runtime`.

---

## 6. Still open on ours

| Item | Note |
|---|---|
| `proc_metric_value` metric-level rule | VALUE is correct at a pair scope for sales metrics, empty for `market_share`. A scope-level guard can't express that |
| M11 and M13 endpoints | `meta_method` points at `engine_scn1.proc_m11_service` and `engine_scn1.m13_net_sales_forecast`. Neither exists — `engine_scn1` has no BQML models |
| Period discoverability | `tvf_entities()` returns 87 entities and zero periods; the calendar is in gold, which the agent can't read. You have no path to learn the period — tell us the shape you want |
| `meta_entity_alias` | 8 rows, all `customer`. No molecule aliases, so "Molecule L" never resolves to MOL-001 |
| Integrity check (k) | Stale-vector check is ours; it can't do useful work until vectors exist |
| Retention | 169 runs, 5,251 findings, growing on every test run, no policy |
| `molecule_customer` declaration | After the demo, for M1/M3/M4/M7/CHECKS |

---

## 7. Two facts worth knowing before the demo

**The engine was unexecutable for the agent until today.** `gold_scn1`
authorized only 6 of its 13 routines — all seven method procedures had lost
their grants. An authorized routine reads gold on its own grant, so without the
entry those seven only work for a caller who already holds gold rights. Every
call so far came from a human account with project-level access (1,087 CALL jobs,
0 failures), which is why nothing surfaced. It would have failed the first time
`ai-agent-scn1` ran a method. Repaired to 17 entries / 13 routines, and there is
now a checker that exits non-zero on drift.

**Coverage is thinner than the registry suggests.** 11 of 17 questions have ever
been exercised. 6 of the 17 have no hypotheses at all — correct for the `value`,
`data_quality` and `timing` types, but it means those six can only ever return a
metric value, never a driver analysis. Worth choosing demo questions
accordingly.

---

## Method registry as it stands

| Status | Count | Methods |
|---|---|---|
| `live` | 9 | CHECKS, M1, M3, M4, M5, M7, M8, M9, VALUE |
| `local_override` | 1 | M2 |
| `planned` | 6 | M6, M10, M11, M12, M13, M14 |

| Method | `supported_scopes` |
|---|---|
| CHECKS, M1, M3, M4, M7, VALUE | portfolio, molecule, customer, segment, channel |
| M5, M8 | portfolio, molecule, segment |
| M9 | portfolio |

Deployment record: `bigquery/migrations/2026-12-03_ai_asks_1_2_4.sql`,
`bigquery/migrations/2026-12-03_ai_reply_fixes.sql`, and
`bigquery/migrations/2026-12-03_supported_scopes_guard/` (part D of its README
covers the second pass, including a defect of ours: the guard first went in as
dead code in M3, M7 and M9 because the patcher mis-detected the end of their
DECLARE sections. Corrected and re-verified).
