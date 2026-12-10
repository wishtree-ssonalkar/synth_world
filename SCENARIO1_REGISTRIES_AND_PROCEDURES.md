# Scenario 1: Registry Tables and Stored Procedures (Design Reference)

**Status:** built and live in BigQuery (30 Nov 2026). The review fixes (A1–A5, B1–B6, F1–F4 of the AI team's review) were deployed and tested on 1 Dec 2026. The SQL in §4 and §5 is the deployed code, exported from BigQuery.
**Project / location:** `agentic-sales-515705`, `asia-south1`
**Datasets:** `meta_scn1` (registries) and `engine_scn1` (procedures).
**Gold layer:** the **7 tables** described in `SCENARIO1_GOLD_LAYER.md`. Every procedure reads **only** those tables, and writes **only** to `gold_driver_findings`.

Contents:
1. [Design rules](#1-design-rules)
2. [Registry tables (`meta_scn1`)](#2-registry-tables-meta_scn1)
3. [The gold tables the engine reads](#3-the-gold-tables-the-engine-reads)
4. [Shared engine helpers](#4-shared-engine-helpers-engine_scn1)
5. [Stored procedures, one per method](#5-stored-procedures)
6. [Python and BigQuery ML methods](#6-python-and-bigquery-ml-methods)
7. [One complete run, end to end](#7-one-complete-run-end-to-end)
8. [Build order and tests](#8-build-order-and-tests)

---

## 1. Design rules

1. **All data comes from the 10 gold tables.** No procedure reads silver or bronze.
2. **Cardinality is controlled.**
   - Every procedure follows the gold join rules: join on the context table's full key, and add the fact up to the context table's grain before combining their numbers.
   - Every finding row gets a unique `finding_id` (`GENERATE_UUID()`). The key of `gold_driver_findings` is `run_id + finding_id`.
3. **Thresholds live in the registry, not in the SQL.**
   - Each hypothesis has a `params` JSON column, for example `{"min_deduction_rise_pp": 1.0}`.
   - Procedures read these values when they run, so changing a threshold is an `UPDATE` to a row, with no code change.
4. **Every procedure has the same 8 parameters:**

   | Parameter | Example | Meaning |
   |---|---|---|
   | `p_run_id` | `'run-0042'` | One investigation. A second round (rule R6) uses `'run-0042-r2'`. |
   | `p_question_id` | `'Q01'` | From `meta_question` |
   | `p_metric_id` | `'net_sales'` | From `meta_metric` |
   | `p_period_start` | `DATE '2026-07-01'` | First month of the period being explained |
   | `p_period_end` | `DATE '2026-09-01'` | Last month, given as its first day |
   | `p_comparison` | `'YoY'` | Only YoY is allowed (BR-34). The comparison period is the same months a year earlier. |
   | `p_scope_type` | `NULL` (or `'portfolio'`), `'customer'`, `'molecule'`, `'segment'` or `'channel'` | Optional filter. Any other value is an error, never the whole portfolio. |
   | `p_scope_id` | `NULL`, `'CUS-W1'`, `'MOL-001'`, `'New entrant'` or `'Wholesale'` | Optional filter value. Names resolve to ids through `engine_scn1.tvf_entities()`. |

5. **Every procedure is safe to re-run.** It first deletes its own earlier rows for the same `run_id`, then inserts new ones.
6. **Every procedure writes the same columns.** A row is one of three kinds:
   - a **hypothesis verdict**: `hypothesis_id` set, and `verdict` is `supported`, `contradicted` or `inconclusive`;
   - a **measurement**: `verdict = 'measured'`, a size with no verdict;
   - a **check result**: `check_id` set, and `verdict` is `check_passed` or `check_fired`.

   - a **not-tested row**: `verdict = 'not_tested'`, grade D. The AI layer records it through `engine_scn1.proc_record_not_tested` when a hypothesis has no data (rule R8) or no live method (rule R9).

   **Only verdict rows carry a `hypothesis_id`.** A measurement that breaks a verdict down (M3's four deduction types, M7's per-customer rows, M9's per-line rows) has `hypothesis_id = NULL` and `parent_finding_id` = the verdict row's `finding_id`. So counting or summing by hypothesis never double counts. Only M3's breakdown rows add up to their parent; M7's and M9's are details.
7. **Sizes are reported the same way everywhere:**
   - `contribution_value` is in the unit named in `contribution_unit`, either `USD net sales`, `INR net sales` or `INR gross profit`.
   - `contribution_pp` = 100 × `contribution_value` ÷ the comparison period's net sales for the same scope and currency. For revenue drivers this is points of sales growth. For profit drivers it is roughly points of gross margin.
   - **The exact, additive gross-margin bridge comes from M2** (the Python Shapley service). The SQL methods prove or disprove *why* each part moved and give its approximate size.
8. **Confidence grades:**
   - `supported` or `contradicted` get the method's `max_confidence` from `meta_method`;
   - `inconclusive` gets `C`;
   - `measured` rows get no grade.
   - Check C5 caps at B only the findings whose `scope` is listed in its `capped_scopes`: scopes where estimated deductions (DQ2) are at least 1% of net sales. A finding's scope decides the cap, not its topic.
   - `contradicted` rows keep their grade, meaning the confidence in the contradiction. Show them as "Contradicted (A)", never as "—".
   - Grade A = an accounting identity (M1, M3, M9) or a causal comparison with controls (M6). Below B, no causal wording; C is "is associated with".

---

## 2. Registry tables (`meta_scn1`)

```sql
-- bq.cmd --location=asia-south1 mk --dataset --if_not_exists agentic-sales-515705:meta_scn1
```

### 2.1 `meta_question`: the kinds of question the AI accepts

```sql
CREATE TABLE meta_scn1.meta_question (
  question_id          STRING NOT NULL,   -- Q01
  question_text        STRING,            -- canonical wording
  example_phrasings    ARRAY<STRING>,     -- helps the AI match user wording
  metric_id            STRING,            -- FK -> meta_metric (NULL for Q11, Q12, Q14)
  default_comparison   STRING,            -- YoY
  allowed_scope_types  ARRAY<STRING>,     -- portfolio, customer, molecule, segment, channel
  answer_type          STRING,            -- driver_analysis | classification | timing | data_quality | value
  status               STRING,            -- active | retired
  version              INT64,
  embedding_text       STRING,            -- filled by the AI team's embedding pipeline
  embedding            ARRAY<FLOAT64>,
  embedding_model      STRING,
  embedded_at          TIMESTAMP,
  method_ids           ARRAY<STRING>      -- methods this question needs beyond its hypotheses' methods (F3)
);
```

| question_id | question_text | metric_id | allowed_scope_types | answer_type | method_ids |
|---|---|---|---|---|---|
| Q01 | Why did net sales change? | net_sales | [portfolio, customer, molecule, segment, channel] | driver_analysis | [M1, M2, M4, CHECKS] |
| Q06 | Why did gross-to-net rise? | gtn_pct | [portfolio, customer, molecule, channel] | driver_analysis | [M1, M2, M4, CHECKS] |
| Q11 | Is it structural or one-off? | NULL | [portfolio, customer, molecule, segment] | classification | [] (reads an existing driver run) |
| Q12 | What is masking the real trend? | NULL | [portfolio] | classification | [M1] (H7 and H10 bring M9 and M1) |
| Q13 | When did it start, and is it speeding up? | net_sales | [portfolio, customer, molecule, segment] | timing | [M1, M10] |
| Q14 | Is it real or a data problem? | NULL | [portfolio] | data_quality | [M1, CHECKS] |
| Q15 | What was ⟨metric⟩ in ⟨period⟩? | NULL (from the user's words) | all 5 | value | [M1, VALUE, CHECKS] |
| Q16 | What is ⟨metric⟩ for ⟨customer, molecule, segment or channel⟩? | NULL | all 5 | value | [M1, VALUE, CHECKS] |
| Q17 | How does ⟨metric⟩ compare with last year? | NULL | all 5 | value | [M1, VALUE, CHECKS] |

- **`method_ids`** lists the methods a question needs **in addition to** those its hypotheses bring (through `meta_hypothesis_question`). The planner runs the union. Q01–Q10 all carry R1's `[M1, M2, M4, CHECKS]`.
- When every method a question needs is `planned` (Q13 needs M10), the AI says which method is missing instead of guessing.
- **Channel** scope is allowed on Q01–Q07.
- All 17 rows (Q01–Q17) are listed in `SCENARIO1_AI_ENGINEER_HANDOFF.md`, §4.1.

### 2.2 `meta_metric`: the exact meaning of each number

```sql
CREATE TABLE meta_scn1.meta_metric (
  metric_id           STRING NOT NULL,   -- net_sales
  name                STRING,
  description         STRING,
  formula_sql         STRING,            -- expression over gold_table
  unit                STRING,            -- INR | USD | pct | packs
  display_unit        STRING,            -- "Rs Cr", "%", "pp"
  gold_table          STRING,
  allowed_dimensions  ARRAY<STRING>,
  good_direction      STRING,            -- up | down
  version             INT64
);
```

| metric_id | formula_sql | unit | display_unit | gold_table | good_direction |
|---|---|---|---|---|---|
| net_sales | `SUM(net_sales_inr)` | INR | Rs Cr | gold_fct_margin | up |
| gm_pct | `100 * SUM(gross_profit_inr) / SUM(net_sales_inr)` | pct | % | gold_fct_margin | up |
| gtn_pct | `100 * SUM(deductions_usd) / SUM(gross_sales_usd)` | pct | % | gold_fct_margin | down |
| net_price_per_dose | `SUM(net_sales_usd) / SUM(doses)` | USD | $ per dose | gold_fct_margin | up |
| market_share | `100 * SUM(our_share_pct / 100 * market_units) / SUM(market_units)` | pct | % | gold_market_monthly | up |
| cc_gm_pct_revenue_only | `100 * (SUM(net_sales_inr_cc) - SUM(cogs_inr) - SUM(one_off_provision_inr)) / SUM(net_sales_inr_cc)` | pct | % | gold_fct_margin | up |

- **One definition and one name per number (A5):** GTN % is in USD everywhere, including `vw_kpi_summary`. Constant-currency GM is `cc_gm_pct_revenue_only` everywhere (renamed from `cc_gm_pct` on 1 Dec), because only revenue is restated.
- `proc_metric_value` (§5.10) computes these 12 formulas. A new metric row needs a matching branch in that procedure, which refuses metrics it doesn't know.

The full list is in the handoff file, §4.2.

### 2.3 `meta_driver_tree`: how each number splits into parts

```sql
CREATE TABLE meta_scn1.meta_driver_tree (
  metric_id            STRING NOT NULL,  -- net_sales
  component_id         STRING NOT NULL,  -- gtn
  component_name       STRING,
  parent_component_id  STRING,           -- NULL = direct child of the metric
  level                INT64,
  sign                 INT64,            -- +1 adds to the metric, -1 reduces it
  method_id            STRING            -- method that sizes this component
);
```

| metric_id | component_id | component_name | parent_component_id | level | sign | method_id |
|---|---|---|---|---|---|---|
| net_sales | volume | Volume | NULL | 1 | +1 | M2 |
| net_sales | list_price | List price | NULL | 1 | +1 | M2 |
| net_sales | gtn | Gross-to-net | NULL | 1 | -1 | M3 |
| net_sales | chargebacks | Chargebacks | gtn | 2 | -1 | M3 |
| net_sales | share | Our market share | volume | 2 | +1 | M5 |
| gm_pct | fixed_conversion | Fixed conversion cost | unit_cost | 2 | -1 | M9 |

### 2.4 `meta_hypothesis`: possible causes and how to test them

```sql
CREATE TABLE meta_scn1.meta_hypothesis (
  hypothesis_id        STRING NOT NULL,   -- H3
  family               STRING,            -- Gross-to-net
  statement            STRING,
  explains_components  ARRAY<STRING>,     -- FK -> meta_driver_tree.component_id
  required_tables      ARRAY<STRING>,     -- gold tables (one of the 8)
  method_ids           ARRAY<STRING>,     -- FK -> meta_method
  support_rule         STRING,            -- human-readable
  contradict_rule      STRING,            -- human-readable
  params               JSON,              -- machine-readable thresholds the procedures use
  default_nature       STRING,            -- Structural | Transient | Until next contract
  expected_duration    STRING,
  prior                STRING,            -- High | Medium | Low
  data_available       BOOL,
  status               STRING,            -- proposed | approved | active | retired
  source               STRING,            -- brief | analyst | ai_suggested | feedback
  owner                STRING,
  version              INT64,
  valid_from           DATE,
  valid_to             DATE
);
```

`required_tables` and `params` for each hypothesis. The procedures in §5 read exactly these keys.

| hypothesis_id | required_tables | params |
|---|---|---|
| H1 | [gold_market_monthly, gold_fct_margin, gold_dim_molecule] | `{"min_units_drop_pct": 20, "min_price_drop_pct": 10, "no_step_band_pct": 2}` |
| H2 | [gold_market_monthly, gold_fct_margin, gold_dim_molecule] | `{"min_price_drop_pct": 5, "window_months": 6, "min_gap_vs_control_pp": 3, "max_pre_trend_drop_pct": 2}` |
| H3 | [gold_fct_margin] | `{"list_price_band_pct": 1, "min_deduction_rise_pp": 1, "max_list_share": 0.5}` |
| H4 | [gold_customer_monthly, gold_fct_margin] | `{"min_cb_step_pp": 1, "months_before": 3, "months_after": 6, "max_customers": 2, "min_concentration": 0.7, "spread_max_concentration": 0.5}` |
| H5 | [gold_fct_margin, gold_dim_molecule] | `{"min_gap_pp": 10, "early_age_max_months": 6, "no_pattern_band_pp": 2}` |
| H6 | [gold_plant_monthly] | `{"min_util_drop_pp": 10, "min_fixed_cost_rise_pct": 10, "flat_band_pct": 3}` |
| H7 | [gold_pnl_monthly, gold_fct_margin] | `{"min_cc_gap_pp": 0.5, "no_gap_band_pp": 0.1}` |
| H9 | [gold_fct_margin, gold_market_monthly] | `{"min_fill_rate_drop_pp": 3, "lag_months": [1, 2], "stable_band_pp": 1}` |
| H10 | [gold_pnl_monthly] | `{"min_share_of_net_pct": 0.5}` |
| H12 | [gold_market_monthly, gold_shortage_monthly, gold_fct_margin] | `{"min_list_price_rise_pct": 3, "stable_band_pct": 1, "window_months": 3}` |
| H11 | [gold_buyer_group_monthly, gold_fct_margin] | `{"min_gtn_rise_pp": 1, "stable_band_pp": 0.5, "window_months": 6}` |
| H8 | [gold_business_unit_monthly] | `{"min_share_pct": 10, "stable_band_pct": 2}` (method M15, portfolio only) |

One example row in full:

| Column | Value |
|---|---|
| hypothesis_id | H3 |
| family | Gross-to-net |
| statement | Net price fell because of deductions, not list price |
| explains_components | [gtn, chargebacks, rebates, returns, admin_fees] |
| required_tables | [gold_fct_margin] |
| method_ids | [M3] |
| support_rule | List price within ±1% while the deduction rate rises ≥1 pp |
| contradict_rule | List price explains >50% of the net price change |
| params | `{"list_price_band_pct": 1, "min_deduction_rise_pp": 1, "max_list_share": 0.5}` |
| default_nature | Until next contract |
| expected_duration | Until the next contract cycle |
| prior | Medium-High |
| data_available | TRUE |
| status / source / version | active / brief / 1 |

### 2.5 `meta_hypothesis_question`: which causes can explain which questions

```sql
CREATE TABLE meta_scn1.meta_hypothesis_question (
  hypothesis_id  STRING NOT NULL,
  question_id    STRING NOT NULL,
  role           STRING            -- primary | secondary
);
```

| hypothesis_id | question_id | role |
|---|---|---|
| H3 | Q01 | primary |
| H3 | Q06 | primary |
| H4 | Q07 | primary |

### 2.6 `meta_method`: which calculation, where it runs, what it reads

```sql
CREATE TABLE meta_scn1.meta_method (
  method_id        STRING NOT NULL,   -- M3
  name             STRING,
  runtime          STRING,            -- bigquery_sql | cloud_run_python | bigquery_ml | none
  endpoint         STRING,            -- routine name or service URL
  input_tables     ARRAY<STRING>,     -- gold tables (one of the 8)
  output_table     STRING,
  params           JSON,              -- method-level settings
  max_confidence   STRING,            -- best grade this method can give
  min_data_rule    STRING,
  slice            STRING,            -- Core | Stretch | Roadmap
  supported_scopes ARRAY<STRING>,     -- scope types this method is reviewed for (2 Dec 2026)
  status           STRING,            -- live | planned
  version          INT64
);
```

| method_id | runtime | endpoint | input_tables | params | max_confidence | status |
|---|---|---|---|---|---|---|
| M1 | bigquery_sql | engine_scn1.proc_m1_reconcile | [gold_pnl_monthly] | `{}` | A | live |
| M2 | cloud_run_python | https://…/m2-bridge | [gold_fct_margin] | `{}` | A | planned |
| M3 | bigquery_sql | engine_scn1.proc_m3_gtn | [gold_fct_margin] | `{}` | A | live |
| M4 | bigquery_sql | engine_scn1.proc_m4_pareto | [gold_fct_margin] | `{"loss_coverage": 0.8, "max_cells": 15}` | B | live |
| M5 | bigquery_sql | engine_scn1.proc_m5_entry_event | [gold_market_monthly, gold_fct_margin, gold_dim_molecule] | `{}` | B | live |
| M6 | cloud_run_python | https://…/m6-did | [gold_market_monthly, gold_fct_margin, gold_dim_molecule] | `{}` | A | planned |
| M7 | bigquery_sql | engine_scn1.proc_m7_contract | [gold_customer_monthly, gold_fct_margin, gold_buyer_group_monthly] | `{}` | B | live |
| M8 | bigquery_sql | engine_scn1.proc_m8_cohort | [gold_fct_margin, gold_dim_molecule] | `{}` | B | live |
| M9 | bigquery_sql | engine_scn1.proc_m9_cost_fx | [gold_plant_monthly, gold_pnl_monthly, gold_fct_margin] | `{}` | A | live |
| M10 | cloud_run_python | https://…/m10-changepoint | [gold_fct_margin] | `{}` | B | planned |
| M11 | bigquery_sql | engine_scn1.proc_m11_service | [gold_fct_margin, gold_market_monthly] | `{}` | B | live |
| M12 | cloud_run_python | https://…/m12-whatif | [gold_fct_margin, gold_market_monthly] | `{}` | C | planned |
| M13 | bigquery_ml | engine_scn1.m13_net_sales_forecast | [gold_fct_margin] | `{"horizon": 6}` | C | planned |
| M14 | bigquery_sql | engine_scn1.proc_m14_exit | [gold_market_monthly, gold_shortage_monthly, gold_fct_margin, gold_dim_molecule] | `{}` | B | live |
| M15 | bigquery_sql | engine_scn1.proc_m15_business_unit | [gold_business_unit_monthly] | `{}` | A | live |
| CHECKS | bigquery_sql | engine_scn1.proc_checks | [gold_fct_margin, gold_customer_monthly, gold_pnl_monthly] | `{}` | — | live |
| VALUE | bigquery_sql | engine_scn1.proc_metric_value | [gold_fct_margin, gold_market_monthly, gold_dim_molecule] | `{}` | — | live |

M1, M3, M9 and M15 can give grade A because they are accounting identities: the parts add up to the total by construction. M6 can give A as a causal comparison with controls. M4, M5, M7, M8, M10, M11 and M14 show association with the right timing, so they top out at B (BR-37). `VALUE` writes `measured` rows only, with no grade.

### 2.7 `meta_check`: traps to rule out

```sql
CREATE TABLE meta_scn1.meta_check (
  check_id              STRING NOT NULL,  -- C2
  name                  STRING,
  rule                  STRING,
  params                JSON,
  applies_to_questions  ARRAY<STRING>,
  action                STRING,           -- caveat | cap_grade | stop | exclude
  cap_grade             STRING,           -- used when action = cap_grade
  protects_against      STRING,
  run_by                STRING,           -- which routine evaluates it
  status                STRING
);
```

| check_id | name | params | action | cap_grade | run_by |
|---|---|---|---|---|---|
| C1 | Pack-size mix | `{"max_pack_vs_dose_gap_pp": 5}` | caveat | NULL | proc_checks |
| C2 | Stocking timing | `{"dip_pct": 20, "recover_months": 4}` | exclude | NULL | proc_checks (flag stored in gold_customer_monthly) |
| C3 | Out-of-portfolio events | `{}` | exclude | NULL | built into gold_dim_molecule (BR-19) |
| C4 | Seasonality | `{}` | stop | NULL | every procedure rejects non-YoY comparisons |
| C5 | Data quality | `{"min_estimated_share_pct": 1.0}` | cap_grade | B | proc_checks |
| C6 | Reconciliation | `{"max_gap_pct": 0.5}` | stop | NULL | proc_m1_reconcile |

The C2 thresholds are also used when `gold_customer_monthly` is built (BR-31). If they change here, rebuild that table.

- **`applies_to_questions` is enforced:** `proc_checks` writes a C1, C2 or C5 row only when the run's question is in that check's list. For example, Q04 and Q08 get no C2 row.
- **C5 (changed 1 Dec, A4):** only **estimated** deductions (DQ2) can cap a grade. Remapped pack codes (DQ3), removed duplicates (DQ1) and the renumbered cost centre (DQ4) are resolved data, so they are a caveat only. C5 fires when any scope in the run has estimated deductions ≥ 1% of its net sales. Its `evidence.capped_scopes` lists those scopes in the same format as a finding's `scope` (`portfolio`, `customer: CUS-W1`, `molecule: MOL-003`, `segment: …`, `channel: …`), and the AI caps at B only the findings whose scope is in that list.
- **C2 at molecule or segment scope:** the stocking flag is customer × month (gold has no molecule split for it). `proc_checks` flags only customers that bought in scope, and says so in the caveat.

### 2.8 `meta_selection_rule`: order of work and when to stop

```sql
CREATE TABLE meta_scn1.meta_selection_rule (
  rule_id      STRING NOT NULL,   -- R1
  rule_order   INT64,
  trigger      STRING,            -- always | hypothesis_family | scope_type | residual | decision | no_data
  condition    STRING,
  action       STRING,
  method_ids   ARRAY<STRING>,
  params       JSON,
  status       STRING
);
```

| rule_id | rule_order | trigger | condition | action | method_ids | params |
|---|---|---|---|---|---|---|
| R1 | 1 | always | every driver question | run first | [M1, M2, M4] | `{}` |
| R2 | 2 | hypothesis_family | family in (Competition, Exclusivity loss, Gross-to-net) | run M3 before M5/M7 | [M3] | `{}` |
| R4 | 4 | scope_type | scope is a customer or channel | run M7 and check C2 | [M7] | `{}` |
| R6 | 6 | residual | unexplained share > `max_residual_share` (definition below) | new round on the largest M4 loss cells, reporting which components remain unexplained | [M4] | `{"max_residual_share": 0.10, "max_rounds": 3}` |
| R8 | 8 | no_data | `data_available = FALSE` | record it with `proc_record_not_tested(reason 'no_data')`: grade D, never guess | [] | `{}` |
| R9 | 9 | no_live_method | no method in the hypothesis's `method_ids` is `live` or `local_override` | record it with `proc_record_not_tested(reason 'no_live_method')`: grade D, call nothing | [] | `{}` |
| R10 | 10 | verdict_direction | a `supported` hypothesis whose measured effect points the opposite way from the change | report it as an offset, not a driver: verdict and grade unchanged, finding row written as normal, and it does not count as explaining a component under R6 | [] | `{}` |

**Unexplained share (R6, agreed with the AI team, A2).**
- An M2 component (`volume`, `list_price`, `gtn`, `mix`, `unit_cost`, `one_off_provisions`, `fx`) is **explained** if at least one finding in the run has `verdict = 'supported'`, that hypothesis's `explains_components` contains the component (or a child of it in `meta_driver_tree`), **and the hypothesis's effect points the same way as the component**.
- The direction test is the 2 Dec 2026 correction to A2. Same direction as the **component**, not as the overall change: FX helped margin while margin fell, and H7 says exactly that, so H7 explains `fx`. It is the same principle as R10.
- Consequence worth knowing: H5 lists `mix` but its effect was positive in FY, so H5 no longer explains the `mix` component. H1 and H2 gained `mix` on 2 Dec for this reason, though H1 explains nothing while it stays `inconclusive`.
- Unexplained share = Σ |M2 contribution of unexplained components| ÷ Σ |M2 contribution of all components|. Absolute values stop offsetting components from cancelling out.
- M2's own `residual` row is rounding only (≈ 0). The AI layer computes the share from findings and `meta_hypothesis`; no gold data is needed.
- Since 10 Dec no hypothesis needs R9: H9 is tested by M11 and H12 by M14 (both live). H11 is tested by M7 and H8 by M15 (since 10 Dec). No hypothesis needs R8 any more; at a scope a method does not support, the cause is recorded as `scope_not_supported` (e.g. H8 at molecule level).

### 2.9 `meta_feedback`: what people accepted or rejected

```sql
CREATE TABLE meta_scn1.meta_feedback (
  feedback_id       STRING NOT NULL,
  run_id            STRING,
  finding_id        STRING,     -- the finding the analyst reacted to
  question_id       STRING,
  hypothesis_id     STRING,
  decision          STRING,     -- accepted | rejected | reweighted
  reason_code       STRING,     -- already_known | wrong_cause | wrong_size | data_issue | other
  comment           STRING,
  prior_adjustment  FLOAT64,    -- e.g. -0.2 lowers this cause's priority next time
  user_id           STRING,
  created_at        TIMESTAMP
);
```

| feedback_id | run_id | hypothesis_id | decision | reason_code | comment |
|---|---|---|---|---|---|
| fb-0001 | run-0042 | H4 | rejected | already_known | "Reset was already priced into the budget" |

### 2.10 `meta_table_catalog` (or use Dataplex tags instead)

```sql
CREATE TABLE meta_scn1.meta_table_catalog (
  table_name        STRING NOT NULL,   -- gold_customer_monthly
  layer             STRING,            -- gold
  grain             STRING,            -- one row per customer x month
  primary_key       ARRAY<STRING>,     -- [month, customer_id]
  description       STRING,
  refresh_schedule  STRING,
  last_refreshed    TIMESTAMP,
  used_by_methods   ARRAY<STRING>,
  owner             STRING
);
```

There is one row per gold table. The grain and keys are the ones in `SCENARIO1_GOLD_LAYER.md` §1.

### 2.11 Integrity checks (each query should return 0 rows)

```sql
-- a) hypotheses pointing at gold tables that do not exist
SELECT h.hypothesis_id, t AS missing_table
FROM meta_scn1.meta_hypothesis h, UNNEST(h.required_tables) t
WHERE h.status = 'active'
  AND t NOT IN (SELECT table_name FROM gold_scn1.INFORMATION_SCHEMA.TABLES);

-- b) hypotheses pointing at methods that do not exist
SELECT h.hypothesis_id, m AS missing_method
FROM meta_scn1.meta_hypothesis h, UNNEST(h.method_ids) m
WHERE h.status = 'active'
  AND m NOT IN (SELECT method_id FROM meta_scn1.meta_method);

-- c) questions pointing at metrics that do not exist
SELECT q.question_id, q.metric_id
FROM meta_scn1.meta_question q
WHERE q.metric_id IS NOT NULL
  AND q.metric_id NOT IN (SELECT metric_id FROM meta_scn1.meta_metric);

-- d) live SQL methods whose routine does not exist
SELECT m.method_id, m.endpoint
FROM meta_scn1.meta_method m
WHERE m.runtime = 'bigquery_sql' AND m.status = 'live'
  AND SPLIT(m.endpoint, '.')[SAFE_OFFSET(1)] NOT IN
      (SELECT routine_name FROM engine_scn1.INFORMATION_SCHEMA.ROUTINES);

-- e) methods reading tables that are not one of the 10 gold tables
SELECT m.method_id, t AS table_not_in_gold
FROM meta_scn1.meta_method m, UNNEST(m.input_tables) t
WHERE t NOT IN (SELECT table_name FROM gold_scn1.INFORMATION_SCHEMA.TABLES WHERE table_type = 'BASE TABLE');

-- f) active, testable hypotheses with no thresholds
SELECT hypothesis_id FROM meta_scn1.meta_hypothesis
WHERE status = 'active' AND data_available
  AND (params IS NULL OR TO_JSON_STRING(params) = '{}');

-- g) question method links that point at methods that do not exist (F3)
SELECT q.question_id, m AS missing_method
FROM meta_scn1.meta_question q, UNNEST(q.method_ids) m
WHERE m NOT IN (SELECT method_id FROM meta_scn1.meta_method);

-- h) aliases whose entity does not exist (F4)
SELECT a.entity_type, a.entity_id, a.alias
FROM meta_scn1.meta_entity_alias a
LEFT JOIN engine_scn1.tvf_entities() e USING (entity_type, entity_id)
WHERE e.entity_id IS NULL;

-- i) checks pointing at questions that do not exist
SELECT c.check_id, q
FROM meta_scn1.meta_check c, UNNEST(c.applies_to_questions) q
WHERE q NOT IN (SELECT question_id FROM meta_scn1.meta_question);

-- j) routines in engine_scn1 that are not authorized on gold_scn1 (added 2 Dec 2026).
--    tvf_entities was created after the authorization step on 1 Dec and was missed for a day.
--    A runbook step that can be skipped once is not a control, so this runs with the others.
--    Pass the dataset's own access list as the parameter:  bq show --format=prettyjson gold_scn1
SELECT routine_name
FROM engine_scn1.INFORMATION_SCHEMA.ROUTINES
WHERE routine_name IN (
        'proc_m1_reconcile','proc_m3_gtn','proc_m4_pareto','proc_m5_entry_event',
        'proc_m7_contract','proc_m8_cohort','proc_m9_cost_fx','proc_checks',
        'proc_metric_value','proc_record_not_tested','proc_record_not_tested_with_scope',
        'tvf_base','tvf_findings','tvf_entities')
  AND routine_name NOT IN UNNEST(@authorized_on_gold);

-- l) metric aliases pointing at metrics that do not exist (meta_metric_alias, drafted 10 Dec 2026)
SELECT a.metric_id, a.alias
FROM meta_scn1.meta_metric_alias a
LEFT JOIN meta_scn1.meta_metric m USING (metric_id)
WHERE m.metric_id IS NULL;

-- m) one alias mapped to more than one metric (case-insensitive)
SELECT LOWER(alias) AS alias, ARRAY_AGG(DISTINCT metric_id) AS metrics
FROM meta_scn1.meta_metric_alias
GROUP BY 1
HAVING COUNT(DISTINCT metric_id) > 1;

-- n) a metric alias that is also a customer / molecule alias
SELECT a.alias, a.metric_id, e.entity_type, e.entity_id
FROM meta_scn1.meta_metric_alias a
JOIN meta_scn1.meta_entity_alias e ON LOWER(e.alias) = LOWER(a.alias);
```

### 2.12 `meta_entity_alias`: other names for customers, molecules and groups (F4)

```sql
CREATE TABLE meta_scn1.meta_entity_alias (
  entity_type STRING NOT NULL,   -- molecule | customer | segment | channel | therapeutic_class
  entity_id   STRING NOT NULL,   -- id as returned by engine_scn1.tvf_entities()
  alias       STRING NOT NULL,   -- another name users type, e.g. "Alpha"
  note        STRING,
  added_by    STRING,
  added_at    TIMESTAMP
);
```

- **Display names are not stored here:** they come from gold (`gold_dim_molecule.molecule_name`, `gold_customer_monthly.customer_name`) through `engine_scn1.tvf_entities()` (§4.5). This table holds only the extra names.
- **Seeded** with the customers' short names (Alpha, Beta, Gamma, PBM, VA, Retail Group A–C). Add a row when feedback shows a name users type that doesn't resolve.

---

## 3. The gold tables the engine reads

The full design (columns, build SQL, keys and cardinality checks) is in `SCENARIO1_GOLD_LAYER.md`. In short:

| Table | One row per… | Used by |
|---|---|---|
| `gold_fct_margin` | pack × customer × month | M2, M3, M4, M5, M7, M8, M11, M14, checks, `tvf_base` |
| `gold_dim_molecule` | medicine | M5, M6, M8, `proc_metric_value`, `tvf_entities` |
| `gold_market_monthly` | medicine × month | M5, M6, M11, M14, `proc_metric_value` |
| `gold_shortage_monthly` | medicine × month | M14 (drug shortage list) |
| `gold_buyer_group_monthly` | customer × month | M7 (H11, buyer groups) |
| `gold_business_unit_monthly` | business unit × month | M15 (H8, US Generics vs rest of company) |
| `gold_customer_monthly` | customer × month | M7, check C2, `tvf_entities` |
| `gold_plant_monthly` | factory line × month | M9 (absorption) |
| `gold_pnl_monthly` | month | M1, M9 (FX rate), check C5 |
| `gold_driver_findings` | finding | written by every method |

---

## 4. Shared engine helpers (`engine_scn1`)

```sql
-- bq.cmd --location=asia-south1 mk --dataset --if_not_exists agentic-sales-515705:engine_scn1

-- 4.1 Does a row fall inside the requested scope? (channel added 1 Dec, B4)
CREATE OR REPLACE FUNCTION engine_scn1.in_scope(scope_type STRING, scope_id STRING, row_molecule_id STRING, row_customer_id STRING, row_segment STRING, row_channel STRING) RETURNS BOOL
OPTIONS (description = 'TRUE when a row is inside the requested scope. NULL or portfolio = everything; an unknown scope type is an error, never the whole portfolio.')
AS (
  CASE
    WHEN scope_type IS NULL OR scope_type = 'portfolio' THEN TRUE
    WHEN scope_type = 'molecule' THEN IFNULL(row_molecule_id = scope_id, FALSE)
    WHEN scope_type = 'customer' THEN IFNULL(row_customer_id = scope_id, FALSE)
    WHEN scope_type = 'segment'  THEN IFNULL(row_segment     = scope_id, FALSE)
    WHEN scope_type = 'channel'  THEN IFNULL(row_channel     = scope_id, FALSE)
    -- molecule_customer pins both axes; scope_id is MOLECULE|CUSTOMER (item 5, 2 Dec 2026)
    WHEN scope_type = 'molecule_customer' THEN
      IF(ARRAY_LENGTH(SPLIT(scope_id, '|')) != 2,
         ERROR(CONCAT('scope_id for molecule_customer must be MOLECULE|CUSTOMER, got: ', IFNULL(scope_id, 'NULL'))),
         IFNULL(row_molecule_id = SPLIT(scope_id, '|')[OFFSET(0)]
            AND row_customer_id = SPLIT(scope_id, '|')[OFFSET(1)], FALSE))
    ELSE ERROR(CONCAT('Unsupported scope_type: ', scope_type, ' (use portfolio, molecule, customer, segment, channel or molecule_customer)'))
  END
);

-- 4.2 Grade from verdict (BR-37)
CREATE OR REPLACE FUNCTION engine_scn1.grade(verdict STRING, max_grade STRING)
RETURNS STRING AS (
  CASE verdict
    WHEN 'supported'    THEN max_grade
    WHEN 'contradicted' THEN max_grade
    WHEN 'inconclusive' THEN 'C'
  END
);

-- 4.3 Base totals for the scope, used for contribution_pp and share_of_change
CREATE OR REPLACE TABLE FUNCTION engine_scn1.tvf_base(p_period_start DATE, p_period_end DATE, p_scope_type STRING, p_scope_id STRING)
AS
SELECT
  SUM(IF(month BETWEEN p_period_start AND p_period_end, net_sales_usd, 0)) AS ns_cur_usd,
  SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL 12 MONTH)
                   AND DATE_SUB(p_period_end,   INTERVAL 12 MONTH), net_sales_usd, 0)) AS ns_cmp_usd,
  SUM(IF(month BETWEEN p_period_start AND p_period_end, net_sales_inr, 0)) AS ns_cur_inr,
  SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL 12 MONTH)
                   AND DATE_SUB(p_period_end,   INTERVAL 12 MONTH), net_sales_inr, 0)) AS ns_cmp_inr,
  SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_profit_inr, 0)) AS gp_cur_inr,
  SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL 12 MONTH)
                   AND DATE_SUB(p_period_end,   INTERVAL 12 MONTH), gross_profit_inr, 0)) AS gp_cmp_inr
FROM gold_scn1.gold_fct_margin
WHERE engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel);

-- 4.4 The findings of one run: how the AI reads results (authorized on gold_scn1, A1)
CREATE OR REPLACE TABLE FUNCTION engine_scn1.tvf_findings(p_run_id STRING)
OPTIONS (description = "Findings of one run. Authorized on gold_scn1, so callers need no gold access.")
AS
SELECT * FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id;

-- 4.5 Names to ids for molecules, customers, segments, channels and classes (F4; authorized on gold_scn1)
CREATE OR REPLACE TABLE FUNCTION engine_scn1.tvf_entities()
OPTIONS (description = 'F4: names the agent can resolve to ids: molecules, customers, segments, channels and therapeutic classes, with aliases from meta_scn1.meta_entity_alias. scope_type is the value to pass to the procedures; scope_supported = FALSE means no procedure accepts that scope. Authorized on gold_scn1.')
AS
WITH e AS (
  SELECT 'molecule' AS entity_type, molecule_id AS entity_id, molecule_name AS display_name, 'molecule' AS scope_type
  FROM gold_scn1.gold_dim_molecule
  UNION ALL
  SELECT DISTINCT 'customer', customer_id, customer_name, 'customer' FROM gold_scn1.gold_customer_monthly
  UNION ALL
  SELECT DISTINCT 'segment', molecule_segment, molecule_segment, 'segment' FROM gold_scn1.gold_dim_molecule
  UNION ALL
  SELECT DISTINCT 'channel', channel, channel, 'channel' FROM gold_scn1.gold_customer_monthly
  UNION ALL
  SELECT DISTINCT 'therapeutic_class', therapeutic_class, therapeutic_class, CAST(NULL AS STRING) FROM gold_scn1.gold_dim_molecule
)
SELECT e.entity_type, e.entity_id, e.display_name, e.scope_type,
       e.scope_type IS NOT NULL AS scope_supported,
       ARRAY_AGG(a.alias IGNORE NULLS ORDER BY a.alias) AS aliases
FROM e
LEFT JOIN meta_scn1.meta_entity_alias a ON a.entity_type = e.entity_type AND a.entity_id = e.entity_id
GROUP BY e.entity_type, e.entity_id, e.display_name, e.scope_type;
```

---

## 5. Stored procedures

Every procedure starts with the same **preamble**:
- it works out the comparison window;
- it builds the labels and the `CALL` text that gets stored in `evidence_query`;
- it rejects anything other than YoY;
- it loads the base totals.

The preamble is written out in full in each procedure, so each one can be copied on its own. Every `INSERT` writes the same 23 columns, starting with `finding_id`; M3, M7 and M9 also write `parent_finding_id` on their breakdown rows.

**Authorization.** All 14 procedures are authorized routines on `gold_scn1` (`roles/bigquery.routineDataEditor`), and `tvf_base`, `tvf_findings`, `tvf_entities` and `tvf_periods` are authorized for reading (18 routines as of 10 Dec). On 1 Dec, `CREATE OR REPLACE` kept the existing authorizations, but check the dataset's access list after every deploy and add any routine that's missing.

### 5.1 M1: `proc_m1_reconcile`: P&L tie-out (check C6) and one-offs (H10)

**Reads:** `gold_pnl_monthly`.
**Writes:**
- **1 row for check C6:** does every month in both windows tie to the P&L? If not, the run must stop.
- **1 row for H10:** how much one-off provisions changed between the two periods.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m1_reconcile(
  p_run_id STRING, p_question_id STRING, p_metric_id STRING,
  p_period_start DATE, p_period_end DATE, p_comparison STRING,
  p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- preamble ---------------------------------------------------------------
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m1_reconcile(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE n_months INT64 DEFAULT DATE_DIFF(p_period_end, p_period_start, MONTH) + 1;
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  -- method-specific ----------------------------------------------------------
  DECLARE min_share FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, NULL, NULL));

  SET (min_share, nature, duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_share_of_net_pct') AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H10' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M1');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M1';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH w AS (            -- one row per month (the table's grain), both windows
    SELECT r.*, r.month BETWEEN p_period_start AND p_period_end AS is_cur
    FROM gold_scn1.gold_pnl_monthly r
    WHERE r.month BETWEEN p_period_start AND p_period_end
       OR r.month BETWEEN cmp_start AND cmp_end
  ),
  s AS (
    SELECT
      COUNT(*)                                                             AS months_found,
      COUNTIF(NOT reconciles)                                              AS months_failed,
      MAX(ABS(net_gap_pct))                                                AS worst_net_gap_pct,
      STRING_AGG(IF(reconciles, NULL, FORMAT_DATE('%b-%y', month)), ', ')  AS failed_months,
      SUM(IF(is_cur, pnl_net_inr, 0))                                      AS net_cur,
      SUM(IF(is_cur, IFNULL(pnl_one_off_inr, 0), 0))                       AS one_off_cur,
      SUM(IF(NOT is_cur, IFNULL(pnl_one_off_inr, 0), 0))                   AS one_off_cmp,
      STRING_AGG(IF(is_cur, non_recurring_items, NULL), '; ')              AS items_cur
    FROM w
  ),
  v AS (
    SELECT *,
      100 * SAFE_DIVIDE(one_off_cur, net_cur) AS one_off_share_pct,
      CASE WHEN one_off_cur = 0 THEN 'contradicted'
           WHEN 100 * SAFE_DIVIDE(one_off_cur, net_cur) >= min_share THEN 'supported'
           ELSE 'inconclusive' END AS h10_verdict
    FROM s
  )
  -- Row 1: check C6
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C6', 'M1', 'P&L reconciliation', 'portfolio',
         NULL, NULL, NULL, NULL,
         IF(months_failed = 0 AND months_found = 2 * n_months, 'check_passed', 'check_fired'),
         NULL, NULL, NULL,
         CASE WHEN months_found < 2 * n_months THEN 'Some months in the window have no data. Stop.'
              WHEN months_failed > 0 THEN CONCAT('Detail does not tie to the P&L in ', failed_months, '. Stop and flag.')
         END,
         TO_JSON(STRUCT(months_found, 2 * n_months AS months_expected, months_failed, worst_net_gap_pct)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  UNION ALL
  -- Row 2: hypothesis H10 (a positive value means fewer one-offs, which helps profit)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H10', NULL, 'M1', 'one-off provisions', 'portfolio',
         -(one_off_cur - one_off_cmp), 'INR gross profit',
         100 * SAFE_DIVIDE(-(one_off_cur - one_off_cmp), base.ns_cmp_inr),
         SAFE_DIVIDE(-(one_off_cur - one_off_cmp), base.gp_cur_inr - base.gp_cmp_inr),
         h10_verdict, engine_scn1.grade(h10_verdict, max_grade), nature, duration,
         IF(items_cur IS NULL, NULL, CONCAT('Non-recurring items: ', items_cur)),
         TO_JSON(STRUCT(one_off_cur, one_off_cmp, one_off_share_pct, min_share AS threshold_pct)),
         call_text, CURRENT_TIMESTAMP()
  FROM v;
END;
```

### 5.2 M3: `proc_m3_gtn`: is it list price or deductions? (H3)

**Reads:** `gold_fct_margin`.

**The maths:**
- Net price per dose = list price per dose × (1 − GTN rate).
- The change is split into a **list-price effect** and a **deduction effect**, each using the average of the other factor. The two effects add up exactly to the net-price change.
- The deduction effect is then split by type: chargebacks, rebates, returns and admin fees.

**Writes:**
- 1 H3 verdict row;
- 1 list-price row (evidence for H1 and H2);
- 4 rows, one per deduction type: `hypothesis_id` NULL, `parent_finding_id` = the H3 row. They add up to the H3 row.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m3_gtn(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m3_gtn(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE band FLOAT64;
  DECLARE min_rise FLOAT64;
  DECLARE max_list_share FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;
  DECLARE h3_id STRING DEFAULT GENERATE_UUID();   -- verdict row id; breakdown rows point to it (parent_finding_id)

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));

  SET (band, min_rise, max_list_share, nature, duration) = (
    SELECT AS STRUCT
      CAST(JSON_VALUE(params, '$.list_price_band_pct')   AS FLOAT64),
      CAST(JSON_VALUE(params, '$.min_deduction_rise_pp') AS FLOAT64),
      CAST(JSON_VALUE(params, '$.max_list_share')        AS FLOAT64),
      default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H3' AND status = 'active');
  IF band IS NULL THEN RAISE USING MESSAGE = 'H3 is not active in meta_hypothesis'; END IF;
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M3');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M3';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at, parent_finding_id)
  WITH a AS (    -- the fact added up to one row for each window
    SELECT
      SUM(IF(is_cur, gross_sales_usd, 0)) AS g1,  SUM(IF(NOT is_cur, gross_sales_usd, 0)) AS g0,
      SUM(IF(is_cur, net_sales_usd, 0))   AS n1,  SUM(IF(NOT is_cur, net_sales_usd, 0))   AS n0,
      SUM(IF(is_cur, doses, 0))           AS d1,  SUM(IF(NOT is_cur, doses, 0))           AS d0,
      SUM(IF(is_cur, chargebacks_usd, 0)) AS cb1, SUM(IF(NOT is_cur, chargebacks_usd, 0)) AS cb0,
      SUM(IF(is_cur, rebates_usd, 0))     AS rb1, SUM(IF(NOT is_cur, rebates_usd, 0))     AS rb0,
      SUM(IF(is_cur, returns_usd, 0))     AS rt1, SUM(IF(NOT is_cur, returns_usd, 0))     AS rt0,
      SUM(IF(is_cur, admin_fees_usd, 0))  AS af1, SUM(IF(NOT is_cur, admin_fees_usd, 0))  AS af0,
      LOGICAL_OR(deduction_source = 'imputed_from_pnl') AS imputed
    FROM (
      SELECT *, month BETWEEN p_period_start AND p_period_end AS is_cur
      FROM gold_scn1.gold_fct_margin
      WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
        AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
    )
  ),
  b AS (
    SELECT *,
      SAFE_DIVIDE(g1, d1) AS lp1, SAFE_DIVIDE(g0, d0) AS lp0,          -- list price per dose
      SAFE_DIVIDE(g1 - n1, g1) AS r1, SAFE_DIVIDE(g0 - n0, g0) AS r0   -- GTN rate
    FROM a
  ),
  c AS (
    SELECT *,
      (lp1 - lp0) * (1 - (r0 + r1) / 2) * d1 AS list_effect_usd,
      -(r1 - r0) * (lp0 + lp1) / 2 * d1      AS gtn_effect_usd,
      100 * SAFE_DIVIDE(lp1 - lp0, lp0)      AS list_chg_pct,
      100 * (r1 - r0)                        AS gtn_rise_pp
    FROM b
  ),
  v AS (
    SELECT *,
      SAFE_DIVIDE(ABS(list_effect_usd), ABS(list_effect_usd) + ABS(gtn_effect_usd)) AS list_share,
      CASE
        WHEN ABS(list_chg_pct) <= band AND gtn_rise_pp >= min_rise THEN 'supported'
        WHEN SAFE_DIVIDE(ABS(list_effect_usd), ABS(list_effect_usd) + ABS(gtn_effect_usd)) > max_list_share
             THEN 'contradicted'
        ELSE 'inconclusive'
      END AS h3_verdict
    FROM c
  )
  -- Row 1: H3 verdict
  SELECT h3_id, p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H3', CAST(NULL AS STRING), 'M3', 'gross-to-net (all deductions)', scope_label,
         gtn_effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(gtn_effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(gtn_effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         h3_verdict, engine_scn1.grade(h3_verdict, max_grade), nature, duration,
         IF(imputed, 'Includes estimated wholesaler deductions (DQ2)', NULL),
         TO_JSON(STRUCT(lp0 AS list_price_per_dose_cmp, lp1 AS list_price_per_dose_cur, list_chg_pct,
                        100 * r0 AS gtn_pct_cmp, 100 * r1 AS gtn_pct_cur, gtn_rise_pp, list_share)),
         call_text, CURRENT_TIMESTAMP(), CAST(NULL AS STRING)
  FROM v
  UNION ALL
  -- Row 2: list-price effect (evidence used by H1 and H2)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, NULL, 'M3', 'list price', scope_label,
         list_effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(list_effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(list_effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         'measured', NULL, NULL, NULL, NULL,
         TO_JSON(STRUCT(lp0 AS list_price_per_dose_cmp, lp1 AS list_price_per_dose_cur, list_chg_pct)),
         call_text, CURRENT_TIMESTAMP(), NULL
  FROM v
  UNION ALL
  -- Rows 3-6: each deduction type (these add up to row 1; no hypothesis_id, parent = row 1)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, NULL, 'M3', d.name, scope_label,
         -(d.rate1 - d.rate0) * (v.lp0 + v.lp1) / 2 * v.d1, 'USD net sales',
         100 * SAFE_DIVIDE(-(d.rate1 - d.rate0) * (v.lp0 + v.lp1) / 2 * v.d1, base.ns_cmp_usd),
         SAFE_DIVIDE(-(d.rate1 - d.rate0) * (v.lp0 + v.lp1) / 2 * v.d1, base.ns_cur_usd - base.ns_cmp_usd),
         'measured', NULL, NULL, NULL, NULL,
         TO_JSON(STRUCT(100 * d.rate0 AS rate_pct_cmp, 100 * d.rate1 AS rate_pct_cur,
                        100 * (d.rate1 - d.rate0) AS rate_change_pp)),
         call_text, CURRENT_TIMESTAMP(), h3_id
  FROM v, UNNEST([
    STRUCT('chargebacks' AS name, SAFE_DIVIDE(v.cb1, v.g1) AS rate1, SAFE_DIVIDE(v.cb0, v.g0) AS rate0),
    STRUCT('rebates'     AS name, SAFE_DIVIDE(v.rb1, v.g1) AS rate1, SAFE_DIVIDE(v.rb0, v.g0) AS rate0),
    STRUCT('returns'     AS name, SAFE_DIVIDE(v.rt1, v.g1) AS rate1, SAFE_DIVIDE(v.rt0, v.g0) AS rate0),
    STRUCT('admin fees'  AS name, SAFE_DIVIDE(v.af1, v.g1) AS rate1, SAFE_DIVIDE(v.af0, v.g0) AS rate0)
  ]) AS d;
END;
```

### 5.3 M4: `proc_m4_pareto`: where is the money lost?

**Reads:** `gold_fct_margin`.

**What it does:** ranks molecule × customer cells by their change. A net-sales question ranks by the change in net sales; any other question ranks by the change in gross profit.

**Writes:** the biggest loss cells, until they cover 80% of all losses (at most 15 cells). Rule R6 uses these cells for the next round.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m4_pareto(
  p_run_id STRING, p_question_id STRING, p_metric_id STRING,
  p_period_start DATE, p_period_end DATE, p_comparison STRING,
  p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m4_pareto(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE coverage FLOAT64;
  DECLARE max_cells INT64;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (coverage, max_cells) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.loss_coverage') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.max_cells') AS INT64)
    FROM meta_scn1.meta_method WHERE method_id = 'M4');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M4';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH cells AS (   -- one row per molecule x customer
    SELECT molecule_id, customer_id, ANY_VALUE(molecule_segment) AS molecule_segment,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, net_sales_inr, 0))    AS ns_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           net_sales_inr, 0))    AS ns_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_profit_inr, 0)) AS gp_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           gross_profit_inr, 0)) AS gp_cmp,
      LOGICAL_OR(dq_flags IS NOT NULL)                                            AS has_dq_flags
    FROM gold_scn1.gold_fct_margin
    WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment)
    GROUP BY molecule_id, customer_id
  ),
  m AS (
    SELECT *, IF(p_metric_id = 'net_sales', ns_cur - ns_cmp, gp_cur - gp_cmp) AS chg FROM cells
  ),
  r AS (
    SELECT *,
      ROW_NUMBER() OVER (ORDER BY chg) AS loss_rank,
      SAFE_DIVIDE(SUM(LEAST(chg, 0)) OVER (ORDER BY chg ROWS UNBOUNDED PRECEDING) - LEAST(chg, 0),
                  SUM(LEAST(chg, 0)) OVER ()) AS cum_share_before,
      SUM(chg) OVER () AS total_chg
    FROM m
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), CAST(NULL AS STRING), 'M4', 'loss cell', CONCAT(molecule_id, ' x ', customer_id),
         chg, IF(p_metric_id = 'net_sales', 'INR net sales', 'INR gross profit'),
         100 * SAFE_DIVIDE(chg, base.ns_cmp_inr),
         SAFE_DIVIDE(chg, total_chg),
         'measured', CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         IF(has_dq_flags, 'Cell contains estimated or remapped rows', NULL),
         TO_JSON(STRUCT(loss_rank, molecule_segment, ns_cmp, ns_cur, gp_cmp, gp_cur, cum_share_before)),
         call_text, CURRENT_TIMESTAMP()
  FROM r
  WHERE chg < 0 AND loss_rank <= max_cells AND cum_share_before < coverage;
END;
```

### 5.4 M5: `proc_m5_entry_event`: competitor entry and exclusivity loss (H1, H2)

**Reads:** `gold_market_monthly`, `gold_dim_molecule` and `gold_fct_margin`. The fact is first added up to one row per medicine × month, the market table's grain.

**What it looks at** for each exclusivity-loss or new-entrant medicine whose entry falls near the period:
- the price per dose in the 6 months **before** entry, compared with the 6 months **after** it;
- whether the price was already falling *before* entry (the pre-trend);
- how control medicines (`is_control`) moved over the same calendar months.

**Writes:** one verdict row per medicine:
- **H1** for the exclusivity-loss medicine; the size is its whole net-sales change.
- **H2** for new-entrant medicines; the size is the price effect only.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m5_entry_event(
  p_run_id STRING, p_question_id STRING, p_metric_id STRING,
  p_period_start DATE, p_period_end DATE, p_comparison STRING,
  p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m5_entry_event(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE h1_units FLOAT64;
  DECLARE h1_price FLOAT64;
  DECLARE no_step FLOAT64;
  DECLARE h2_drop FLOAT64;
  DECLARE h2_gap FLOAT64;
  DECLARE h2_pretrend FLOAT64;
  DECLARE win INT64;
  DECLARE max_grade STRING;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));

  SET (h1_units, h1_price, no_step) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_units_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.min_price_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.no_step_band_pct')   AS FLOAT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H1' AND status = 'active');
  SET (h2_drop, h2_gap, h2_pretrend, win) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_price_drop_pct')     AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.min_gap_vs_control_pp')  AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.max_pre_trend_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.window_months')          AS INT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H2' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M5');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M5';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH ours AS (     -- the fact added up to the market grain FIRST: 1 row per month x molecule
    SELECT month, molecule_id, SUM(net_sales_usd) AS net_usd, SUM(doses) AS doses, SUM(units) AS units
    FROM gold_scn1.gold_fct_margin
    GROUP BY month, molecule_id
  ),
  panel AS (         -- 1 row per month x molecule, every medicine (controls are never scope-filtered)
    SELECT k.month, k.molecule_id, k.months_since_entry,
           d.molecule_segment, d.first_entry_month, d.is_control,
           o.net_usd, o.doses, o.units
    FROM gold_scn1.gold_market_monthly k
    JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)
    LEFT JOIN ours o USING (month, molecule_id)
  ),
  treated AS (       -- 1 row per medicine in scope that had an entry near the period
    SELECT
      molecule_id,
      ANY_VALUE(molecule_segment)  AS molecule_segment,
      ANY_VALUE(first_entry_month) AS entry_month,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN -12 AND -7, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN -12 AND -7, doses, 0)))   AS price_pre_early,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN -6 AND -1, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN -6 AND -1, doses, 0)))    AS price_pre,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN 1 AND win, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN 1 AND win, doses, 0)))    AS price_post,
      AVG(IF(months_since_entry BETWEEN -6 AND -1, units, NULL))              AS units_pre,
      AVG(IF(months_since_entry BETWEEN 1 AND win, units, NULL))              AS units_post,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, net_usd, 0))      AS net_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end, net_usd, 0))                AS net_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, doses, 0))        AS doses_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end, doses, 0))                  AS doses_cmp
    FROM panel
    WHERE molecule_segment IN ('Exclusivity loss', 'New entrant')
      AND first_entry_month BETWEEN DATE_SUB(cmp_start, INTERVAL 6 MONTH) AND p_period_end
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, NULL, molecule_segment)
    GROUP BY molecule_id
  ),
  ctrl_each AS (     -- 1 row per treated x control medicine: the control's own price change, same calendar months
    SELECT t.molecule_id, c.molecule_id AS control_id,
      SAFE_DIVIDE(
        SUM(IF(c.month BETWEEN DATE_ADD(t.entry_month, INTERVAL 1 MONTH)
                           AND DATE_ADD(t.entry_month, INTERVAL win MONTH), c.net_usd, 0)),
        SUM(IF(c.month BETWEEN DATE_ADD(t.entry_month, INTERVAL 1 MONTH)
                           AND DATE_ADD(t.entry_month, INTERVAL win MONTH), c.doses, 0))) AS price_post,
      SAFE_DIVIDE(
        SUM(IF(c.month BETWEEN DATE_SUB(t.entry_month, INTERVAL 6 MONTH)
                           AND DATE_SUB(t.entry_month, INTERVAL 1 MONTH), c.net_usd, 0)),
        SUM(IF(c.month BETWEEN DATE_SUB(t.entry_month, INTERVAL 6 MONTH)
                           AND DATE_SUB(t.entry_month, INTERVAL 1 MONTH), c.doses, 0))) AS price_pre
    FROM treated t
    CROSS JOIN panel c
    WHERE c.is_control
    GROUP BY t.molecule_id, c.molecule_id
  ),
  ctrl AS (          -- 1 row per treated medicine
    SELECT molecule_id,
           100 * AVG(SAFE_DIVIDE(price_post, price_pre) - 1) AS control_price_chg_pct,
           COUNT(*) AS n_controls
    FROM ctrl_each GROUP BY molecule_id
  ),
  f AS (
    SELECT t.*, c.control_price_chg_pct, IFNULL(c.n_controls, 0) AS n_controls,
      IF(t.molecule_segment = 'Exclusivity loss', 'H1', 'H2')                    AS hypothesis_id,
      100 * (SAFE_DIVIDE(t.price_post, t.price_pre) - 1)                          AS price_step_pct,
      100 * (SAFE_DIVIDE(t.price_pre, t.price_pre_early) - 1)                     AS pre_trend_pct,
      100 * (SAFE_DIVIDE(t.units_post, t.units_pre) - 1)                          AS units_step_pct,
      t.net_cur - t.net_cmp                                                       AS net_change_usd,
      (SAFE_DIVIDE(t.net_cur, t.doses_cur) - SAFE_DIVIDE(t.net_cmp, t.doses_cmp)) * t.doses_cur AS price_effect_usd
    FROM treated t LEFT JOIN ctrl c USING (molecule_id)
  ),
  v AS (
    SELECT *,
      IF(hypothesis_id = 'H1', net_change_usd, price_effect_usd) AS effect_usd,
      CASE
        WHEN price_step_pct IS NULL THEN 'inconclusive'                   -- not enough months after entry
        WHEN hypothesis_id = 'H1' THEN
          CASE WHEN units_step_pct <= -h1_units AND price_step_pct <= -h1_price THEN 'supported'
               WHEN units_step_pct >  -no_step  AND price_step_pct >  -no_step  THEN 'contradicted'
               ELSE 'inconclusive' END
        WHEN pre_trend_pct <= -h2_pretrend THEN 'contradicted'            -- decline began before entry
        WHEN n_controls > 0 AND price_step_pct - control_price_chg_pct > -1 THEN 'contradicted'  -- controls fell as much
        WHEN price_step_pct <= -h2_drop AND n_controls > 0
             AND price_step_pct - control_price_chg_pct <= -h2_gap THEN 'supported'
        ELSE 'inconclusive'
      END AS verdict
    FROM f
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         v.hypothesis_id, CAST(NULL AS STRING), 'M5',
         IF(v.hypothesis_id = 'H1', 'exclusivity loss', 'competitor entry'),
         CONCAT('molecule: ', v.molecule_id),
         v.effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(v.effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(v.effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         v.verdict, engine_scn1.grade(v.verdict, max_grade),
         h.default_nature, h.expected_duration,
         IF(v.hypothesis_id = 'H2' AND v.n_controls = 0, 'No control molecules: timing test only', NULL),
         TO_JSON(STRUCT(v.entry_month, v.price_pre_early, v.price_pre, v.price_post, v.price_step_pct,
                        v.pre_trend_pct, v.units_step_pct, v.control_price_chg_pct, v.n_controls)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  LEFT JOIN meta_scn1.meta_hypothesis h
    ON h.hypothesis_id = v.hypothesis_id AND h.status = 'active';
END;
```

### 5.5 M7: `proc_m7_contract`: contract resets at large buyers (H4, with check C2) and buyer consolidation (H11)

**Reads:** `gold_customer_monthly` and `gold_fct_margin`. The fact is first added up to one row per customer × month, the customer table's grain.

**What it looks at** for each customer:
- the chargeback rate in the 3 months **before** its latest reset near the period, compared with the 6 months **after** it;
- the money effect of its chargeback-rate change between the two periods;
- whether a few customers carry most of the effect (concentration).

**Writes:**
- one H4 verdict row;
- one row per customer with a reset in the window, or among the 5 worst: `hypothesis_id` NULL, `parent_finding_id` = the H4 row.

Months flagged as stocking timing (check C2) are listed in `caveats`, so the AI doesn't read them as lost share.

**H11 (added 10 Dec, migration `2026-12-10_proc_m7_h11.sql`):** a second INSERT reads `gold_buyer_group_monthly`. A consolidation is a customer joining a buyer group that already has a member. Supported if the group's gross-to-net rate rises ≥1 pp in the 6 months from the event; contradicted if no consolidation in scope or the rate stays within ±0.5 pp. Writes one H11 row (driver `buyer consolidation`); `evidence.events` lists each event. Seed 42: contradicted, B (no consolidation in the data). The SQL below is the H4 part only.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m7_contract(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m7_contract(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_step FLOAT64;
  DECLARE n_before INT64;
  DECLARE n_after INT64;
  DECLARE max_cust INT64;
  DECLARE min_conc FLOAT64;
  DECLARE spread_conc FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;
  DECLARE h4_id STRING DEFAULT GENERATE_UUID();   -- verdict row id; per-customer rows point to it (parent_finding_id)

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));

  SET (min_step, n_before, n_after, max_cust, min_conc, spread_conc, nature, duration) = (
    SELECT AS STRUCT
      CAST(JSON_VALUE(params, '$.min_cb_step_pp')           AS FLOAT64),
      CAST(JSON_VALUE(params, '$.months_before')            AS INT64),
      CAST(JSON_VALUE(params, '$.months_after')             AS INT64),
      CAST(JSON_VALUE(params, '$.max_customers')            AS INT64),
      CAST(JSON_VALUE(params, '$.min_concentration')        AS FLOAT64),
      CAST(JSON_VALUE(params, '$.spread_max_concentration') AS FLOAT64),
      default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H4' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M7');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M7';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at, parent_finding_id)
  WITH cs AS (       -- the fact added up to the customer grain FIRST: 1 row per customer x month
    SELECT month, customer_id,
           SUM(gross_sales_usd) AS gross_usd, SUM(chargebacks_usd) AS cb_usd,
           LOGICAL_OR(deduction_source = 'imputed_from_pnl') AS imputed
    FROM gold_scn1.gold_fct_margin
    WHERE engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
    GROUP BY month, customer_id
  ),
  t AS (             -- still 1 row per customer x month (joined on the full key)
    SELECT c.month, c.customer_id, c.channel, c.reset_month, c.months_from_reset, c.stocking_timing_flag,
           cs.gross_usd, cs.cb_usd, cs.imputed
    FROM gold_scn1.gold_customer_monthly c
    JOIN cs USING (month, customer_id)
  ),
  resets AS (        -- 1 row per customer: its latest reset near the two windows
    SELECT customer_id, reset_month,
      SAFE_DIVIDE(SUM(IF(months_from_reset BETWEEN -n_before AND -1, cb_usd, 0)),
                  SUM(IF(months_from_reset BETWEEN -n_before AND -1, gross_usd, 0))) AS cb_before,
      SAFE_DIVIDE(SUM(IF(months_from_reset BETWEEN 0 AND n_after - 1, cb_usd, 0)),
                  SUM(IF(months_from_reset BETWEEN 0 AND n_after - 1, gross_usd, 0))) AS cb_after
    FROM t
    WHERE reset_month BETWEEN DATE_SUB(cmp_start, INTERVAL n_before MONTH) AND p_period_end
    GROUP BY customer_id, reset_month
    QUALIFY ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY reset_month DESC) = 1
  ),
  cust AS (          -- 1 row per customer
    SELECT customer_id, ANY_VALUE(channel) AS channel,
      SAFE_DIVIDE(SUM(IF(month BETWEEN p_period_start AND p_period_end, cb_usd, 0)),
                  SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_usd, 0)))     AS cb_cur,
      SAFE_DIVIDE(SUM(IF(month BETWEEN cmp_start AND cmp_end, cb_usd, 0)),
                  SUM(IF(month BETWEEN cmp_start AND cmp_end, gross_usd, 0)))               AS cb_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_usd, 0))                  AS gross_cur,
      STRING_AGG(IF(month BETWEEN p_period_start AND p_period_end AND stocking_timing_flag,
                    FORMAT_DATE('%b-%y', month), NULL), ', ' ORDER BY month)                AS stocking_months,
      LOGICAL_OR(imputed AND (month BETWEEN p_period_start AND p_period_end
                              OR month BETWEEN cmp_start AND cmp_end))                      AS imputed
    FROM t
    GROUP BY customer_id
  ),
  ranked AS (
    SELECT c.*, r.reset_month, r.cb_before, r.cb_after,
      100 * (r.cb_after - r.cb_before)                             AS step_pp,
      r.reset_month IS NOT NULL                                    AS reset_in_window,
      -(c.cb_cur - c.cb_cmp) * c.gross_cur                         AS effect_usd,
      ROW_NUMBER() OVER (ORDER BY -(c.cb_cur - c.cb_cmp) * c.gross_cur) AS adverse_rank
    FROM cust c LEFT JOIN resets r USING (customer_id)
  ),
  summ AS (
    SELECT
      COUNTIF(reset_in_window AND step_pp >= min_step)                       AS n_step,
      SAFE_DIVIDE(SUM(IF(adverse_rank <= max_cust, LEAST(effect_usd, 0), 0)),
                  SUM(LEAST(effect_usd, 0)))                                 AS concentration,
      SUM(IF(adverse_rank <= max_cust, effect_usd, 0))                       AS top_effect_usd,
      STRING_AGG(IF(adverse_rank <= max_cust, customer_id, NULL), ', ')      AS top_customers,
      LOGICAL_OR(imputed)                                                    AS imputed
    FROM ranked
  ),
  sv AS (
    SELECT *,
      CASE WHEN n_step BETWEEN 1 AND max_cust AND concentration >= min_conc THEN 'supported'
           WHEN n_step = 0 OR concentration < spread_conc THEN 'contradicted'
           ELSE 'inconclusive' END AS h4_verdict
    FROM summ
  )
  -- Row 1: H4 verdict
  SELECT h4_id, p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H4', CAST(NULL AS STRING), 'M7', 'contract resets at large buyers', scope_label,
         top_effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(top_effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(top_effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         h4_verdict, engine_scn1.grade(h4_verdict, max_grade), nature, duration,
         IF(imputed, 'Includes estimated wholesaler deductions (DQ2)', NULL),
         TO_JSON(STRUCT(n_step AS customers_with_step, concentration, top_customers)),
         call_text, CURRENT_TIMESTAMP(), CAST(NULL AS STRING)
  FROM sv
  UNION ALL
  -- Rows 2+: per customer (no hypothesis_id, parent = row 1)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, NULL, 'M7', 'chargeback rate change', CONCAT('customer: ', customer_id),
         effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         'measured', NULL, NULL, NULL,
         NULLIF(CONCAT(
           IF(stocking_months IS NULL, '', CONCAT('Stocking timing in ', stocking_months, ': volume dips are timing, not lost share (C2). ')),
           IF(imputed, 'Includes estimated deductions (DQ2).', '')), ''),
         TO_JSON(STRUCT(channel, reset_month, 100 * cb_before AS cb_rate_pct_before_reset,
                        100 * cb_after AS cb_rate_pct_after_reset, step_pp,
                        100 * cb_cmp AS cb_rate_pct_cmp, 100 * cb_cur AS cb_rate_pct_cur, adverse_rank)),
         call_text, CURRENT_TIMESTAMP(), h4_id
  FROM ranked
  WHERE reset_in_window OR adverse_rank <= 5;
END;
```

### 5.6 M8: `proc_m8_cohort`: do new launches dilute margin while they ramp up? (H5)

**Reads:** `gold_fct_margin` and `gold_dim_molecule`.

**What it looks at:**
- **The benchmark:** Mature GM in the same therapeutic class each month, worked out from the fact.
- **The pattern:** across all launches, the gap between launch GM and that benchmark at age 0–6 months, compared with older ages (does the gap narrow?).
- **The dilution in each period:** (Mature GM − launch GM) × launch net sales (BR-32).

**Writes:** 1 H5 verdict row.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m8_cohort(
  p_run_id STRING, p_question_id STRING, p_metric_id STRING,
  p_period_start DATE, p_period_end DATE, p_comparison STRING,
  p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m8_cohort(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_gap FLOAT64;
  DECLARE early_max INT64;
  DECLARE band FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (min_gap, early_max, band, nature, duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_gap_pp')           AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.early_age_max_months') AS INT64),
                     CAST(JSON_VALUE(params, '$.no_pattern_band_pp')   AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H5' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M8');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M8';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH m AS (        -- the fact added up to 1 row per medicine x month
    SELECT month, molecule_id, ANY_VALUE(molecule_segment) AS molecule_segment,
           ANY_VALUE(therapeutic_class) AS therapeutic_class,
           SUM(net_sales_inr) AS ns, SUM(gross_profit_inr) AS gp
    FROM gold_scn1.gold_fct_margin
    GROUP BY month, molecule_id
  ),
  bench_class AS (   -- 1 row per month x class: Mature GM benchmark
    SELECT month, therapeutic_class, SAFE_DIVIDE(SUM(gp), SUM(ns)) AS gm
    FROM m WHERE molecule_segment = 'Mature' GROUP BY 1, 2
  ),
  bench_all AS (     -- 1 row per month: fallback when a class has no Mature medicine
    SELECT month, SAFE_DIVIDE(SUM(gp), SUM(ns)) AS gm
    FROM m WHERE molecule_segment = 'Mature' GROUP BY 1
  ),
  c AS (             -- 1 row per launch medicine x month
    SELECT m.month, m.molecule_id, m.ns AS net_sales_inr,
           DATE_DIFF(m.month, d.launch_date, MONTH) AS months_since_launch,
           100 * (SAFE_DIVIDE(m.gp, m.ns) - COALESCE(bc.gm, ba.gm)) AS gap_to_benchmark_pp
    FROM m
    JOIN gold_scn1.gold_dim_molecule d ON d.molecule_id = m.molecule_id
    LEFT JOIN bench_class bc ON bc.month = m.month AND bc.therapeutic_class = m.therapeutic_class
    LEFT JOIN bench_all ba   ON ba.month = m.month
    WHERE m.molecule_segment = 'Launch'
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, m.molecule_id, NULL, m.molecule_segment)
  ),
  pattern AS (       -- whole history: is the gap biggest when young and narrowing with age?
    SELECT
      SAFE_DIVIDE(SUM(IF(months_since_launch <= early_max, gap_to_benchmark_pp * net_sales_inr, NULL)),
                  SUM(IF(months_since_launch <= early_max AND gap_to_benchmark_pp IS NOT NULL, net_sales_inr, NULL))) AS early_gap_pp,
      SAFE_DIVIDE(SUM(IF(months_since_launch >  early_max, gap_to_benchmark_pp * net_sales_inr, NULL)),
                  SUM(IF(months_since_launch >  early_max AND gap_to_benchmark_pp IS NOT NULL, net_sales_inr, NULL))) AS later_gap_pp,
      COUNT(DISTINCT molecule_id) AS n_launches
    FROM c
  ),
  dil AS (           -- BR-32: dilution = (benchmark GM - launch GM) x launch net sales
    SELECT
      SUM(IF(month BETWEEN p_period_start AND p_period_end, -gap_to_benchmark_pp / 100 * net_sales_inr, NULL)) AS dil_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           -gap_to_benchmark_pp / 100 * net_sales_inr, NULL)) AS dil_cmp
    FROM c
  ),
  v AS (
    SELECT p.*, d.*,
      -(IFNULL(d.dil_cur, 0) - IFNULL(d.dil_cmp, 0)) AS effect_inr,
      CASE WHEN p.early_gap_pp <= -min_gap AND p.later_gap_pp > p.early_gap_pp THEN 'supported'
           WHEN p.early_gap_pp > 0 OR ABS(p.later_gap_pp - p.early_gap_pp) < band THEN 'contradicted'
           ELSE 'inconclusive' END AS h5_verdict
    FROM pattern p CROSS JOIN dil d
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H5', CAST(NULL AS STRING), 'M8', 'launch dilution', scope_label,
         effect_inr, 'INR gross profit',
         100 * SAFE_DIVIDE(effect_inr, base.ns_cmp_inr),
         SAFE_DIVIDE(effect_inr, base.gp_cur_inr - base.gp_cmp_inr),
         h5_verdict, engine_scn1.grade(h5_verdict, max_grade), nature, duration, CAST(NULL AS STRING),
         TO_JSON(STRUCT(early_gap_pp, later_gap_pp, n_launches, dil_cmp AS dilution_inr_cmp, dil_cur AS dilution_inr_cur)),
         call_text, CURRENT_TIMESTAMP()
  FROM v;
END;
```

### 5.7 M9: `proc_m9_cost_fx`: factory absorption (H6) and currency (H7)

**Reads:**
- `gold_plant_monthly` for absorption;
- `gold_pnl_monthly` for the monthly USD/INR rate;
- `gold_fct_margin`, added up to one row per month, for USD net sales.

**Absorption (H6):** for each line, the change in utilisation and in fixed cost per unit. The effect on profit is −(change in fixed cost per unit) × current units.

**FX (H7):**
- the FX effect is current net sales restated at the comparison period's average USD/INR rate;
- the gap is reported growth (or GM) minus constant-currency growth (or GM).

Both are portfolio-level, so the scope parameter is ignored here.

**Which gap decides H7.** For `net_sales` questions `fx_gap_pp` is growth points; for every other metric it is **gross-margin points**, while `contribution_pp` is always the revenue effect as points of net sales. They differ: for Jan–Mar 2026 on `gm_pct`, `contribution_pp` is +1.028 but `fx_gap_pp` is 0.480, below the 0.5 threshold, so H7 is inconclusive (C) there. The answer should quote `fx_gap_pp` for margin questions.

**Writes:**
- one row per line whose absorption effect is at least 0.1% of the comparison period's net sales: `hypothesis_id` NULL, `parent_finding_id` = the H6 row;
- 1 H6 verdict row;
- 1 H7 verdict row.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_m9_cost_fx(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m9_cost_fx(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE h6_util FLOAT64;
  DECLARE h6_cost FLOAT64;
  DECLARE h6_flat FLOAT64;
  DECLARE h6_nature STRING;
  DECLARE h6_duration STRING;
  DECLARE h7_gap FLOAT64;
  DECLARE h7_none FLOAT64;
  DECLARE h7_nature STRING;
  DECLARE h7_duration STRING;
  DECLARE max_grade STRING;
  DECLARE h6_id STRING DEFAULT GENERATE_UUID();   -- H6 verdict row id; per-line rows point to it (parent_finding_id)

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, NULL, NULL));
  SET (h6_util, h6_cost, h6_flat, h6_nature, h6_duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_util_drop_pp')        AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.min_fixed_cost_rise_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.flat_band_pct')           AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H6' AND status = 'active');
  SET (h7_gap, h7_none, h7_nature, h7_duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_cc_gap_pp')   AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.no_gap_band_pp')  AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H7' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M9');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M9';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at, parent_finding_id)
  WITH line AS (     -- 1 row per factory line
    SELECT line_id, ANY_VALUE(site_id) AS site_id,
      AVG(IF(month BETWEEN p_period_start AND p_period_end, utilisation_pct, NULL)) AS util_cur,
      AVG(IF(month BETWEEN cmp_start AND cmp_end,           utilisation_pct, NULL)) AS util_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, fixed_cost_inr, 0))     AS fc_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           fixed_cost_inr, 0))     AS fc_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, units_produced, 0))     AS units_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           units_produced, 0))     AS units_cmp
    FROM gold_scn1.gold_plant_monthly
    GROUP BY line_id
  ),
  l2 AS (
    SELECT *,
      util_cur - util_cmp                                                                     AS util_chg_pp,
      100 * (SAFE_DIVIDE(SAFE_DIVIDE(fc_cur, units_cur), SAFE_DIVIDE(fc_cmp, units_cmp)) - 1) AS fixed_cost_per_unit_chg_pct,
      -(SAFE_DIVIDE(fc_cur, units_cur) - SAFE_DIVIDE(fc_cmp, units_cmp)) * units_cur          AS absorption_effect_inr
    FROM line
  ),
  h6 AS (            -- 1 row
    SELECT
      SUM(IF(util_chg_pp <= -h6_util AND fixed_cost_per_unit_chg_pct >= h6_cost, absorption_effect_inr, 0)) AS qualifying_effect_inr,
      SUM(absorption_effect_inr)                                                                             AS total_effect_inr,
      COUNTIF(util_chg_pp <= -h6_util AND fixed_cost_per_unit_chg_pct >= h6_cost)                            AS n_lines_qualifying,
      LOGICAL_AND(ABS(fixed_cost_per_unit_chg_pct) < h6_flat)                                                AS all_flat
    FROM l2
  ),
  h6v AS (
    SELECT *,
      CASE WHEN n_lines_qualifying > 0 AND qualifying_effect_inr < 0 THEN 'supported'
           WHEN all_flat THEN 'contradicted' ELSE 'inconclusive' END AS h6_verdict
    FROM h6
  ),
  fxm AS (           -- 1 row per month: the rate, plus the fact's USD net sales added up to month FIRST
    SELECT p.month, p.usd_inr, f.net_usd
    FROM gold_scn1.gold_pnl_monthly p
    LEFT JOIN (SELECT month, SUM(net_sales_usd) AS net_usd
               FROM gold_scn1.gold_fct_margin GROUP BY month) f USING (month)
  ),
  fxa AS (
    SELECT AVG(IF(month BETWEEN cmp_start AND cmp_end,           usd_inr, NULL)) AS fx_cmp_avg,
           AVG(IF(month BETWEEN p_period_start AND p_period_end, usd_inr, NULL)) AS fx_cur_avg
    FROM fxm
  ),
  h7 AS (
    SELECT a.fx_cmp_avg, a.fx_cur_avg,
           SUM(m.net_usd * (m.usd_inr - a.fx_cmp_avg)) AS fx_effect_inr   -- = reported INR - INR at the comparison rate
    FROM fxm m CROSS JOIN fxa a
    WHERE m.month BETWEEN p_period_start AND p_period_end
    GROUP BY a.fx_cmp_avg, a.fx_cur_avg
  ),
  h7v AS (
    SELECT *,
      IF(p_metric_id = 'net_sales',
         100 * SAFE_DIVIDE(fx_effect_inr, base.ns_cmp_inr),                       -- growth points flattered by FX
         100 * (SAFE_DIVIDE(base.gp_cur_inr, base.ns_cur_inr)
                - SAFE_DIVIDE(base.gp_cur_inr - fx_effect_inr, base.ns_cur_inr - fx_effect_inr))) AS fx_gap_pp
    FROM h7
  ),
  h7w AS (
    SELECT *,
      CASE WHEN fx_gap_pp >= h7_gap THEN 'supported'
           WHEN ABS(fx_gap_pp) < h7_none OR fx_gap_pp < 0 THEN 'contradicted'
           ELSE 'inconclusive' END AS h7_verdict
    FROM h7v
  )
  -- Rows: absorption per line (material ones only; no hypothesis_id, parent = the H6 verdict row)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), CAST(NULL AS STRING), 'M9', 'fixed-cost absorption', CONCAT('line: ', site_id, '/', line_id),
         absorption_effect_inr, 'INR gross profit',
         100 * SAFE_DIVIDE(absorption_effect_inr, base.ns_cmp_inr),
         SAFE_DIVIDE(absorption_effect_inr, base.gp_cur_inr - base.gp_cmp_inr),
         'measured', NULL, NULL, NULL, NULL,
         TO_JSON(STRUCT(util_cmp, util_cur, util_chg_pp, fixed_cost_per_unit_chg_pct)),
         call_text, CURRENT_TIMESTAMP(), h6_id
  FROM l2
  WHERE ABS(SAFE_DIVIDE(absorption_effect_inr, base.ns_cmp_inr)) >= 0.001
  UNION ALL
  -- H6 verdict
  SELECT h6_id, p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H6', NULL, 'M9', 'under-absorption', 'portfolio',
         qualifying_effect_inr, 'INR gross profit',
         100 * SAFE_DIVIDE(qualifying_effect_inr, base.ns_cmp_inr),
         SAFE_DIVIDE(qualifying_effect_inr, base.gp_cur_inr - base.gp_cmp_inr),
         h6_verdict, engine_scn1.grade(h6_verdict, max_grade), h6_nature, h6_duration, NULL,
         TO_JSON(STRUCT(n_lines_qualifying, qualifying_effect_inr, total_effect_inr)),
         call_text, CURRENT_TIMESTAMP(), NULL
  FROM h6v
  UNION ALL
  -- H7 verdict (revenue-side FX only)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H7', NULL, 'M9', 'exchange rate', 'portfolio',
         fx_effect_inr, 'INR net sales',
         100 * SAFE_DIVIDE(fx_effect_inr, base.ns_cmp_inr),
         SAFE_DIVIDE(fx_effect_inr, base.ns_cur_inr - base.ns_cmp_inr),
         h7_verdict, engine_scn1.grade(h7_verdict, max_grade), h7_nature, h7_duration,
         'Revenue-side FX only; USD-linked material cost not restated',
         TO_JSON(STRUCT(fx_cmp_avg, fx_cur_avg, fx_effect_inr, fx_gap_pp)),
         call_text, CURRENT_TIMESTAMP(), NULL
  FROM h7w;
END;
```

For H7, a negative `fx_gap_pp` means the INR strengthened, so FX is a headwind and isn't masking anything. In that case the hypothesis ("FX is masking erosion") is marked contradicted, but the FX row still reports the size.

### 5.8 `proc_checks`: checks C1, C2 and C5 for the scope

**Reads:** `gold_fct_margin`, `gold_customer_monthly` and `gold_pnl_monthly`.

**Writes:** one row per check **that applies to the question** (`meta_check.applies_to_questions`), with `verdict` set to `check_passed` or `check_fired`. When a check fires, the AI applies its `action` from `meta_check`.

- **C5** reports the estimated (DQ2) and remapped (DQ3) shares for the scope, `estimated_by_scope` (each customer, molecule, segment and channel with estimated rows) and `capped_scopes` (those at or above `min_estimated_share_pct`). Below the threshold it passes with a caveat only.
- **C2** considers only customers that bought in scope; at molecule or segment scope the caveat says it is a customer-level flag.
- Measured on 1 Dec: Jul–Sep 2026 has 0% estimated and 1.8% remapped, so C5 passes; FY vs PY has 4.5% estimated, so C5 fires.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_checks(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- Checks C1, C2 and C5 for the scope. A check row is written only when the question is in that
  -- check's meta_check.applies_to_questions (F2). C5 fires only on estimated data (DQ2) at or above
  -- min_estimated_share_pct, and lists the finding scopes whose grade the AI caps (A4).
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_checks(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE c1_gap FLOAT64;
  DECLARE c5_min FLOAT64;
  DECLARE run_c1 BOOL;
  DECLARE run_c2 BOOL;
  DECLARE run_c5 BOOL;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET (c1_gap, run_c1) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.max_pack_vs_dose_gap_pp') AS FLOAT64),
                     IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C1');
  SET run_c2 = (
    SELECT IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C2');
  SET (c5_min, run_c5) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_estimated_share_pct') AS FLOAT64),
                     IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C5');
  IF run_c5 AND c5_min IS NULL THEN
    RAISE USING MESSAGE = 'meta_check C5 needs params.min_estimated_share_pct';
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'CHECKS';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH f AS (
    SELECT *, month BETWEEN p_period_start AND p_period_end AS is_cur,
           'imputed_deductions' IN UNNEST(SPLIT(IFNULL(dq_flags, ''), ',')) AS is_estimated,   -- DQ2
           'remapped_sku'       IN UNNEST(SPLIT(IFNULL(dq_flags, ''), ',')) AS is_remapped     -- DQ3 (resolved)
    FROM gold_scn1.gold_fct_margin
    WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
  ),
  c1 AS (   -- C1: price per pack vs price per dose (1 row)
    SELECT
      100 * (SAFE_DIVIDE(SAFE_DIVIDE(SUM(IF(is_cur, net_sales_usd, 0)), SUM(IF(is_cur, units, 0))),
                         SAFE_DIVIDE(SUM(IF(NOT is_cur, net_sales_usd, 0)), SUM(IF(NOT is_cur, units, 0)))) - 1) AS pack_price_chg_pct,
      100 * (SAFE_DIVIDE(SAFE_DIVIDE(SUM(IF(is_cur, net_sales_usd, 0)), SUM(IF(is_cur, doses, 0))),
                         SAFE_DIVIDE(SUM(IF(NOT is_cur, net_sales_usd, 0)), SUM(IF(NOT is_cur, doses, 0)))) - 1) AS dose_price_chg_pct
    FROM f
  ),
  c2 AS (   -- C2: stocking-timing months in the current window, only for customers that bought in scope.
            -- The flag is customer x month: gold has no molecule split for it.
    SELECT STRING_AGG(CONCAT(customer_id, ' ', FORMAT_DATE('%b-%y', month)), ', ' ORDER BY customer_id, month) AS stocking_months,
           COUNT(*) AS n_flags
    FROM gold_scn1.gold_customer_monthly
    WHERE month BETWEEN p_period_start AND p_period_end AND stocking_timing_flag
      AND customer_id IN (SELECT DISTINCT customer_id FROM f WHERE is_cur)
  ),
  c5g AS (  -- C5: estimated and remapped shares for the whole scope and for each customer, molecule, segment, channel
    SELECT g.level, g.scope_key,
      100 * SAFE_DIVIDE(SUM(IF(is_estimated, ABS(net_sales_usd), 0)), SUM(ABS(net_sales_usd))) AS estimated_share_pct,
      100 * SAFE_DIVIDE(SUM(IF(is_remapped,  ABS(net_sales_usd), 0)), SUM(ABS(net_sales_usd))) AS remapped_share_pct
    FROM f, UNNEST([
      STRUCT('scope' AS level, scope_label AS scope_key),
      STRUCT('customer', CONCAT('customer: ', customer_id)),
      STRUCT('molecule', CONCAT('molecule: ', molecule_id)),
      STRUCT('segment',  CONCAT('segment: ', molecule_segment)),
      STRUCT('channel',  CONCAT('channel: ', channel))]) AS g
    WHERE g.level = 'scope' OR g.scope_key <> scope_label
    GROUP BY g.level, g.scope_key
  ),
  c5 AS (
    SELECT
      MAX(IF(level = 'scope', estimated_share_pct, NULL)) AS estimated_share_pct,
      MAX(IF(level = 'scope', remapped_share_pct,  NULL)) AS remapped_share_pct,
      ARRAY_AGG(IF(estimated_share_pct >= c5_min, scope_key, NULL) IGNORE NULLS ORDER BY scope_key) AS capped_scopes,
      ARRAY_AGG(IF(level <> 'scope' AND estimated_share_pct > 0,
                   STRUCT(scope_key AS scope, ROUND(estimated_share_pct, 2) AS estimated_share_pct), NULL)
                IGNORE NULLS ORDER BY estimated_share_pct DESC) AS estimated_by_scope
    FROM c5g
  ),
  c5m AS (  -- C5: data-quality issues recorded for the months (month level)
    SELECT ARRAY_AGG(DISTINCT x IGNORE NULLS) AS dq_issue_ids
    FROM gold_scn1.gold_pnl_monthly, UNNEST(dq_issue_ids) AS x
    WHERE month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), 'C1', 'CHECKS', 'pack-size mix', scope_label, CAST(NULL AS FLOAT64), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         IF(ABS(pack_price_chg_pct - dose_price_chg_pct) > c1_gap, 'check_fired', 'check_passed'),
         CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         IF(ABS(pack_price_chg_pct - dose_price_chg_pct) > c1_gap,
            'Pack-size mix moved: use price per dose, not price per pack', NULL),
         TO_JSON(STRUCT(pack_price_chg_pct, dose_price_chg_pct)), call_text, CURRENT_TIMESTAMP()
  FROM c1
  WHERE run_c1
  UNION ALL
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C2', 'CHECKS', 'stocking timing', scope_label, NULL, NULL, NULL, NULL,
         IF(n_flags > 0, 'check_fired', 'check_passed'), NULL, NULL, NULL,
         IF(n_flags > 0,
            CONCAT(IF(p_scope_type IN ('molecule', 'segment'),
                      'Customer-level flag (gold has no molecule split), for customers that bought in scope. ', ''),
                   'Volume dips that recover are timing, not lost share: ', stocking_months), NULL),
         TO_JSON(STRUCT(n_flags, stocking_months, 'customer' AS flag_level)), call_text, CURRENT_TIMESTAMP()
  FROM c2
  WHERE run_c2
  UNION ALL
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C5', 'CHECKS', 'data quality', scope_label, NULL, NULL, NULL, NULL,
         IF(ARRAY_LENGTH(capped_scopes) > 0, 'check_fired', 'check_passed'), NULL, NULL, NULL,
         CASE
           WHEN ARRAY_LENGTH(capped_scopes) > 0 THEN
             FORMAT('Estimated deductions (DQ2) are %.1f%% of net sales in scope; cap at B only the findings whose scope is in capped_scopes (%s)',
                    estimated_share_pct, ARRAY_TO_STRING(capped_scopes, ', '))
           WHEN estimated_share_pct > 0 OR remapped_share_pct > 0 THEN
             FORMAT('Caveat only, no cap: estimated deductions %.1f%% of net sales in scope (below %.1f%%); remapped pack codes %.1f%% (DQ3, resolved)',
                    estimated_share_pct, c5_min, remapped_share_pct)
         END,
         TO_JSON(STRUCT(estimated_share_pct, remapped_share_pct, c5_min AS min_estimated_share_pct,
                        capped_scopes, estimated_by_scope, c5m.dq_issue_ids)),
         call_text, CURRENT_TIMESTAMP()
  FROM c5 CROSS JOIN c5m
  WHERE run_c5;
END;
```

### 5.9 M11: `proc_m11_service` (live 10 Dec)
- **Scopes:** portfolio, molecule, segment. YoY only. Migration `2026-12-10_proc_m11_service.sql`.
- **Reads:** `gold_fct_margin` (`units`, `units_ordered`), added up to medicine × month; then joined to `gold_market_monthly` (`our_share_pct`, `market_units`) on its full key.
- **Fill rate** = `SUM(units) / SUM(units_ordered)`.
- **Test for H9**, for each molecule that lost market share: supported if the fill rate 1–2 months before dropped by ≥3 pp; contradicted if it stayed within ±1 pp; otherwise inconclusive. Thresholds come from H9's `params`.
- **Writes:** one H9 row (driver `service`), effect in USD. Seed 42: contradicted, B.

### 5.9a M14: `proc_m14_exit` (live 10 Dec)
- **Scopes:** portfolio, molecule, segment. YoY only. Migrations `2026-12-10_gold_shortage_monthly.sql` and `2026-12-10_proc_m14_exit.sql`.
- **Events:** a month where `gold_market_monthly.n_competitors` falls (competitor exit), or where the molecule goes on `gold_shortage_monthly` (shortage).
- **Test for H12:** list price per dose (`gold_fct_margin`) in the 3 months after each event vs the 3 months before. Supported if it rose ≥3%; contradicted if no event in scope or it stayed within ±1%. Thresholds come from H12's `params`.
- **Writes:** one H12 row (driver `supply`); `evidence.events` lists each event with its type. Seed 42: contradicted, B (no exit or shortage in the data).

### 5.9b M15: `proc_m15_business_unit` (live 10 Dec)
- **Scope:** portfolio only. YoY only. Migrations `2026-12-10_gold_business_unit_monthly.sql` and `2026-12-10_proc_m15_business_unit.sql`.
- **Reads:** `gold_business_unit_monthly` (US Generics from the official P&L, plus the rest of the company). Measure: gross profit for margin metrics, net sales otherwise.
- **Test for H8:** supported if the rest of the company moves the same way as the company total and is ≥10% of the company-wide change; contradicted if it stays within ±2% of last year or moves the other way. Thresholds come from H8's `params`.
- **Writes:** one H8 row (driver `outside US generics`), effect in INR. Seed 42: contradicted, A (the rest of the company is flat, so the whole change sits in US generics).

### 5.10 `proc_metric_value`: the value of a metric (B3, question types Q15–Q17)

**Reads:** `gold_fct_margin`, or `gold_market_monthly` with `gold_dim_molecule` for `market_share`.

**What it does:** works out one `meta_metric` for the scope, in the window and the same months a year earlier.
- The 12 formulas are written out in the procedure (no dynamic SQL), so it runs as an authorized routine and only runs known calculations. It refuses a metric it has no branch for.
- `market_share` has no customer or channel split, so those scopes are refused.

**Writes:** 3 `measured` rows, `method_id = 'VALUE'`: `⟨metric⟩ (current)`, `(comparison)` and `(change)`.
- `contribution_value` is in the metric's unit (`INR`, `USD`, `pct`, `packs`).
- `evidence` holds `value_display` (INR in Rs Cr), `change_pp` for percentages, `change_pct` for amounts, row counts and the formula.
- A window with no data (before Oct-23) gives NULL with a caveat.
- Re-running for the same metric, scope and period replaces only those 3 rows, so one run can hold several metrics.

**Tested 1 Dec:** FY vs PY values equal `vw_kpi_summary` exactly (net sales Rs 6,884.3 Cr vs 7,475.3 Cr; GM 58.885% vs 64.840%; GTN 23.567% vs 22.498%; market share 34.25% vs 34.99%).

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_metric_value(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- B3: the value of one meta_metric for the scope, in the window and the same months a year earlier.
  -- Writes 3 measured rows (current, comparison, change). The formulas below are the meta_metric.formula_sql
  -- formulas written out (no dynamic SQL), so the procedure works as an authorized routine and runs only
  -- known calculations. A new meta_metric row needs a matching branch here (the procedure refuses it otherwise).
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_metric_value(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE m STRUCT<name STRING, unit STRING, display_unit STRING, gold_table STRING, formula_sql STRING>;
  DECLARE v STRUCT<value_cur FLOAT64, value_cmp FLOAT64, rows_cur INT64, rows_cmp INT64>;
  DECLARE divisor FLOAT64;

  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET m = (SELECT AS STRUCT name, unit, display_unit, gold_table, formula_sql
           FROM meta_scn1.meta_metric WHERE metric_id = p_metric_id);
  IF m.name IS NULL THEN
    RAISE USING MESSAGE = FORMAT('Unknown metric: %s', IFNULL(p_metric_id, 'NULL'));
  END IF;
  IF p_metric_id NOT IN ('net_sales', 'gross_sales', 'gross_profit', 'units', 'gm_pct', 'run_rate_gm_pct',
                         'cc_gm_pct_revenue_only', 'gtn_pct', 'chargeback_rate', 'net_price_per_dose',
                         'unit_cost', 'market_share') THEN
    RAISE USING MESSAGE = FORMAT('No calculation for metric %s in proc_metric_value yet', p_metric_id);
  END IF;
  SET divisor = IF(m.display_unit = 'Rs Cr', 1e7, 1);

  IF m.gold_table = 'gold_fct_margin' THEN
    SET v = (
      WITH w AS (   -- the fact added up to one row per window
        SELECT month BETWEEN p_period_start AND p_period_end AS is_cur, COUNT(*) AS n,
          SUM(net_sales_inr) AS ns_inr, SUM(net_sales_inr_cc) AS ns_cc, SUM(cogs_inr) AS cogs,
          SUM(one_off_provision_inr) AS one_off, SUM(gross_profit_inr) AS gp, SUM(run_rate_gross_profit_inr) AS rr_gp,
          SUM(gross_sales_inr) AS gs_inr, SUM(chargebacks_usd) AS cb_usd, SUM(gross_sales_usd) AS gs_usd,
          SUM(deductions_usd) AS ded_usd, SUM(net_sales_usd) AS ns_usd, SUM(doses) AS doses, SUM(units) AS units
        FROM gold_scn1.gold_fct_margin
        WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
          AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
        GROUP BY 1
      ),
      x AS (
        SELECT is_cur, n,
          CASE p_metric_id
            WHEN 'net_sales'              THEN ns_inr
            WHEN 'gross_sales'            THEN gs_inr
            WHEN 'gross_profit'           THEN gp
            WHEN 'units'                  THEN units
            WHEN 'gm_pct'                 THEN 100 * SAFE_DIVIDE(gp, ns_inr)
            WHEN 'run_rate_gm_pct'        THEN 100 * SAFE_DIVIDE(rr_gp, ns_inr)
            WHEN 'cc_gm_pct_revenue_only' THEN 100 * SAFE_DIVIDE(ns_cc - cogs - one_off, ns_cc)
            WHEN 'gtn_pct'                THEN 100 * SAFE_DIVIDE(ded_usd, gs_usd)
            WHEN 'chargeback_rate'        THEN 100 * SAFE_DIVIDE(cb_usd, gs_usd)
            WHEN 'net_price_per_dose'     THEN SAFE_DIVIDE(ns_usd, doses)
            WHEN 'unit_cost'              THEN SAFE_DIVIDE(cogs, doses)
          END AS value
        FROM w
      )
      SELECT AS STRUCT MAX(IF(is_cur, value, NULL)) AS value_cur, MAX(IF(NOT is_cur, value, NULL)) AS value_cmp,
             IFNULL(MAX(IF(is_cur, n, NULL)), 0) AS rows_cur, IFNULL(MAX(IF(NOT is_cur, n, NULL)), 0) AS rows_cmp
      FROM x);
  ELSEIF m.gold_table = 'gold_market_monthly' THEN
    IF p_scope_type IN ('customer', 'channel') THEN
      RAISE USING MESSAGE = 'Market share has no customer or channel split';
    END IF;
    SET v = (
      WITH w AS (   -- same filter as vw_kpi_summary: months where our share is known
        SELECT k.month BETWEEN p_period_start AND p_period_end AS is_cur, COUNT(*) AS n,
               100 * SAFE_DIVIDE(SUM(k.our_share_pct / 100 * k.market_units), SUM(k.market_units)) AS value
        FROM gold_scn1.gold_market_monthly k
        JOIN gold_scn1.gold_dim_molecule d ON d.molecule_id = k.molecule_id
        WHERE (k.month BETWEEN p_period_start AND p_period_end OR k.month BETWEEN cmp_start AND cmp_end)
          AND k.our_share_pct IS NOT NULL
          AND engine_scn1.in_scope(p_scope_type, p_scope_id, k.molecule_id, NULL, d.molecule_segment, NULL)
        GROUP BY 1
      )
      SELECT AS STRUCT MAX(IF(is_cur, value, NULL)) AS value_cur, MAX(IF(NOT is_cur, value, NULL)) AS value_cmp,
             IFNULL(MAX(IF(is_cur, n, NULL)), 0) AS rows_cur, IFNULL(MAX(IF(NOT is_cur, n, NULL)), 0) AS rows_cmp
      FROM w);
  ELSE
    RAISE USING MESSAGE = FORMAT('Metric %s reads %s, which proc_metric_value does not support', p_metric_id, m.gold_table);
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings
  WHERE run_id = p_run_id AND method_id = 'VALUE' AND metric_id = p_metric_id
    AND scope = scope_label AND period_scope = period_label;

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), CAST(NULL AS STRING), 'VALUE',
         FORMAT('%s (%s)', m.name, r.part), scope_label, r.value, m.unit,
         CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         'measured', CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         r.caveat,
         TO_JSON(STRUCT(p_metric_id AS metric_id, r.part, r.window_start, r.window_end, r.value,
                        r.value / divisor AS value_display, m.display_unit, m.unit,
                        v.value_cur, v.value_cmp,
                        IF(m.unit = 'pct', v.value_cur - v.value_cmp, NULL)                        AS change_pp,
                        IF(m.unit = 'pct', NULL, 100 * SAFE_DIVIDE(v.value_cur - v.value_cmp, ABS(v.value_cmp))) AS change_pct,
                        v.rows_cur, v.rows_cmp, m.formula_sql)),
         call_text, CURRENT_TIMESTAMP()
  FROM UNNEST([
    STRUCT('current' AS part, p_period_start AS window_start, p_period_end AS window_end, v.value_cur AS value,
           IF(v.rows_cur = 0, 'No data in the current window', CAST(NULL AS STRING)) AS caveat),
    STRUCT('comparison', cmp_start, cmp_end, v.value_cmp,
           IF(v.rows_cmp = 0, 'No data in the comparison window (data starts Oct-23)', NULL)),
    STRUCT('change', p_period_start, p_period_end, v.value_cur - v.value_cmp,
           IF(v.rows_cur = 0 OR v.rows_cmp = 0, 'Change not available: a window has no data', NULL))]) AS r;
END;
```

### 5.11 `proc_record_not_tested`: record a hypothesis that can't be tested (A1, rules R8 and R9)

**Signature:** `(p_run_id, p_question_id, p_metric_id, p_hypothesis_id, p_reason)`, with `p_reason` either `'no_data'` (R8) or `'no_live_method'` (R9).

**Why a procedure:** the agent's account has no grant on `gold_scn1`, so it writes these rows through this authorized procedure. The reason is checked against the registries, so it can't be used to write anything else:
- `no_data` is refused when the hypothesis has `data_available = TRUE`;
- `no_live_method` is refused when any of its methods is `live`;
- any other reason is refused.

**Writes:** 1 row, `verdict = 'not_tested'`, grade D, `driver` = the hypothesis family, with the reason and the hypothesis's methods in `evidence`.

```sql
CREATE OR REPLACE PROCEDURE engine_scn1.proc_record_not_tested(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_hypothesis_id STRING, p_reason STRING)
BEGIN
  -- Rules R8 (no data) and R9 (no live method): the AI layer records a hypothesis it could not test.
  -- The reason is checked against the registries, so this cannot be used to write any other finding.
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_record_not_tested(%T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_hypothesis_id, p_reason);
  DECLARE h STRUCT<family STRING, statement STRING, data_available BOOL, method_ids ARRAY<STRING>, explains_components ARRAY<STRING>>;
  DECLARE live_methods ARRAY<STRING>;

  IF p_run_id IS NULL OR TRIM(p_run_id) = '' THEN
    RAISE USING MESSAGE = 'p_run_id is required';
  END IF;
  IF p_question_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM meta_scn1.meta_question WHERE question_id = p_question_id) THEN
    RAISE USING MESSAGE = FORMAT('Unknown question: %s', p_question_id);
  END IF;
  SET h = (SELECT AS STRUCT family, statement, data_available, method_ids, explains_components
           FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = p_hypothesis_id AND status = 'active');
  IF h.statement IS NULL THEN
    RAISE USING MESSAGE = FORMAT('Unknown or inactive hypothesis: %s', IFNULL(p_hypothesis_id, 'NULL'));
  END IF;
  SET live_methods = ARRAY(SELECT m.method_id FROM UNNEST(h.method_ids) AS id
                           JOIN meta_scn1.meta_method m ON m.method_id = id
                           WHERE m.status = 'live' ORDER BY m.method_id);

  IF p_reason = 'no_data' THEN
    IF IFNULL(h.data_available, TRUE) THEN
      RAISE USING MESSAGE = FORMAT('%s has data_available = TRUE: test it instead (R8 applies only when FALSE)', p_hypothesis_id);
    END IF;
  ELSEIF p_reason = 'no_live_method' THEN
    IF ARRAY_LENGTH(live_methods) > 0 THEN
      RAISE USING MESSAGE = FORMAT('%s has live method(s) %s: run them instead (R9)', p_hypothesis_id, ARRAY_TO_STRING(live_methods, ', '));
    END IF;
  ELSE
    RAISE USING MESSAGE = 'p_reason must be no_data (R8) or no_live_method (R9)';
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings
  WHERE run_id = p_run_id AND hypothesis_id = p_hypothesis_id AND verdict = 'not_tested';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, CAST(NULL AS STRING), CAST(NULL AS STRING),
         p_hypothesis_id, CAST(NULL AS STRING), CAST(NULL AS STRING),
         LOWER(h.family), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         'not_tested', 'D', CAST(NULL AS STRING), CAST(NULL AS STRING),
         IF(p_reason = 'no_data',
            'Not enough data to test this (R8): no conclusion either way',
            FORMAT('No live method to test this yet (R9): needs %s', ARRAY_TO_STRING(h.method_ids, ', '))),
         TO_JSON(STRUCT(p_reason AS reason, h.statement, h.data_available, h.method_ids, h.explains_components)),
         call_text, CURRENT_TIMESTAMP();
END;
```

---

## 6. Python and BigQuery ML methods

These run outside SQL but follow **the same contract**:
- **Input:** the same 8 parameters, as JSON.
- **Read:** only the 10 gold tables, through the BigQuery client.
- **Write:** rows to `gold_driver_findings` with the same columns, including a new `finding_id`.

| Method | Service | Reads | What it writes |
|---|---|---|---|
| M2 Shapley bridge | Cloud Run `/m2-bridge` (Python) | `gold_fct_margin`, added up to SKU × customer for each window | One `measured` row per component (volume, list price, GTN, mix, unit cost, one-offs, FX), plus a `residual` row. `contribution_pp` is **exact GM points**. The components add up to the total change. |
| M6 difference-in-differences | Cloud Run `/m6-did` (statsmodels) | `gold_market_monthly` + `gold_dim_molecule` + the fact added up to medicine × month | H2 rows graded **A** when the treated-vs-control effect is significant |
| M10 change-point | Cloud Run `/m10-changepoint` (ruptures) | `gold_fct_margin` added up to month (or `vw_monthly_trend`) | `measured` rows: when the break happened, and its size |
| M12 what-if | Cloud Run `/m12-whatif` (Monte Carlo) | `vw_margin_floor`, `gold_fct_margin` | Full simulation output in the AI team's app-state store; plus one summary finding per scenario in `gold_driver_findings`, with P10/P50/P90 in `evidence` |

M13 forecast (BigQuery ML):

```sql
CREATE OR REPLACE MODEL engine_scn1.m13_net_sales_forecast
OPTIONS (model_type = 'ARIMA_PLUS',
         time_series_timestamp_col = 'month',
         time_series_data_col = 'net_sales_inr',
         data_frequency = 'MONTHLY',
         auto_arima = TRUE) AS
SELECT month, SUM(net_sales_inr) AS net_sales_inr     -- 1 row per month
FROM gold_scn1.gold_fct_margin
GROUP BY month;

-- 6-month forecast with an 80% interval
SELECT forecast_timestamp, forecast_value, prediction_interval_lower_bound, prediction_interval_upper_bound
FROM ML.FORECAST(MODEL engine_scn1.m13_net_sales_forecast,
                 STRUCT(6 AS horizon, 0.8 AS confidence_level));
```

36 months is a short history for forecasting, so present M13 as indicative (`max_confidence = C`).

---

## 7. One complete run, end to end

**Question:** *"Why are sales down 3% last quarter?"*
- It matches **Q01**, metric `net_sales`.
- The period is Jul–Sep 2026, compared with Jul–Sep 2025.

The AI layer makes these calls in this order: the order comes from `meta_selection_rule`, and the procedure names from `meta_method`.

```sql
-- R1: always first
CALL engine_scn1.proc_m1_reconcile('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
--   -> if the C6 row says check_fired, STOP and report a data problem
-- M2 via Cloud Run (exact bridge)
CALL engine_scn1.proc_m4_pareto   ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_checks      ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);

-- R2: price hypotheses -> M3 before M5 / M7
CALL engine_scn1.proc_m3_gtn        ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m5_entry_event('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m7_contract   ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m9_cost_fx    ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m11_service   ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m14_exit      ('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
CALL engine_scn1.proc_m15_business_unit('run-0042', 'Q01', 'net_sales', DATE '2026-07-01', DATE '2026-09-01', 'YoY', NULL, NULL);
```

Hypotheses it can't test at the question's scope are recorded, not skipped. At portfolio scope every cause is testable; for a molecule question, H8 would be:

```sql
CALL engine_scn1.proc_record_not_tested_with_scope('run-0042', 'Q01', 'net_sales', 'H8', 'scope_not_supported', 'molecule');
```

Then the AI reads the results through the authorized function (it has no grant on gold):

```sql
SELECT finding_id, parent_finding_id, hypothesis_id, check_id, method_id, driver, scope, contribution_value,
       contribution_unit, contribution_pp, verdict, confidence_grade, structural_or_transient, caveats, evidence
FROM engine_scn1.tvf_findings('run-0042')
ORDER BY check_id IS NULL, ABS(contribution_pp) DESC;
```

**The shape of the output.** These rows are illustrative only, not real results:

| hypothesis_id | check_id | method_id | driver | scope | contribution_pp | verdict | grade | caveats |
|---|---|---|---|---|---|---|---|---|
| | C6 | M1 | P&L reconciliation | portfolio | | check_passed | | |
| | C5 | CHECKS | data quality | portfolio | | check_passed | | Caveat only: remapped pack codes 1.8% (DQ3, resolved); no estimated data in Jul–Sep |
| H2 | | M5 | competitor entry | molecule: MOL-00n | −a.a | supported | B | |
| H3 | | M3 | gross-to-net (all deductions) | portfolio | −b.b | supported | A | |
| H4 | | M7 | contract resets at large buyers | portfolio | −c.c | supported | B | |
| H7 | | M9 | exchange rate | portfolio | +d.d | supported | A | Revenue-side FX only |
| H9 | | M11 | service | portfolio | | contradicted | B | |
| H12 | | M14 | supply | portfolio | | contradicted | B | No competitor exit or drug shortage in scope |
| H11 | | M7 | buyer consolidation | portfolio | | contradicted | B | No buyer consolidation in scope |
| H8 | | M15 | outside US generics | portfolio | | contradicted | A | The rest of the company did not drive the change; it sits inside US generics |

Finally:
- **The residual:** the AI computes the unexplained share as defined in §2.8: the M2 components that no supported hypothesis explains, in absolute values. If it's over 10%, rule R6 starts `run-0042-r2`, scoped to the top M4 loss cells inside those components.
- **The answer:** the AI writes it from these rows only, and states the measured change (from `proc_metric_value`), not the user's own figure.

---

## 8. Build order and tests

| Step | What | Test |
|---|---|---|
| 1 | Build the 7-table gold layer (`SCENARIO1_GOLD_LAYER.md` §6) | Its cardinality checks (§5 there) return no rows |
| 2 | Create `meta_scn1` and the 10 tables; load the CSVs | Integrity queries in §2.11 return 0 rows |
| 3 | Create `engine_scn1`, `in_scope`, `grade`, `tvf_base`, `tvf_findings`, `tvf_entities` | `tvf_base` over FY vs PY equals `vw_kpi_summary` net sales and GP; an unknown scope type raises an error |
| 4 | `proc_m1_reconcile` | C6 passes for every quarter. H10 is supported for the Jan–Mar 2026 quarter (the Mar-26 one-off). |
| 5 | `proc_m3_gtn` | The 4 deduction rows add up to the H3 row. H3 row + list-price row = (net price per dose change) × current doses. |
| 6 | `proc_m4_pareto` | Run on FY vs PY with `metric_id = 'gm_pct'`: the top cells match a direct `GROUP BY molecule_id, customer_id` on the fact |
| 7 | `proc_m5_entry_event`, `proc_m7_contract`, `proc_m9_cost_fx`, `proc_checks` | Run on FY vs PY. Score the verdicts against `eval_scn1` **using a separate scoring query**, never inside the procedures. |
| 8 | `proc_m8_cohort` | Early gap is more negative than the later gap |
| 8b | `proc_metric_value`, `proc_record_not_tested` | Values equal `vw_kpi_summary`; `no_data` on H1 and `no_live_method` on H7 are refused |
| 9 | After every run: `SELECT run_id, finding_id, COUNT(*) FROM gold_scn1.gold_driver_findings GROUP BY 1, 2 HAVING COUNT(*) > 1` | 0 rows |
| 10 | Mark each method `status = 'live'` in `meta_method` | Integrity check (d) returns 0 rows |
| 11 | Authorize the 10 procedures (`routineDataEditor`) and the 3 table functions on `gold_scn1`; check the access list after every deploy. Give the agent account no grant on gold (see the handoff, §5). | Calls from the agent account succeed; its direct reads of gold, `silver_scn1` and `eval_scn1` fail (to run once `ai-agent-scn1` exists) |
