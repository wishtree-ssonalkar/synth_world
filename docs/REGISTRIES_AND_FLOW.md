# Registries and Flow — a working reference for AI engineering

**Scenario 1 · `agentic-sales-515705` · `asia-south1` · verified 2–3 Dec 2026**

Everything below was read out of the live project, not from the design docs. Where the two disagree, this file is the one that was checked.

Companion diagrams: `docs/registry-answer-flow.html`, `docs/losing-share-trace.html`.

---

## 1. Read this first: the access model

The agent service account `ai-agent-scn1` holds:

| Grant | Scope | Purpose |
|---|---|---|
| `roles/bigquery.jobUser` | project | start a query job at all |
| `roles/bigquery.dataViewer` | `engine_scn1` | **call** the routines |
| `roles/bigquery.dataViewer` | `meta_scn1` | read the registries |
| `roles/bigquery.dataEditor` | `meta_scn1.meta_feedback` | write analyst feedback |
| — | `gold_scn1` | **nothing** |
| — | `eval_scn1` | **nothing, in every environment** |

The agent cannot read a single row of gold. It reaches gold only by calling an **authorized routine** — a routine listed in `gold_scn1`'s own access list, which carries the grant itself. **18 routines are authorized; the dataset has 22 access entries in total** (`tvf_periods` joined on 3 Dec; `proc_record_not_tested_with_scope`, `proc_m11_service`, `proc_m14_exit` and `proc_m15_business_unit` on 10 Dec).

> **This broke silently once, and it is worth understanding why.** On 3 Dec `gold_scn1` was found authorizing only **6** of its 13 routines — all seven method procedures had lost their entries at some point after 2 Dec. Nothing surfaced it, because an authorized routine still works for a caller who holds gold rights of their own, and every call so far came from a human account with project-level access (1,087 `CALL` jobs, 0 failures). It would have failed the first time `ai-agent-scn1` ran a method. Repaired the same day, and `bigquery/migrations/check_gold_access.py` now compares the live list against the expected set — 14 routines since `tvf_periods` joined — and exits non-zero on drift. Run it after anything that creates or replaces a routine — dataset access is not visible in `INFORMATION_SCHEMA`, so this cannot be a SQL check.

Two consequences worth internalising:

- The agent cannot produce a number outside a method. There is no path to `gold_fct_margin` that doesn't go through a procedure that writes its own audit row.
- `eval_scn1` (the answer key) is unreachable from every path. That isolation is what makes evaluation meaningful; do not add a grant to it for convenience.

**One exception.** M2's `runtime` is `cloud_run_python`, so it executes outside BigQuery and cannot hide behind an authorized routine. It needs its own service account with direct gold access — the only component that does.

**It does not have one.** Only two accounts have ever inserted into `gold_driver_findings`, and both are human — 1,481 jobs and 85. So M2's **386 rows across 50 runs** in the governed table went in under a developer's personal credentials. There is no identity to grant, which is why this has stayed open: it is a Platform task to create one, not a question we can answer by asking.

Its status became `local_override` on 3 Dec and the endpoint now reads `local:sie-methods/m2-bridge (sie 0.1.0, AI engineering)` — the methods service runs locally until Cloud Run is enabled. That documents the arrangement; it does not fix it. M6, M10 and M12 still carry `https://<cloud-run-url>/…` placeholders.

---

## 2. The eleven registries

All in `meta_scn1`. The agent reads these directly.

### 2.1 `meta_question` — 17 rows

The entry point. One row per question the engine can answer.

```
question_id, question_text, example_phrasings, metric_id, default_comparison,
allowed_scope_types, answer_type, status, version,
embedding_text, embedding, embedding_model, embedded_at, method_ids
```

`answer_type` is your intent taxonomy, and it already exists:

| `answer_type` | Count | Questions |
|---|---|---|
| `driver_analysis` | 10 | Q01–Q10 |
| `value` | 3 | Q15, Q16, Q17 |
| `classification` | 2 | Q11, Q12 |
| `data_quality` | 1 | Q14 |
| `timing` | 1 | Q13 |

Q15–Q17 are **templates** (`What was <metric> in <period>?`). With 12 metrics × 6 scope types × any period, those three rows already cover hundreds of value questions. Scale that by adding rows to `meta_metric`, never to `meta_question`.

**Embedding state:** `embedding_text` is populated on all 17 rows as of 2 Dec — question text followed by every phrasing, pipe-separated. `embedding_model` and `embedded_at` are **NULL on all 17**, and `embedding` is an **empty array on all 17**. Nothing has written them; the pipeline account doesn't exist.

> A trap worth knowing: `embedding` is a `REPEATED` field, so it is **never NULL** — BigQuery returns an empty array instead. `COUNTIF(embedding IS NULL)` returns 0 whether or not a single vector has been written, which reads as "all populated". Test with `ARRAY_LENGTH(embedding) = 0`.

```
Q10.embedding_text =
  "Why did market share change? | why are we losing share | share drop"
```

Fill `embedding_text` **before** embedding, never after — otherwise every row is instantly stale by integrity check (k). That ordering is already correct today.

### 2.2 `meta_metric` — 12 rows

Turns a metric name into executable arithmetic and a table.

```
metric_id, name, description, formula_sql, unit, display_unit,
gold_table, allowed_dimensions, good_direction, version
```

`cc_gm_pct_revenue_only`, `chargeback_rate`, `gm_pct`, `gross_profit`, `gross_sales`, `gtn_pct`, `market_share`, `net_price_per_dose`, `net_sales`, `run_rate_gm_pct`, `unit_cost`, `units`

Example:

```
metric_id          market_share
formula_sql        100 * SUM(our_share_pct / 100 * market_units) / SUM(market_units)
gold_table         gold_market_monthly
unit / display     pct / %
good_direction     up
allowed_dimensions month, analysis_period, molecule_id
```

Note the formula is **units-weighted**, not `AVG(our_share_pct)`. The registry is what prevents that mistake. `good_direction` is how the engine knows a fall is bad news without being told — it drives wording, not arithmetic.

**`allowed_dimensions` became enforced on 3 Dec**, in `proc_metric_value` only. Look again at `market_share` above: `month, analysis_period, molecule_id` — no `customer_id`, because `gold_market_monthly` has no customer column. Before the guard, asking for `market_share` at a customer scope returned an empty result rather than a refusal. Now:

```
VALUE market_share / customer  ->  raises "Metric market_share has no customer dimension"
VALUE market_share / molecule  ->  runs
VALUE net_sales    / customer  ->  runs
```

This is per-**metric**, and deliberately separate from `meta_method.supported_scopes`, which is per-**method**. VALUE is correct at a customer scope for every sales metric and wrong only for `market_share`, which no method-level column can express.

### 2.3 `meta_hypothesis` — 12 rows (H1–H12)

The candidate explanations. Each is a **falsifiable claim with thresholds**, which is why these cannot be model-generated.

```
hypothesis_id, family, statement, explains_components, required_tables,
method_ids, support_rule, contradict_rule, params, default_nature,
expected_duration, prior, data_available, status, source, owner,
version, valid_from, valid_to
```

`params` is JSON and holds the thresholds the verdict turns on:

```jsonc
// H1 — Exclusivity loss
{"min_price_drop_pct": 10, "min_units_drop_pct": 20, "no_step_band_pct": 2}
// H2 — Competition
{"min_price_drop_pct": 5, "min_gap_vs_control_pp": 3,
 "max_pre_trend_drop_pct": 2, "window_months": 6}
```

**These are read by the procedure at run time, not passed as arguments.** Changing a threshold is an `UPDATE` and the next run picks it up. Your orchestrator cannot override one and there is no argument to try.

### 2.4 `meta_hypothesis_question` — 64 rows

Join table: `hypothesis_id, question_id, role`. It links **12 hypotheses to 11 questions** — so 6 of the 17 questions have no hypotheses at all, which is correct: the `value`, `data_quality` and `timing` questions are answered by a method directly, not by testing explanations.

Adding a new "why" question is **one row here**, provided the hypothesis and method already exist. This is the cheap growth path.

### 2.5 `meta_method` — 17 rows

```
method_id, name, runtime, endpoint, input_tables, output_table, params,
max_confidence, min_data_rule, slice, status, version, supported_scopes
```

| Method | Runtime | Status | Endpoint |
|---|---|---|---|
| `CHECKS` | bigquery_sql | **live** | `engine_scn1.proc_checks` |
| `M1` | bigquery_sql | **live** | `engine_scn1.proc_m1_reconcile` |
| `M3` | bigquery_sql | **live** | `engine_scn1.proc_m3_gtn` |
| `M4` | bigquery_sql | **live** | `engine_scn1.proc_m4_pareto` |
| `M5` | bigquery_sql | **live** | `engine_scn1.proc_m5_entry_event` |
| `M7` | bigquery_sql | **live** | `engine_scn1.proc_m7_contract` |
| `M8` | bigquery_sql | **live** | `engine_scn1.proc_m8_cohort` |
| `M9` | bigquery_sql | **live** | `engine_scn1.proc_m9_cost_fx` |
| `VALUE` | bigquery_sql | **live** | `engine_scn1.proc_metric_value` |
| `M2` | cloud_run_python | **local_override** | `local:sie-methods/m2-bridge (sie 0.1.0, AI engineering)` |
| `M6` | cloud_run_python | planned | `https://<cloud-run-url>/m6-did` *(placeholder)* |
| `M10` | cloud_run_python | planned | `https://<cloud-run-url>/m10-changepoint` *(placeholder)* |
| `M11` | bigquery_sql | **live** | `engine_scn1.proc_m11_service` |
| `M12` | cloud_run_python | planned | `https://<cloud-run-url>/m12-whatif` *(placeholder)* |
| `M13` | bigquery_ml | planned | `engine_scn1.m13_net_sales_forecast` *(does not exist — `engine_scn1` holds no BQML models)* |
| `M14` | bigquery_sql | **live** | `engine_scn1.proc_m14_exit` |
| `M15` | bigquery_sql | **live** | `engine_scn1.proc_m15_business_unit` (added 10 Dec, for H8) |

**12 live, 1 `local_override`, 4 planned.**

`local_override` arrived on 3 Dec for M2: callable on the AI methods service, not in BigQuery. **R9's `condition` was reworded in the same change**, because it had said a hypothesis with no `live` method is recorded not-tested — which would have made M2 uncallable by the registry's own words. One piece of drift is knowingly left: `engine_scn1.proc_record_not_tested` still builds its guard with `WHERE m.status = 'live'`, so it no longer counts M2. That guard only raises to block a wrongly recorded grade D, and no hypothesis is affected today — H1 (M2, M5) and H7 (M9, M2) each pair M2 with a live method (H8 moved to M15 on 10 Dec). It needs patching before any hypothesis becomes M2-only. `proc_record_not_tested_with_scope` counts `local_override` as callable since 10 Dec.

`endpoint` is polymorphic and is the mapping you should use — a routine path for `bigquery_sql` / `bigquery_ml`, an HTTP URL for `cloud_run_python`, NULL for `none`. **Do not hardcode `M5 → proc_m5_entry_event`.** Read `endpoint`, switch on `runtime`.

`min_data_rule` is English prose (*"sales in the 6 months before and after entry"*). No agent can evaluate it. Treat it as a comment, not a gate, until someone makes it machine-readable.

**`supported_scopes` is enforced as of 3 Dec.** All nine procedures read their own row before touching any data:

```sql
IF (SELECT COUNT(*) FROM meta_scn1.meta_method
    WHERE method_id = '<MID>'
      AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
  RAISE USING MESSAGE = FORMAT(
    '<MID> does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
    IFNULL(p_scope_type, 'NULL'));
END IF;
```

It fails closed — a missing `meta_method` row raises too — and runs **before the idempotency DELETE**, so a refused call cannot half-destroy a prior run's findings.

The column was also narrowed the same day, because every method had claimed all five scope types and the guard can only refuse what the registry doesn't claim:

| Method | `supported_scopes` | Why |
|---|---|---|
| CHECKS, M1, M3, M4, M7, VALUE | portfolio, molecule, customer, segment, channel | pass a real `customer_id` to `in_scope` |
| M5, M8 | portfolio, molecule, segment | pass `(molecule_id, **NULL**, molecule_segment, NULL)` — their market and cohort panels come from `gold_market_monthly` / `gold_dim_molecule`, which have no customer column, so `customer` and `channel` are unsatisfiable |
| M9 | portfolio | reads `gold_plant_monthly` with **no scope filter at all** and calls `tvf_base(…, NULL, NULL)`; labels its own findings `portfolio` / `line: SITE/LINE` whatever was requested |

**Two consequences for the orchestrator.** First, the guard is a backstop, not the path: filter on `supported_scopes` before calling, and route a scope no method supports through R9 for a graded D — a call that reaches the guard fails the job instead of producing a finding. Second, `molecule_customer` is in **no** method's `supported_scopes`, so every method currently refuses it; see §8.

### 2.6 `meta_selection_rule` — 10 rows

Evaluated in `rule_order`. These decide what runs, in what order, and what happens when something can't.

```
rule_id, rule_order, trigger, condition, action, method_ids, params, status
```

| Rule | Trigger | What it does |
|---|---|---|
| R1 | `always` | Every driver-analysis question: run M1, M2, M4 first; stop if C6 fires |
| R2 | `hypothesis_family` | A price hypothesis is in the plan → run **M3 before M5 or M7** |
| R3 | `hypothesis_family` | Competitor activity → run M5; add M6 when controls exist |
| R4 | `scope_type` | Scope is customer or channel → run M7 and check C2 |
| R5 | `hypothesis_family` | Launches / absorption / FX → M8, M9, keeping FX separate |
| R6 | `residual` | Unexplained share > 10% → new round on the largest M4 loss cells |
| R7 | `decision` | Finding feeds a large decision → also run the M12 what-if |
| R8 | `no_data` | `data_available = FALSE` → `proc_record_not_tested(…, 'no_data')`, grade D |
| R9 | `no_live_method` | No method with status **live or `local_override`** → `proc_record_not_tested(…, 'no_live_method')`, grade D |
| R10 | `verdict_direction` | A supported hypothesis pointing the opposite way is an **offset, not a driver** |

**`params` is populated on R2–R6 as of 3 Dec.** Nothing in `engine_scn1` reads `meta_selection_rule` at all — these rows exist only for the orchestrator.

```jsonc
R2 {"families":["Exclusivity loss","Competition","Gross-to-net","Contracts"]}
R3 {"families":["Competition","Exclusivity loss"], "min_controls":1}
R4 {"scope_types":["customer","channel"]}
R5 {"families_to_methods":{"Launches":["M8"],"Absorption":["M9"],"FX":["M9"]}}
R6 {"max_residual_share":0.10, "max_rounds":3}
```

Key vocabulary, so it doesn't drift: `families` (array of `meta_hypothesis.family`), `scope_types` (array of scope type), `families_to_methods` (object, family → array of `method_id`), plus `min_controls`, `max_residual_share` and `max_rounds`.

Second rounds appear in the data as a `-r2` suffix on `run_id`.

**R6 gained parent credit on 3 Dec, and this one mattered.** The clause reads *"a component is explained when a supported hypothesis lists it in `explains_components` (or lists a **parent** of it, or a child of it, in `meta_driver_tree`)"*. The parent half is new. Before it, M2 contributed `mix_molecule` while H1 and H2 listed `mix` — its parent — and the clause credited only a *child*, so neither hypothesis explained any of the three mix children and margin runs reported **48% unexplained**. Rewording was chosen over re-pointing H1/H2 at `mix_molecule`, which would have orphaned `mix_pack` and `mix_customer` permanently.

**R8 and R9 are what make the engine honest.** Since 10 Dec every hypothesis has data and a live method, so neither fires today; at a scope a method does not support, the cause is recorded with `proc_record_not_tested_with_scope(…, 'scope_not_supported', scope_type)`. A hypothesis that can't be tested produces a visible grade-D row explaining why — never a silent omission. Implement these; don't shortcut them.

**There is no `no_match` trigger.** See §8.

### 2.7 `meta_check` — 6 rows (C1–C6)

```
check_id, name, rule, params, applies_to_questions, action,
cap_grade, protects_against, run_by, status
```

`action` is the contract: `stop` | `exclude` | `cap_grade`. The five that apply to Q10:

| Check | Protects against | Action | Enforced by |
|---|---|---|---|
| C6 | Explaining a number that doesn't tie to the books | **stop** | `proc_m1_reconcile` |
| C4 | A seasonal dip read as a real decline | **stop** | every procedure rejects non-YoY |
| C2 | Wholesaler destocking read as lost share | exclude | `proc_checks` |
| C3 | A competitor launch in a medicine we don't sell | exclude | built into `gold_dim_molecule` |
| C5 | Estimated numbers presented as firm | cap grade **B** | `proc_checks` |

### 2.8 `meta_driver_tree` — 60 rows

```
metric_id, component_id, component_name, parent_component_id, level, sign, method_id
```

Only three metrics have a tree:

| Metric | Components | Max level |
|---|---|---|
| `gm_pct` | 23 | 3 |
| `gross_profit` | 23 | 3 |
| `net_sales` | 14 | 2 |

`net_sales` tree:

```
level 1   volume (M2) · list_price (M2) · mix (M2) · gtn (M3, sign −1) · fx (M9)
level 2   under gtn     chargebacks · rebates · returns · admin_fees   (all M3, sign −1)
          under volume  market_size (M5) · share (M5)
          under mix     mix_molecule · mix_pack · mix_customer         (all M2, sign +1)
```

**The three `mix` children were added 3 Dec** — one set per metric, nine rows, at level 2 under `net_sales` and level 3 under `gm_pct` and `gross_profit`. Tree integrity: 60 rows, 0 orphaned `parent_component_id`.

M2 writes the three children **instead of** the `mix` row, never alongside — R6 divides by the sum of `|contribution|` across all components, so a parent plus its children double-counts. 31 legacy `mix` rows from earlier runs remain in the findings table.

**`market_share` has no tree of its own, and that is correct.** Share is not decomposed arithmetically; it is explained by competing hypotheses tested against evidence. `share` appears as a *component* at level 2 under `volume`, with method M5. Don't file this as a gap.

### 2.9 `meta_entity_alias` — 68 rows

```
entity_type, entity_id, alias, note, added_by, added_at
```

| `entity_type` | Rows |
|---|---|
| `molecule` | 60 — added 3 Dec, one per molecule |
| `customer` | 8 |

**Molecule aliases landed 3 Dec**, taken from `gold_dim_molecule.molecule_name`: `MOL-001` → "Molecule L", the other 59 → "Synthamol-NN". "Molecule L" now resolves without a clarifying turn.

Note there are **60 molecules**, not 30 — easy to undercount off a truncated listing.

**Metric aliases live in a separate table, `meta_metric_alias`** (`bigquery/migrations/2026-12-10_meta_metric_alias.sql`, applied 10 Dec): 22 short names such as "GM", "gross margin %", "GTN", "GP" mapped to their `metric_id`. Kept out of `meta_entity_alias` on purpose: those rows are scope filters checked against `tvf_entities()`, and metrics are not scopes. Integrity checks (l)–(n) guard it.

### 2.10 `meta_table_catalog` — 10 rows, all `layer = gold`

```
table_name, layer, grain, primary_key, description,
refresh_schedule, last_refreshed, used_by_methods, owner
```

Documentation of the gold layer. Useful for grounding, not on the hot path.

### 2.11 `meta_feedback` — 0 rows

```
feedback_id, run_id, finding_id, question_id, hypothesis_id, decision,
reason_code, comment, prior_adjustment, user_id, created_at
```

The only table the agent may write. It held one test row carrying `prior_adjustment: -0.2` on H4; that row was deleted on 3 Dec after confirming **nothing consumes this table** — no routine in `engine_scn1` references `meta_feedback` or `prior_adjustment`, and no selection rule mentions feedback or a prior. The table is empty, not dropped: the agent holds `dataEditor` on it.

So feedback is currently write-only. If you intend `prior_adjustment` to influence hypothesis selection, that is a rule and a reader that do not exist yet — tell us the shape and we'll add both.

---

## 3. The flow, stage by stage

Stages 1–5 read the rulebook only and touch **no business data**. They produce an ordered list of calls.

| Stage | Reads | Produces |
|---|---|---|
| **1 Match** | `meta_question`: `embedding`, `embedding_text`, `example_phrasings` | `question_id` |
| **2 Resolve** | `meta_question`: `metric_id`, `default_comparison`, `allowed_scope_types`<br>`meta_metric`: `formula_sql`, `gold_table`<br>`tvf_entities()` / `meta_entity_alias` | `metric_id`, `scope_type`, `scope_id`, `comparison`, period |
| **3 Plan** | `meta_hypothesis_question`: `role`<br>`meta_hypothesis`: `prior`, `method_ids`, `data_available` | candidate hypotheses |
| **4 Filter** | `meta_method`: `status`, `runtime`, `endpoint` | testable set + not-tested set |
| **5 Order** | `meta_selection_rule`: R1–R10<br>`meta_check`: `action`, `cap_grade` | ordered call list, grade caps, stop conditions |
| **6 Execute** | — | rows in `gold_driver_findings` |
| **7 Answer** | `engine_scn1.tvf_findings(run_id)` | graded prose |

---

## 4. The call contract

All seven method procedures share **one signature**. That uniformity is deliberate — one code path, no per-method branching.

```sql
proc_<name>(
  p_run_id       STRING,
  p_question_id  STRING,
  p_metric_id    STRING,
  p_period_start DATE,
  p_period_end   DATE,
  p_comparison   STRING,
  p_scope_type   STRING,
  p_scope_id     STRING )
```

Where each value comes from:

| Argument | Source | Constraint |
|---|---|---|
| `p_run_id` | **you generate it** | `run-YYYYMMDD-<hex>`; `-r2` for R6 second rounds |
| `p_question_id` | stage 1 | must exist in `meta_question` |
| `p_metric_id` | `meta_question.metric_id` | not a free choice |
| `p_period_start` | period resolution | **month-start** date |
| `p_period_end` | period resolution | **month-start** date — see below |
| `p_comparison` | `meta_question.default_comparison` | **only `'YoY'`** is accepted |
| `p_scope_type` | `meta_question.allowed_scope_types` | one of six; `NULL` means portfolio |
| `p_scope_id` | `tvf_entities()` | `'ALL'` or `NULL` for portfolio |

Other signatures:

```sql
proc_record_not_tested(p_run_id, p_question_id, p_metric_id, p_hypothesis_id, p_reason)  -- 5 args
proc_record_not_tested_with_scope(p_run_id, p_question_id, p_metric_id, p_hypothesis_id, p_reason, p_scope_type)  -- 6 args, live 10 Dec
tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id)                          -- 4
tvf_findings(p_run_id)                                                                    -- 1
tvf_entities()                                                                            -- 0
tvf_periods()                                                                             -- 0
```

**`tvf_periods()` is how you resolve a period.** Added 3 Dec and authorized on gold. One row per analysis window:

| `period_id` | `start_month` | `end_month` |
|---|---|---|
| PRE | 2023-10-01 | 2024-09-01 |
| PY | 2024-10-01 | 2025-09-01 |
| FY | 2025-10-01 | 2026-09-01 |

plus `data_from` 2023-10-01, `data_to` 2026-09-01 (the latest complete month) and `fiscal_year_start_month` 4, repeated on every row. All derived live from `gold_fct_margin`, so the rows track coverage as it grows.

**Read this carefully, because it looks self-contradictory and isn't.** The analysis windows are **October–September**, so each one spans two fiscal years. The **fiscal year starts in April** — FY27 Q1 is 2026-04 to 2026-06. Compute a fiscal quarter from `fiscal_year_start_month`, never from a window boundary.

`proc_record_not_tested` is still 5 args. The agreed `scope_not_supported` reason and sixth input `p_scope_type` are live (10 Dec) as a **separate procedure, `proc_record_not_tested_with_scope`** (`bigquery/migrations/2026-12-10_proc_record_not_tested_with_scope.sql`), authorized on gold. BigQuery has no default parameters and no overloading, so a sixth input on the old procedure would break every existing call; a separately named procedure avoids the coordinated cutover. The old 5-arg procedure stays unchanged until the agent has moved to `proc_record_not_tested_with_scope`.

### Conventions that matter

**`p_period_end` is a month-start, not a month-end.** 3,270 existing findings use `2026-09-01`. Both work, because `gold_fct_margin.month` holds month-start dates and the filter is `BETWEEN`. But the two produce **different `period_scope` labels**, and that label is how runs get grouped and compared. Use month-start.

**The comparison window is not a parameter.** It is derived inside every procedure as exactly minus 12 months:

```sql
DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
```

**A NULL scope means portfolio.** Verified: `in_scope(NULL, NULL, …)` returns `TRUE`. Existing calls pass `NULL, NULL` rather than `'portfolio', 'ALL'`. Both guards treat a NULL `p_scope_type` as `portfolio`, matching this.

**Two guards now run before any data access**, in this order, and both raise:

1. **`supported_scopes`** — per method, in all nine procedures (§2.5).
2. **`allowed_dimensions`** — per metric, in `proc_metric_value` only (§2.2).

Then the pre-existing **BR-34 check** rejects any `p_comparison` other than `'YoY'`.

So three distinct refusals can come back from a call that looks well-formed. All three arrive as a **failed BigQuery job**, not an empty result set — handle the exception as a refusal and record it, rather than letting it surface as "no drivers found".

**`molecule_customer` is a valid scope type in the SQL but no method declares it.** `engine_scn1.in_scope` implements it — `scope_id` as `MOLECULE|CUSTOMER`, molecule first — and it works end to end through `tvf_base`. Verified on FY24–FY26 net sales INR: portfolio 197.70bn, molecule `MOL-001` 49.01bn, customer `CUS-W1` 42.99bn, pair `MOL-001|CUS-W1` **10.19bn** — a proper intersection. A malformed id raises rather than widening to the portfolio. It is nonetheless refused by every method today, pending the declaration described in §8.

**Bind the eight values as `@parameters`, never by string formatting.** `scope_id` derives from user text, and this service account can write to the governed findings table.

```python
row = methods[m]                                   # from meta_method
if row["runtime"] == "bigquery_sql":
    sql = f"CALL {row['endpoint']}(@run_id, @question_id, @metric_id, " \
          f"@period_start, @period_end, @comparison, @scope_type, @scope_id)"
    client.query(sql, job_config=cfg_with_params).result()
elif row["runtime"] == "cloud_run_python":
    requests.post(row["endpoint"], json=payload, timeout=...)
```

Only `endpoint` is interpolated, and it comes from a closed registry set — never from user text.

---

## 5. What happens when BigQuery receives the CALL

1. Resolve the routine. 2. Authorize the caller on `engine_scn1` (not on gold). 3. Bind and **type-check** the parameters against the declared signature — a type mismatch fails here, having read nothing. 4. Execute the body as a **script**.

One `CALL` becomes a parent `SCRIPT` job plus **one child job per statement**. From a real run:

```
bqjob_…                 SCRIPT      36,910 slot_ms   10.27 MB
├─ _0  SELECT   648 KB   SET base = (SELECT … tvf_base(…))     ← reads gold
├─ _1  SELECT   523 B    SET thresholds (meta_hypothesis.params)
├─ _2  SELECT   118 B    SET max_grade  (meta_method.max_confidence)
├─ _3  DELETE   1.82 MB  this run_id + method_id   9,548 slot_ms
└─ _4  INSERT   1.50 MB  gold_driver_findings        849 slot_ms
```

Three behaviours to design around:

**The guards fail for free.** Passing a non-`YoY` comparison, an unsupported scope, or a metric without the requested dimension raises before any data access — the failed job shows **0 bytes and no child jobs**. Confirmed for the scope guard specifically: a refused call wrote **0 rows**, because the guard precedes statement `_3`. A `RAISE` anywhere fails the job, your `.result()` throws, and the loop stops. That is how R1's "stop if C6 fires" is actually enforced: by the exception, not by your code checking anything.

**No transaction wraps the body.** `_3` commits before `_4` runs. If the INSERT fails, the old rows are already deleted and nothing replaces them. `BEGIN TRANSACTION` is available and is **not** used.

**The idempotency DELETE is the expensive statement** — 11× the INSERT's slot time, scanning the whole findings table, once per method per run. The table holds **5,565 rows across 176 runs** with no retention rule, up from 4,421 across 146 a day earlier. Worth partitioning before it gets interesting.

---

## 6. The findings row, and the only way back

Every method writes to `gold_scn1.gold_driver_findings` in one shape:

```
finding_id, run_id, question_id, metric_id, period_scope, comparison,
hypothesis_id, check_id, method_id, driver, scope,
contribution_value, contribution_unit, contribution_pp, share_of_change,
verdict, confidence_grade, structural_or_transient, expected_duration,
caveats, evidence, evidence_query, created_at, parent_finding_id
```

Read them back through exactly one door:

```sql
SELECT * FROM engine_scn1.tvf_findings('run-20261202-efcc0e');
```

**`evidence_query` carries the exact `CALL` that produced the row**, written by the procedure itself via `FORMAT(…%T…)`. So the app cannot log one thing and run another. Copy the string, run it, get the same rows:

```sql
CALL engine_scn1.proc_m5_entry_event(
  "run-20261202-efcc0e", "Q02", "gm_pct",
  DATE "2025-10-01", DATE "2026-09-01", "YoY", NULL, NULL)
```

`evidence` is JSON carrying the measurements the verdict turned on. Since 2 Dec every struct opens with `pp_basis`:

| Source | `evidence.pp_basis` |
|---|---|
| M1, M3, M4, M5, M7, M8, M9 | `pct_of_comparison_net_sales` ✅ live |
| M2 | **both** `exact_gm_points` and `pct_of_comparison_net_sales`, row by row ✅ live |
| CHECKS, VALUE | none — they don't emit contributions in points |

M2 started stamping `pp_basis` on 3 Dec: 182 of its 386 rows carry it, the rest predating the change. Coverage is partial on every method for the same reason — the patch only affects new rows.

**So the bases now genuinely mix within one run's `drivers[]`.** Group by `pp_basis` before you add, total or compare anything. There is nothing in the schema stopping a consumer from summing `exact_gm_points` and `pct_of_comparison_net_sales` into a single meaningless figure, and the rule for which M2 row gets which basis is still owed to us.

### Grade governs wording. This is enforced, not stylistic.

| Grade | Means | Permitted phrasing |
|---|---|---|
| A / B | Tested, clear evidence | "caused", "drove" |
| C | Tested, evidence mixed | "is associated with", "may" — never causal |
| D | Not tested | must say so, and why |

---

## 7. Worked example — Q10, "why are we losing share"

```
match     "why are we losing share" is a literal example_phrasing of Q10
resolve   metric_id = market_share · comparison = YoY
          allowed_scope_types = portfolio | molecule | segment   (not customer)
plan      4 primary hypotheses: H1, H2 (prior High) · H9, H11 (Low–Medium)
filter    H9  → M11 live (since 10 Dec)                       → tested
          H11 → M7 (buyer groups, since 10 Dec)               → tested
order     R1 ✓ (M2 unavailable, so M1+M4) · R2 ✓ M3 before M5 · R3 ✓ M5
          R4 ✗ · R5 ✗ · R6 cannot evaluate (needs M2) · R8 ✓ · R9 ✓ · R10 ✓
execute   M1 → CHECKS → M4 → M3 → M5 → M7 → M11
```

Real figures from gold: portfolio share fell **34.995% → 34.255% (−0.74pp)** while the market grew 52.3m → 55.8m units. But every molecule we compete in fell 3–6 points, led by MOL-001 at **−6.0pp** with competitors going 1 → 4. The units weighting flatters the portfolio number; always show the molecule breakdown beside it.

### The H1 threshold problem — please read before demoing

On MOL-001, from the same measurements:

| Hypothesis | Condition | Needs | Measured | |
|---|---|---|---|---|
| **H1** Exclusivity loss | units step | ≤ −20% | **−24.86%** | ✓ |
| | price step | ≤ −10% | **−8.67%** | ✗ |
| | | | → **inconclusive, grade C** | |
| **H2** Competition | price step | ≤ −5% | −8.67% | ✓ |
| | pre-trend | > −2% | −0.38% | ✓ |
| | gap vs control | ≥ 3pp | 8.77pp | ✓ |
| | | | → **supported, grade B** | |

H1 misses by **1.33 percentage points** on one of two `AND` conditions. Across all 176 runs:

- **H1: 76 findings, 100% inconclusive, grade C — never once supported.**
- **H2: 399 findings, 100% supported, grade B.**

The pattern has not budged as run volume grew — it is structural, not a sampling artefact.

So the engine attributes Molecule L's collapse to "new competitors entered" rather than "we lost exclusivity" — and MOL-001 *is* the exclusivity-loss molecule by construction. Because grade C forbids causal language and grade B permits it, the stronger claim attaches to the weaker explanation.

The fix is a business decision on `min_price_drop_pct`, not a code change.

---

## 8. Open gaps, with owners

Closed on 3 Dec: `supported_scopes` enforcement (§2.5), `allowed_dimensions` enforcement (§2.2), R6 parent credit (§2.6), M2's `pp_basis` (§6), the gold authorization loss (§1), **the period source (§4, `tvf_periods()`)**, and **molecule aliases (§2.9)**.

| # | Gap | Impact | Owner |
|---|---|---|---|
| 1 | **The answer key was in the shared documents** | Partly closed 3 Dec. The planted-driver table (with its driver→method mapping), the red-herring contributions, the data-quality trap list and the `H9` instruction are out of `README.md`; the RH1/TC11 passages and the planted shares in §14 are out of `SCENARIO1_DATA_TEAM_REPLY_2.md`. All of it moved verbatim to `eval/ANSWER_KEY_INTERNAL.md`. **Still open:** `SCENARIO1_API_TEST_SCENARIOS.md`, where the leak is not a few blocks but the document's design — TC10 and TC11 are trap cases whose model answers and pass rules *are* the answer, and §5 is the rubric. It needs splitting, not redacting. **And note stripping does not un-send:** AI engineering holds the earlier copies, so a blind evaluation is not restored by editing files here. The structural cause is that the team building the engine is also asked to build the harness that grades it. | **Data — urgent** |
| 2 | **No similarity floor / no `no_match` rule** | Cosine similarity always returns a nearest neighbour. An unrecognised question silently matches the least-unlike of the 17 and gets a full driver analysis. No rule has a `no_match` trigger. | **AI** — threshold + refusal path |
| 3 | **No vectors written** | All 17 `embedding` arrays are empty, `embedding_model` and `embedded_at` NULL. Matching falls back to literal phrases: fine for stored phrasings, fails for anything new. `embedding_text` has been ready since 2 Dec. | **AI** (model, region, write) · **Data** (grant, stale-vector check) |
| 4 | **M2's basis rule is undocumented** | M2 now stamps both `exact_gm_points` and `pct_of_comparison_net_sales`, row by row, so one run's `drivers[]` mixes bases. Which row gets which, and whether the agent groups before summing, is unstated. | **AI** |
| 5 | **M2 has no service account** | **386 rows across 50 runs** in the governed table. Only two accounts have ever inserted into `gold_driver_findings` and both are human (1,481 and 85 jobs), so those rows went in under a developer's personal credentials. There is no identity to grant. The endpoint now reads `local:sie-methods/m2-bridge`, which documents the arrangement without fixing it. | **Platform — urgent** |
| 6 | **No metric aliases** | "GM" and "margin" don't resolve to `gm_pct`. Molecule aliases landed 3 Dec. **Applied 10 Dec as a new table `meta_metric_alias` (22 rows).** Pending: AI engineering reads it in its resolver. | AI |
| 7 | **M9 ignores scope entirely** | Its plant CTE reads `gold_plant_monthly` with no filter (`GROUP BY line_id`) and it calls `tvf_base(…, NULL, NULL)`. Absorption is portfolio-wide at every scope. Mitigated — M9 now declares `portfolio` only and refuses anything narrower — but the underlying read is still unscoped, so the number cannot be attributed to a molecule even if someone wanted it to be. | **Data** — needs an allocation key, or accept it as portfolio-only by design |
| 8 | **`molecule_customer` declared by no method** | The SQL supports it end to end; the registry declares it nowhere, so every method refuses it. Agreed for after the PoC demo; it then goes to M1, M3, M4, M7 and CHECKS — never M5, M8 or M9. | **Data**, scheduled |
| 9 | **`proc_record_not_tested` can't record an unsupported scope** | It accepts only `no_data` and `no_live_method`; `no_live_method` refuses when any live method exists; and it counts `'live'` only, so it doesn't match the amended R9. So a cause skipped for scope cannot be written as a graded D at all — AI engineering shows it in the answer without a row. Agreed fix: a `scope_not_supported` reason with `p_scope_type`, and `local_override` counted as live. **The `scope_not_supported` reason is live (10 Dec) as `proc_record_not_tested_with_scope`**, authorized on gold_scn1 (new procedure, so no cutover; old 5-arg one untouched). Counting `local_override` as callable was added to it later on 10 Dec. Pending: AI engineering switches its calls. | AI |
| 10 | **`meta_feedback` has no reader** | The agent can write it; nothing consumes it. `prior_adjustment` influences no selection. | **Data**, on an AI spec |
| 11 | **M13 endpoint doesn't exist** | `meta_method` points at `engine_scn1.m13_net_sales_forecast`, but `engine_scn1` holds no BQML models. (M11 was built and went live on 10 Dec, so H9 is now tested.) | **Data** — build it or set `endpoint` NULL |
| 12 | **`min_data_rule` is prose** | Not machine-evaluable, so it gates nothing. | **Data** |
| 13 | **No transaction around procedure bodies** | A failed INSERT leaves the DELETE committed. | **Data** |
| 14 | **No retention rule** | **176 runs, 5,565 rows**, full-scan DELETE per method per run, growing with every test. | **Data** |
| 15 | **H1's `min_price_drop_pct`** | Headline explanation misattributed. See §7. | **Business — urgent** |

### Coverage you should know about

**10 of 17 questions have ever been run.** Q02 (41 runs), Q08 (26), Q07 (25), Q06 (22), Q01 (20), Q04 (11), Q12 (11), Q14 (11), Q15 (6), **Q10 (3)**.

**Never run: Q03, Q05, Q09, Q11, Q13, Q16, Q17.** Q09 was exercised once by a probe run that has since been deleted, so it is back to zero.

Q10 has now been run, which it had not been when §7 was first written — that section's figures were traced from the registries and from adjacent runs sharing the same methods, and they hold.

Remember too that **6 of the 17 questions have no hypotheses at all** (§2.4): the `value`, `data_quality` and `timing` types can only return a metric value, never a driver analysis. Choose demo questions accordingly.

---

## 9. Four rules to copy into your orchestrator

1. **Bind the eight arguments as `@parameters`.** Never string-format values derived from user text into a `CALL`.
2. **Read the routine from `meta_method.endpoint`, switch on `runtime`.** `bigquery_sql` → `CALL`; `cloud_run_python` → HTTP POST. The registry owns the mapping; your code should not.
3. **Filter on `supported_scopes` before calling, and treat a raise as a refusal.** The guard is a backstop. A scope no method supports belongs on the R9 path for a graded D, not in a failed job that surfaces as "no drivers found".
4. **Group by `evidence.pp_basis` before adding anything.** Two bases now coexist in one run's `drivers[]` and nothing in the schema stops them being summed.

---

*Verified against `agentic-sales-515705` / `asia-south1`, 2–3 December 2026. All eleven registry row counts confirmed live. Updated three times on 3 Dec — first after the guard deployment, the scope narrowing, the R6 reword and the probe-run cleanup, then again after `tvf_periods()` was created and authorized, the 60 molecule aliases were loaded, Q07 gained a phrasing and M2's endpoint was named. Sections changed that day: §§1, 2.1, 2.2, 2.5, 2.6, 2.8, 2.9, 2.11, 4, 5, 6, 7, 8 and 9.*
