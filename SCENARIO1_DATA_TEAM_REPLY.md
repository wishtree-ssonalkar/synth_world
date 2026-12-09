# Reply from data engineering: Scenario 1 review points

**From:** Data engineering
**To:** AI engineering (Scenario 1 AI layer)
**Date:** 30 Nov 2026. **Updated 1 Dec 2026:** the data-side fixes are deployed and tested (see "Update, 1 Dec" below), and section G answers your test-run points F1–F4.
**Re:** your review of `SCENARIO1_AI_ENGINEER_HANDOFF.md` (H), `SCENARIO1_GOLD_LAYER.md` (G) and `SCENARIO1_REGISTRIES_AND_PROCEDURES.md` (RP)

Thank you for the careful review. Every point is valid, and none rests on a misreading.

**Owners and dates:**
- Owners below are by team; named owners will be confirmed separately.
- Target dates are proposals:
  - "Must" items: **Fri 4 Dec 2026**;
  - "Should" items: **Fri 11 Dec 2026**;
  - wording items: shipped with the "Must" items.

**First, where things stand today (this answers E1 and E2):**
- **Gold:** the 7-table layer is **built in BigQuery** and all 21 cardinality checks pass. The 16 old tables are dropped, and the 7 dashboard views are live.
- **Registries:** `meta_scn1` is **built and loaded** (10 tables), and all 14 integrity checks pass.
- **Procedures:** `engine_scn1` is **built** with:
  - the helpers `in_scope`, `grade`, `tvf_base` and a new `tvf_findings`;
  - the procedures for M1, M3, M4, M5, M7, M8, M9 and the checks.

  They are tested on full-year, quarter and customer-scoped runs, and are marked `live` in `meta_method`.
- **Authorization:** the procedures, `tvf_base` and `tvf_findings` are **authorized routines on `gold_scn1`** (more under A1).

---

## Update, 1 Dec 2026: what is now live

All data-side items below are **built, deployed and tested** in BigQuery, ahead of the 4 Dec and 11 Dec dates. The four design docs and the test-scenario doc are updated to match.

| Item | What is live now | How we tested it |
|---|---|---|
| A1 | `engine_scn1.proc_record_not_tested(run_id, question_id, metric_id, hypothesis_id, reason)`, authorized on gold. `reason` must be `no_data` (R8) or `no_live_method` (R9) and must match the registries. | H11, H12 (`no_data`) and H9 (`no_live_method`) were written; `no_data` on H1, `no_live_method` on H7 and any other reason were refused |
| A2 | R6 `condition` in `meta_selection_rule` holds the absolute-value definition | Docs only; the calculation is yours |
| A3 | One rubric in all docs; contradicted rows keep their grade | Docs only |
| A4 | C5 counts only estimated deductions (DQ2); `params = {"min_estimated_share_pct": 1.0}`; `evidence.capped_scopes` lists the scopes to cap, in the same format as a finding's `scope` | Jul–Sep 2026: C5 passes (0% estimated, 1.8% remapped as a caveat). FY: fires at 4.5%. CUS-W1 Jan–Mar: fires at 30.7% |
| A5 | `vw_kpi_summary.gtn_pct` in USD; metric renamed to `cc_gm_pct_revenue_only` | FY GTN moves 23.570% → 23.567%; PRE and PY unchanged |
| B1 | Gold rule 3 lists its three exceptions | Docs |
| B2 (step 1) | `vw_margin_floor` takes its half-year split from `gold_pnl_monthly` | Output identical to before (0 differing rows) |
| B3 | `answer_type = 'value'`, Q15–Q17, `meta_method` row `VALUE`, `engine_scn1.proc_metric_value` | FY values equal `vw_kpi_summary` exactly; unknown metrics and market share at customer scope are refused |
| B4 | `channel` scope in `in_scope` (all procedures) and on Q01–Q07. An unknown scope type is now an **error**, never the whole portfolio | Wholesale channel runs of checks, M3 and M7; "therapeutic_class" refused |
| B5 | `gold_driver_findings.parent_finding_id`; breakdown rows of M3, M7 and M9 have `hypothesis_id` NULL | FY rerun: every verdict, grade and contribution identical to the old engine; no orphan parents; M3's four rows still add up to H3 |
| B6 | `meta_selection_rule` row R9 | Applies to H9 today |
| C1, C2 | Wording fixed in the handoff, gold and registries docs | Docs |
| D1, D4, D5 | Handoff wording updated (Memory Bank; M12 summary findings; "last quarter" = fiscal quarter, months always stated) | Docs |
| F1–F4 | See section G | Below |

**Authorization:** all 10 procedures (`roles/bigquery.routineDataEditor`) and `tvf_base`, `tvf_findings` and `tvf_entities` (read) are on gold's access list. On 1 Dec, `CREATE OR REPLACE` kept the existing authorizations (H §5 said it removes them; corrected). The deploy step still checks the list after every change.

**Output changes your code should expect:**
- breakdown rows (M3 deduction types, M7 customers, M9 lines) have `hypothesis_id` NULL and a `parent_finding_id`;
- `proc_checks` writes a C1, C2 or C5 row only for questions in that check's `applies_to_questions`, so a Q04 run has no C2 row;
- C5's `evidence` has new fields (`estimated_share_pct`, `remapped_share_pct`, `capped_scopes`, `estimated_by_scope`);
- the metric id `cc_gm_pct` is now `cc_gm_pct_revenue_only`;
- a scope type outside portfolio, customer, molecule, segment and channel raises an error.

**Test rows:** our `test-…` and `expected-tc01` rows are deleted. Your `dev-0001` and `run-20261201-…` runs are untouched.

---

## A. Must resolve before integration

### A1. Agent account must not read gold tables
**Decision: accept, using authorized routines, with one change to your point 1.**

**What we checked and built**
- **BigQuery supports this.** Its documentation confirms that stored procedures can be authorized routines, and that they get DML and DDL access to the authorizing dataset. Callers need no access to the tables.
- **Already set up on `gold_scn1`:**
  - the 8 procedures, authorized with `roles/bigquery.routineDataEditor` (read gold, write findings);
  - `tvf_base` and `tvf_findings(run_id)`, authorized for reading.

**Change to your point 1 (direct `SELECT`/`INSERT` on `gold_driver_findings`)**
- **Reading:** instead of a direct grant on the findings table, the agent reads with `SELECT * FROM engine_scn1.tvf_findings('<run_id>')`.
- **Writing `not_tested` rows:** we'll add an authorized procedure, `engine_scn1.proc_record_not_tested(run_id, question_id, metric_id, hypothesis_id, reason)`.
- **Result:** the agent's account has **no grant on `gold_scn1` at all**, and every row it causes to be written goes through a procedure.

**Accounts to create** (none exist yet; both need your sign-off and a platform admin)

| Account | Gets | Never gets |
|---|---|---|
| `ai-agent-scn1@agentic-sales-515705.iam.gserviceaccount.com` (agent runtime) | `bigquery.jobUser` on the project; `dataViewer` on `engine_scn1` and `meta_scn1`; plus `dataEditor` on `meta_feedback` only, so the app can log feedback | Any grant on `gold_scn1`, `silver_scn1`, `bronze_scn1` or `eval_scn1`; any project-wide role |
| `ai-methods-scn1@agentic-sales-515705.iam.gserviceaccount.com` (your Cloud Run methods) | `bigquery.jobUser`; table-level `dataViewer` on the gold tables its methods read; table-level `dataEditor` on `gold_driver_findings`; `dataViewer` on `meta_scn1` | `silver_scn1`, `bronze_scn1`, `eval_scn1`; any project-wide role |
| Scoring harness (yours) | read on `eval_scn1` and `engine_scn1.tvf_findings` | Must not be the agent or methods account |

**Three things to know**
1. **Project-wide roles override all of this.** Gold's sharing list includes `projectReaders`, `projectWriters` and `projectOwners`, so anyone with a project-wide Viewer, Editor, Owner or Admin role can read gold directly.
   - The default Compute Engine service account has **Editor**. **Do not run the agent or the methods service under it**, or under a person's own login.
   - Engineers who hold project Admin will keep full access for development. They should test *as* `ai-agent-scn1` (impersonation) to see exactly what the agent sees.
2. **Re-authorize after every change.** `CREATE OR REPLACE` on a routine removes its authorization, so our deploy step re-adds it. This also acts as a review gate.
3. **Not yet proven with a restricted caller.** It will be, once `ai-agent-scn1` exists. The tests:
   - procedure calls and `tvf_findings` work;
   - direct reads of gold, silver and `eval_scn1` are refused.

**Interim: until the service accounts exist**

- **Today there is no service account.** The agent runs as Kevin's own account, which has project-wide Admin.
  - It can call every procedure and read its results through `tvf_findings`, so integration can start now.
  - BigQuery does **not** stop it reading gold, silver, bronze or `eval_scn1`. Until the accounts exist, "the agent only uses procedures and findings" is enforced by these three safeguards, not by IAM:

1. **No general SQL tool for the agent.** It gets only three narrow tools:
   - **call a method:** only names listed as `live` in `meta_method`, with the 8 standard parameters;
   - **read results:** `engine_scn1.tvf_findings(run_id)` only;
   - **read the registries:** `meta_scn1` tables only.

   Because the language model cannot write its own SQL, it cannot reach gold or the answer key whatever account it runs as.
2. **Every agent query carries the job label `app=scn1-ai-agent`.** Each week we check `region-asia-south1.INFORMATION_SCHEMA.JOBS_BY_PROJECT` for labelled top-level, non-`CALL` jobs that reference `gold_scn1` (other than `gold_driver_findings`), `silver_scn1`, `bronze_scn1` or `eval_scn1`. Any hit is a direct read that must be fixed. The query is not yet tested; data engineering will run it once the agent sends labelled jobs.
3. **Kevin's credentials stay local.** They are used only for local runs (application-default login) and never copied into a deployed service.
   - Once the agent is deployed to Cloud Run, it would run as the default Compute Engine account, which is a project Editor and has the same problem.
   - So **`ai-agent-scn1` must exist before the agent is deployed or shown to a client.**

**Owner:**
- Data engineering: authorization, `proc_record_not_tested`, tests, and the weekly label check.
- AI engineering: the three agent tools and the job label.
- Platform: account creation.

**Target:**
- Interim safeguards: in place before integration starts.
- Service accounts: before the first deployment, and by 4 Dec if approved.
**Docs:** H §5 "Permissions" is already rewritten for authorized routines. RP §7 step 11 and the findings `SELECT` in RP §7 will change to `tvf_findings`.

### A2. Residual for rule R6 can never fire
**Decision: accept your definition, made precise as follows.**

1. **Explained components.** An M2 component (`volume`, `list_price`, `gtn`, `mix`, `unit_cost`, `one_off_provisions`, `fx`) counts as **explained** if at least one finding in the run meets both conditions:
   - its `verdict` is `supported`;
   - its hypothesis's `explains_components` contains that component.
2. **Unexplained share** = Σ |M2 contribution of unexplained components| ÷ Σ |M2 contribution of all components|.
   - We use absolute values so that components that offset each other (e.g. FX up, price down) can't cancel to a falsely small residual.
3. **R6 fires** when the unexplained share is above `max_residual_share` (0.10). The next round is scoped to the top M4 loss cells inside the unexplained components.
4. **M2's own `residual` row** is rounding only (≈ 0), as you propose.

Every hypothesis's `explains_components` already uses the same level-1 component names (integrity check g passes). The new calculation needs no gold data.

**Owner:** AI engineering (calculation in the AI layer); data engineering (doc updates). **Target:** 4 Dec.
**Docs:** RP §7 ("Finally"), H §4.7 (R6 text), and `meta_selection_rule.R6.condition`.

### A3. One grading rubric
**Decision: RP's rubric is the source of truth.**

| Grade | Meaning | Comes from |
|---|---|---|
| A | The parts add up to the total by construction (accounting identity), **or** a causal comparison with controls | M1, M3, M9 (identities); M6 (vs controls) |
| B | Strong association with the right timing | M4, M5, M7, M8, M10, M11 |
| C | `inconclusive`: plausible but weak evidence | any method |
| D | Not tested (no data, or no live method; see B6) | the AI layer |

**Contradicted rows** keep their grade, which here means confidence in the contradiction. Show them as **"Contradicted (A)"** or **"Contradicted (B)"**, never as "—". For wording: below B, no causal language, and "is associated with" for C, as you describe.

**Owner:** data engineering. **Target:** 4 Dec.
**Docs:** H §4.8 rewritten to match RP §1 rule 8; BR-37 wording in H updated.

### A4. Check C5 caps almost every run at B
**Decision: accept, with one change: only *estimated* data can trigger the cap.**

**Why we're changing the trigger.** Remapped pack codes (DQ3), removed duplicates (DQ1) and the renumbered cost centre (DQ4) are fully resolved: the numbers are actual, only the codes were fixed. Estimated deductions (DQ2) are the only values that are not actual. Measured on gold today:

| Window | Estimated (DQ2) share | Remapped (DQ3) share |
|---|---|---|
| Jul–Sep 2026 vs Jul–Sep 2025 | 0.0% | 1.81% |
| FY vs PY | 4.5% | 1.25% |

Under the current rule, a Jul–Sep question would be capped at B because of remapped codes alone. Under the new rule it isn't.

**New C5**
- **`params`:** `{"min_estimated_share_pct": 1.0}`.
- **Cap per finding.** `proc_checks` writes, in C5's `evidence`, the estimated share for the whole scope, plus per customer, molecule and segment. The AI caps a finding at B only when the estimated share **within that finding's own scope** is ≥ 1.0%. Each procedure keeps writing its own "estimated deductions" caveat (M3 and M7 already do).
- **Below the threshold, or for DQ1, DQ3 or DQ4:** a caveat only, no cap.

**Owner:** data engineering. **Target:** 4 Dec.
**Docs:** RP §2.7 and §5.8 (`proc_checks`); the `meta_check` C5 row; H §4.5.

### A5. One definition and one name per number
**Decision: accept both.**
- **GTN %** is defined in **USD** everywhere (`deductions_usd / gross_sales_usd`). `vw_kpi_summary` changes from INR to USD. Today the gap is tiny (−0.003 pp for FY), but it will be zero.
- **Constant-currency GM** is called **`cc_gm_pct_revenue_only`** everywhere. The `meta_metric` row is renamed from `cc_gm_pct`, and its description says that only revenue is restated.

**Owner:** data engineering. **Target:** 4 Dec.
**Docs:** G §4.9 (`vw_kpi_summary`), RP §2.2, H §4.2, and the `meta_metric` row.

---

## B. Should fix

### B1. Gold rule 3 exceptions
**Decision: accept.** G §1, rule 3 will list them:
- `gold_plant_monthly` holds **production** cost (what a line spent making goods in the month), not the cost of goods sold;
- `gold_pnl_monthly` holds official P&L figures and our detail totals **only for the tie-out**;
- `gold_customer_monthly.units` exists only to explain the stocking flag.

It will add: **procedures must never add these to fact figures.**
**Owner:** data engineering. **Target:** 11 Dec. **Docs:** G §1.

### B2. Thresholds hard-coded in two views
**Decision: accept, in two steps.**
1. **Now:** replace the fixed `DATE '2026-03-01'` in `vw_margin_floor` with "the first 6 months of the analysis year", derived from `gold_pnl_monthly`.
2. **When the business agrees the thresholds (H §9, item 5):** add a small registry, `meta_threshold` (`threshold_id`, `used_by`, `value`, `unit`, `description`, `owner`, `version`). Both views then read from it, and so does the margin floor used by M12.

**Owner:** data engineering. **Target:** step 1 by 11 Dec; step 2 within a week of business sign-off.
**Docs:** G §4.9; RP §2 gains a §2.12 for `meta_threshold`.

### B3. Answer type for plain "what" questions
**Decision: accept.**
- **New answer type** `value`, with question rows:
  - Q15 "What was ⟨metric⟩ in ⟨period⟩?";
  - Q16 "What is ⟨metric⟩ for ⟨customer / molecule / segment⟩?";
  - Q17 "How does ⟨metric⟩ compare with last year?".
- **New procedure** `engine_scn1.proc_metric_value(<the 8 standard parameters>)`, authorized on gold. It evaluates `meta_metric.formula_sql` against `meta_metric.gold_table` for the scope and both windows, and writes `measured` rows.
- **Safety:** it builds its query from `formula_sql`, so it will only run formulas from `meta_metric` and only against the 7 gold tables (the table name is checked, not passed in).

**Owner:** data engineering. **Target:** 11 Dec. **Docs:** RP §2.1, §5 (new §5.10), and H §4.1.

### B4. Channel scope
**Decision: accept: add `channel`.**
- `in_scope` gains a `channel` argument, and every procedure passes it.
- `allowed_scope_types` gains `channel` on Q01–Q07.
- R4 stays as written.

**Owner:** data engineering. **Target:** 11 Dec. **Docs:** RP §4.1, §2.1 and the procedures.

### B5. Breakdown rows that look like a second verdict
**Decision: accept both parts.**
- **Breakdown rows** (`verdict = 'measured'`) get `hypothesis_id = NULL`, and a new column `parent_finding_id` points to the verdict row they break down. This covers:
  - the four M3 deduction rows;
  - M7's per-customer rows;
  - M9's per-line rows.
- **Rule:** only verdict rows carry a `hypothesis_id`, so counting or summing by hypothesis never double counts.

**Owner:** data engineering. **Target:** 11 Dec. **Docs:** G §3.7 and the schema; RP §1 rule 6 and §5.2, §5.5, §5.7.

### B6. Hypotheses whose method isn't live
**Decision: accept as a new rule, R9.**
- **Rule:** if no method in a hypothesis's `method_ids` has `status = 'live'`, the AI writes `not_tested`, grade D, caveat "no live method", and does not call anything.
- **Applies today to:** H9 (needs M11) and H12 (needs M14).

It becomes the `meta_selection_rule` row **R9**.
**Owner:** data engineering (row and docs); AI engineering (behaviour). **Target:** 11 Dec. **Docs:** RP §2.8 and H §4.7.

---

## C. Wording

**C1. Accept.** We'll fix both examples:
- **The Jul–Sep caveats:** show "remapped pack codes", not "estimated deductions". With the new C5 they don't cap the grade.
- **The example answer:** state the measured change from the findings, not the user's "3%".

**C2. Accept.** H §1, H §3 (gold intro), H §6 and G's opening will say:
> "The AI gets its numbers only through procedures and findings; only procedures and methods query gold tables."

**Owner:** data engineering. **Target:** 4 Dec.

---

## D. Your AI-side decisions

**D1. Memory Bank: agreed.**
- `meta_feedback` stays the raw decision log, written by your app.
- We'll update the H line about the feedback library to "`meta_feedback` (raw log) + Vertex AI Memory Bank (lessons)".

**D2. Registry embeddings: agreed, as columns on `meta_question` (changed on 1 Dec).**
- We first proposed a separate `meta_embedding` table. We have instead added your four columns to **`meta_question`**, as you asked: `embedding_text STRING`, `embedding ARRAY<FLOAT64>`, `embedding_model STRING`, `embedded_at TIMESTAMP`. They are empty today.
- `meta_hypothesis` and `meta_feedback` don't have them yet. We'll add them the same way when you need them.
- **Owner of the embedding step:** AI engineering. The model choice and its region are yours.
- **Data engineering:** a stale-vector integrity check (`embedding_model` matches the configured model, and the text hasn't changed since `embedded_at`) is still to do, along with write access for your pipeline account once it exists.

**D3. M2 contract: confirmed.** Component names must match the level-1 `meta_driver_tree.component_id` values: `volume`, `list_price`, `gtn`, `mix`, `unit_cost`, `one_off_provisions`, `fx`.
- `fx` is revenue FX; cost FX is `fx_on_cost`.
- Reads: `gold_fct_margin` only, under `ai-methods-scn1`.

**D4. M12 results table: confirmed, on one condition.**
- Keep the full simulation output in your app-state store.
- M12 must also write **one summary finding per scenario** to `gold_driver_findings`, with P10/P50/P90 in `evidence`. Its registry row already names that table as output. This keeps every number in an answer traceable to a finding.

**D5. "Last quarter": confirmed, with one addition.**
- Default to the **Indian fiscal quarter** (`fiscal_quarter` in `gold_pnl_monthly`, April–March year).
- The answer must always state the exact months, e.g. "Jul–Sep 2026 vs Jul–Sep 2025".
- The data ends in Sep-26, so "last quarter" today means Jul–Sep 2026. That is fiscal Q2 of FY27, which is also calendar Q3.
- We'll add this note to the `meta_question` rows.

---

## E. Timeline and access

1. **Gold migration:** done (30 Nov). The 7 tables are built and checked, the old tables are dropped, and M2 and M12 can use them now.
2. **Registries and procedures:** done (30 Nov) and live, as listed at the top.
   - **CSVs:** the registries were loaded from SQL scripts, not CSVs. We'll export one CSV per registry for your early review by 2 Dec, and move to CSV-in-Git loads together with the Dataform work.
3. **Service accounts:**
   - **Creation:** platform creates `ai-agent-scn1` and `ai-methods-scn1` once you approve the table in A1.
   - **Grants and the restricted-caller tests:** data engineering applies the grants and runs the tests the same day.
4. **Vertex AI:**
   - **Today:** the Vertex AI API (`aiplatform.googleapis.com`) is enabled in the project. The Cloud Run API is **not** enabled yet; platform needs to enable it for your methods service.
   - **Not yet confirmed:** whether Gemini and Memory Bank are available in `asia-south1`. Platform will confirm and reply with the region and the roles you'll get (expected `roles/aiplatform.user` on your accounts).

---

## F. What our first test runs showed (for your planning)

We ran every procedure on FY vs PY, a Jan–Mar 2026 quarter and a one-customer scope.

**Checks we ran**
- The **arithmetic is exact**:
  - the four deduction rows add up to the gross-to-net total;
  - gross-to-net plus list price equals the net-price change × current doses.
- **Rejections and scope work:** non-YoY comparisons are rejected, and customer scope works.

**Clear results**
- **H2:** supported on exactly the 6 new-entrant molecules.
- **H4:** supported.
- **H7:** supported.
- **H10:** supported in the quarter containing the write-down.
- **C6:** passes every time.

**Three results that need threshold decisions from the business, not code changes**
- **H1 is inconclusive.** Units fell 24.9% (threshold 20%), but price fell 8.7% (threshold 10%).
- **H6 is inconclusive.** On Molecule L's line, fixed cost per unit is up 14%, but utilisation barely moved (−0.7 pp), and the rule requires both.
- **H5 is supported as a pattern, but its effect this year is positive.** Launches diluted less than last year. We propose the AI treats a supported hypothesis whose effect points the opposite way from the change as **"not a driver this period"**. Please confirm, and we'll add it as a rule.

Test findings carry `run_id` values starting with `test-`. They'll be removed before your integration starts, unless you'd like to inspect them first.

---

## G. Your test run of the API scenarios (F1–F4)

Thank you for running all 17 cases. All four points were valid. F1 was our mistake in the test doc; F2–F4 needed engine changes, now live.

**F1. TC08 FX verdict: the engine is right, the doc was wrong.**
- Your result (H7 inconclusive, C; `contribution_pp` +1.028; `fx_gap_pp` 0.480) is correct.
- The doc took its verdict from a `net_sales` run, where the FX gap is +1.028 growth points. For a `gm_pct` question, M9 tests the **gross-margin** gap, which is 0.480 points, below the 0.5 threshold.
- **Fixed:** TC08 now expects inconclusive (C), and the model answer gives the FX effect as about 0.5 GM points.
- **Not changed:** the threshold. Thresholds are a business decision, so we won't tune one to make a test pass.
- **Note for your answers:** for margin questions, quote `evidence.fx_gap_pp`, not `contribution_pp`. The latter is always the revenue effect as points of net sales.

**F2. C2 at molecule scope: fixed.**
- `proc_checks` now writes a C1, C2 or C5 row only when the question is in that check's `applies_to_questions`, so Q04 and Q08 runs have no C2 row.
- Where C2 does apply at molecule or segment scope, it considers only customers that bought in scope. Its caveat starts "Customer-level flag (gold has no molecule split)".

**F3. Method link for timing questions: added.**
- New column `meta_question.method_ids`: the methods a question needs beyond those its hypotheses bring.
- Q13 is `[M1, M10]`; Q01–Q10 are `[M1, M2, M4, CHECKS]`; Q14 is `[M1, CHECKS]`; Q15–Q17 are `[M1, VALUE, CHECKS]`; Q11 is `[]` (it reads an existing driver run).
- Because M10 is `planned`, the agent can now say "needs change-point detection (M10)", and it will run M10 once it's live. An integrity check makes sure every id exists in `meta_method`.

**F4. Names for customers and molecules: `engine_scn1.tvf_entities()`.**
- Returns `entity_type`, `entity_id`, `display_name`, `scope_type`, `scope_supported` and `aliases` for 60 molecules, 8 customers, 5 segments, 4 channels and 10 therapeutic classes.
- Display names come from gold. Extra names live in a new registry, `meta_scn1.meta_entity_alias`, seeded with the customers' short names (Alpha, Beta, Gamma, PBM, VA, Retail Group A–C).
- "Wholesaler Alpha" → `customer` `CUS-W1`; "Molecule L" → `molecule` `MOL-001`.
- Therapeutic classes have `scope_supported = FALSE`, so "oncology" is recognised but not used as a filter.
- It is authorized on gold, so your agent account needs no gold access for it.

**Headline totals as findings:** `proc_metric_value` (B3) now writes the current, comparison and change values as `measured` rows. Your code no longer needs to compute the Rs Cr change from `tvf_base`.

---

## Summary

| ID | Decision | Owner | Target / status (1 Dec) |
|---|---|---|---|
| A1 | Accept: authorized routines (built); agent reads via `tvf_findings`, writes `not_tested` via a procedure; no gold grant at all | Data + platform | **Procedures live**; service accounts still need approval |
| A2 | Accept: absolute-value unexplained share over M2 components | AI + data (docs) | 4 Dec |
| A3 | Accept RP rubric; contradicted shown with its grade | Data | **Done** |
| A4 | Accept, but only estimated data (DQ2) can cap; 1% threshold; per finding | Data | **Done** |
| A5 | Accept: GTN % in USD; `cc_gm_pct_revenue_only` | Data | **Done** |
| B1 | Accept | Data | **Done** |
| B2 | Accept: date fix now; `meta_threshold` after business sign-off | Data | Date fix **done**; `meta_threshold` after sign-off |
| B3 | Accept: `value` answer type, Q15–Q17, `proc_metric_value` | Data | **Done** |
| B4 | Accept: add `channel` scope | Data | **Done** |
| B5 | Accept: `hypothesis_id` NULL on breakdown rows + `parent_finding_id` | Data | **Done** |
| B6 | Accept as R9 | Data + AI | Rule row **done**; behaviour is yours |
| C1–C2 | Accept | Data | **Done** |
| D1, D3, D5 | Confirmed | — | — |
| D2 | Agreed, as columns on `meta_question` (added) | AI (embeddings) + data (stale-vector check) | Columns **done**; check to do |
| D4 | Confirmed, if M12 also writes summary findings | AI | — |
| E1, E2 | Done 30 Nov; CSV export by 2 Dec | Data | 2 Dec |
| E3 | Accounts on approval | Platform + data | on approval |
| E4 | Vertex API enabled; Cloud Run API to enable; region to confirm | Platform | to confirm |
| F1 | Engine right; TC08 corrected; threshold unchanged | Data | **Done** |
| F2 | Checks only for questions they apply to; C2 scoped to buyers in scope | Data | **Done** |
| F3 | `meta_question.method_ids` | Data | **Done** |
| F4 | `tvf_entities()` + `meta_entity_alias` | Data | **Done** |
