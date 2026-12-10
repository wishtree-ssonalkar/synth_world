# Scenario 1 — US Generics Margin Erosion: Data & AI Layer Handoff

**Audience:** AI engineer building the hypothesis engine and AI layer
**Status:** Bronze, silver, gold, the registries (`meta_scn1`) and the procedures (`engine_scn1`) are all built in BigQuery. Last change 2 Dec 2026: R10, the R6 direction test, `mix` on H1/H2, `supported_scopes`, the `molecule_customer` scope, and `tvf_entities` authorized on gold.
**Data:** All figures are **synthetic** demo data, made by a seeded generator. They are not real company data.

---

## 1. What we are building

The AI answers "why" questions from a CFO or commercial lead, for example:

> *"Why did gross margin fall from last year?"* or *"Why are sales down 3% last quarter?"*

It answers them **by testing hypotheses on governed data**, not by reasoning from memory. The guiding principles:

1. **The AI never calculates.** BigQuery procedures (and a few Python services) do the maths and write results to a findings table.
2. **The AI only explains stored findings.** Every number in an answer must come from a gold table or from `gold_driver_findings` (rule BR-43).
3. **The rules live in data, not in prompts.** Questions, metrics, hypotheses, methods, checks and selection rules are rows in registry tables (`meta_scn1`). To change a rule, you change a row, not the AI.
4. **The answer key is out of reach.** The engine never reads `eval_scn1`.

### Scenario facts (seed 42)

| Item | Value |
|---|---|
| History | 36 months, Oct-23 to Sep-26 |
| Periods (`analysis_period`) | `PRE` = Oct-23 to Sep-24; `PY` = Oct-24 to Sep-25; `FY` = Oct-25 to Sep-26 |
| Gross margin | PRE 65.36% → PY **64.84%** → FY **58.88%** (−5.96 pp) |
| Constant-currency GM, FY (revenue at the PY average USD/INR) | 58.36% |
| Portfolio | 60 molecules, US generics only |

---

## 2. GCP environment

| Item | Value |
|---|---|
| Project | `agentic-sales-515705` |
| Location | `asia-south1` (every dataset) |
| Do not touch | `engines`, `marts`, `memory`, `ops`, `raw`. These belong to other work. |

### Datasets

| Dataset | Purpose | Status | Engine access |
|---|---|---|---|
| `bronze_scn1` | Raw files as delivered, data-quality traps included | Built | None |
| `silver_scn1` | Cleaned, de-duplicated, conformed (17 tables) | Built | None |
| `gold_scn1` | Business-ready tables for dashboards and the engine (7 tables + 7 views; today 18 tables, to migrate) | Built (18-table version) | **Read**, plus **write on `gold_driver_findings` only** |
| `meta_scn1` | Registries: the AI's rulebook | Built (11 tables) | Read |
| `engine_scn1` | Stored procedures and BigQuery ML models | Built (10 procedures, 5 helpers) | Execute routines |
| `eval_scn1` | Answer key (`clean_*` tables) for scoring the engine | Built | **No access, ever** |

---

## 3. Medallion layers

### Bronze (`bronze_scn1`)
The delivered CSVs, loaded as they are. They contain four deliberate **data-quality traps**:
- a SKU code change;
- a cost-centre code change;
- two months of missing wholesaler deductions;
- about 0.3% duplicate rows.

### Silver (`silver_scn1`): 17 tables

| Group | Tables |
|---|---|
| Helpers | `dim_period`, `sku_xref`, `map_cost_centre` |
| Dimensions | `dim_sku`, `dim_molecule`, `dim_customer`, `dim_contract_calendar` |
| External | `ext_fx_monthly`, `ext_market_monthly`, `ext_competitor_events`, `pnl_us_generics_monthly` |
| Facts | `fact_sales_monthly`, `fact_cogs_monthly`, `fact_provisions`, `fact_utilisation_monthly`, `fact_service_monthly` |
| Data quality | `dq_issues` (DQ1–DQ4: one row per trap found and how it was fixed) |

What silver fixes:
- **Duplicates:** removed at the grain.
- **Old SKU and cost-centre codes:** mapped to the current codes. `is_sku_remapped` marks the affected rows.
- **Missing wholesaler deductions:** filled from the P&L gap, then split using the rates in the neighbouring months. `deduction_source = 'imputed_from_pnl'` marks those rows.
- **Result:** silver ties to the official P&L within **0.008%** in every month. Bronze was 26% off.

### Gold (`gold_scn1`): 10 tables

Gold is a **star**: one central fact table, eight context tables (each holding exactly one row per key), and the results table. **The engine and the dashboards read only these 10 tables** (plus views on them). **The AI gets its numbers only through procedures and findings; only procedures and methods query gold tables.** The full design, build SQL and cardinality checks are in `SCENARIO1_GOLD_LAYER.md`.

| # | Table | One row per… | Primary key | Rows | What it holds |
|---|---|---|---|---|---|
| 1 | `gold_fct_margin` | pack × customer × month | `month, sku_id, customer_id` | 20,248 | **The central fact.** Every money figure lives only here: units, doses, gross sales, each deduction type, net sales (USD, INR, constant-currency INR), cost by type, one-offs, gross profit, price per dose, units ordered and backorders, `dq_flags`. |
| 2 | `gold_dim_molecule` | medicine | `molecule_id` | 60 | Medicine group (segment), class, launch date, first competitor entry, `is_control` |
| 3 | `gold_market_monthly` | medicine × month | `month, molecule_id` | 2,160 | Market units, our share, number of competitors, price index, months since entry |
| 4 | `gold_customer_monthly` | customer × month | `month, customer_id` | 288 | Contract in force, nearest contract reset, months from reset, stocking-timing flag |
| 5 | `gold_plant_monthly` | factory line × month | `month, line_id` | 432 | Capacity, utilisation, fixed / material / variable cost, fixed cost per unit |
| 6 | `gold_pnl_monthly` | month | `month` | 36 | The calendar; official P&L vs our detail (`reconciles`), one-off items, USD/INR rate, data-quality issues for the month |
| 7 | `gold_driver_findings` | finding | `run_id, finding_id` | 0 | Results, written only by the calculations (schema below) |
| 8 | `gold_shortage_monthly` | medicine × month | `month, molecule_id` | 2,160 | Whether the medicine is on the drug shortage list that month (added 10 Dec, read by M14) |
| 9 | `gold_buyer_group_monthly` | customer × month | `month, customer_id` | 288 | The buying group each customer belongs to that month (added 10 Dec, read by M7 for H11) |
| 10 | `gold_business_unit_monthly` | business unit × month | `month, business_unit` | 72 | Company net sales and gross profit: US Generics (official P&L) and the rest of the company (added 10 Dec, read by M15 for H8) |

**Relationships:** every context table is on the "one" side of a one-to-many link to `gold_fct_margin`:
- `molecule_id` → `gold_dim_molecule`;
- `month + molecule_id` → `gold_market_monthly` and `gold_shortage_monthly`;
- `month + customer_id` → `gold_customer_monthly` (and from there `gold_buyer_group_monthly`);
- `month + line_id` → `gold_plant_monthly`;
- `month` → `gold_pnl_monthly` (and from there `gold_business_unit_monthly`).

**Join rules:** join on the full key, and add the fact up to the context table's grain before combining their numbers. These rules make double counting impossible.

**Dashboards** use 7 views on these tables (`vw_kpi_summary`, `vw_monthly_trend`, `vw_segment_mix`, `vw_customer_performance`, `vw_molecule_performance`, `vw_signals`, `vw_margin_floor`). They store no data.

**Analysis shapes** are no longer stored. Gross-to-net, biggest losses, launch cohorts and the price/volume/mix inputs are worked out inside each procedure from `gold_fct_margin`, for any period.

**How molecules are segmented** (rules BR-14 to BR-19). The first rule that matches wins:
1. **Exclusivity loss:** `exclusivity_status` is not null.
2. **New entrant:** the molecule had a competitor `Launch` event while in our portfolio.
3. **Launch:** `launch_date` is not null.
4. **Mature or Tail:** the remaining molecules are ranked by PY gross profit. Those making up the top 80% of cumulative gross profit are Mature; the rest are Tail.

Out-of-portfolio competitor events are ignored.

#### Results table schema

```sql
gold_driver_findings (
  run_id STRING, finding_id STRING,          -- primary key
  question_id STRING, metric_id STRING, hypothesis_id STRING, check_id STRING, method_id STRING,
  period_scope STRING, comparison STRING, driver STRING, scope STRING,
  contribution_value FLOAT64,      -- in contribution_unit
  contribution_unit STRING,        -- USD net sales | INR net sales | INR gross profit (value rows: INR | USD | pct | packs)
  contribution_pp FLOAT64,         -- points of growth (sales) or roughly GM points (profit); exact GM points from M2
  share_of_change FLOAT64,         -- this driver's share of the total change
  verdict STRING,                  -- supported | contradicted | inconclusive | measured | check_passed | check_fired | not_tested
  confidence_grade STRING,         -- A | B | C | D
  structural_or_transient STRING,
  expected_duration STRING,
  caveats STRING,                  -- data-quality badges, checks that fired
  evidence JSON,                   -- the measured values behind the verdict
  evidence_query STRING,           -- the CALL that produced the row
  analyst_override STRING,
  created_at TIMESTAMP,
  parent_finding_id STRING         -- breakdown rows: the verdict row they break down (their hypothesis_id is NULL)
)
```
Only verdict and not-tested rows carry a `hypothesis_id`, so counting or summing by hypothesis never double counts.
### Key business rules the AI must respect

| Rule | Definition |
|---|---|
| Gross margin (BR-09) | GM = (net sales INR − COGS INR − one-off provisions) ÷ net sales INR |
| COGS per customer (BR-07) | Cost exists only per SKU and month, so it is split across customers by their share of units. |
| Provisions (BR-08) | Add only provisions with `included_in_unit_cost = false`. The others are already inside unit cost. |
| Run-rate GM (BR-10) | GM without the one-off (non-recurring) items |
| Constant currency (BR-11) | Restate FY at the PY average USD/INR rate |
| Price comparisons (BR-12, BR-35) | Always compare **price per dose**, never price per pack. This keeps pack-size mix out of price. |
| Seasonality (BR-34) | Compare year on year only, never with the previous month. |
| Price vs GTN (BR-28) | A price effect needs a change in **list** price. A change in a deduction rate is a GTN effect. |
| Structural vs transient (BR-36) | Exclusivity loss and new-entrant erosion are structural. A contract reset lasts until the next cycle. Launch dilution, one-offs and FX are transient. |
| Reconciliation gate (BR-42) | Any month with a detail vs P&L gap over 0.5% means stop and flag the problem, rather than analyse. |
| No number without a test (BR-43) | The narrative uses only gold or findings figures. |
| Antitrust (BR-44) | Competitor data comes only from public or licensed sources. The AI never suggests coordinating prices. |

---

## 4. Registries layer (`meta_scn1`): the AI's rulebook

These are small lookup tables. **The AI reads them and never writes to them; people maintain them.** The master copy is a CSV (or Dataform seed) per registry, kept in Git.

| # | Registry | The question it answers for the AI | Used at step | Maintained by |
|---|---|---|---|---|
| 1 | `meta_question` | "What kind of question is this?" | 1 Understand | Analytics lead |
| 2 | `meta_metric` | "What exactly does this number mean, and where is it?" | 1 Understand | Finance (mirrored to LookML) |
| 3 | `meta_driver_tree` | "What parts does this number break into?" | 2 Plan | Finance and analytics |
| 4 | `meta_hypothesis` | "What could have moved this part, and how do I know?" | 2 Plan, 5 Check | Commercial and finance experts |
| 5 | `meta_method` | "Which calculation tests this, on which table, and where does it run?" | 3 Calculate | Data and AI engineering |
| 6 | `meta_check` | "Which traps must I rule out before believing a result?" | 5 Check | Analytics lead |
| 7 | `meta_selection_rule` | "In what order do I work, and when do I stop?" | 2 Plan, 5 Check | Analytics lead |
| + | `meta_hypothesis_question` | Link table: which hypotheses can explain which questions (many-to-many) | 2 Plan | Analytics lead |
| + | `meta_feedback` | "What did people accept or reject last time?" | 2 Plan (priors), 7 Save | Written by the app |
| + | Table catalog (Dataplex tags, or `meta_table_catalog`) | "What is in each gold table: its grain and how fresh it is" | 3 Calculate | Data engineering |

### Proposed DDL

```sql
CREATE TABLE meta_scn1.meta_question (
  question_id STRING, question_text STRING, metric_id STRING,
  default_comparison STRING, allowed_scopes ARRAY<STRING>, notes STRING);

CREATE TABLE meta_scn1.meta_metric (
  metric_id STRING, name STRING, formula_sql STRING, unit STRING,
  gold_table STRING, allowed_dimensions ARRAY<STRING>, default_comparison STRING);

CREATE TABLE meta_scn1.meta_driver_tree (
  metric_id STRING, component_id STRING, parent_component_id STRING,
  sign INT64, method_id STRING);

CREATE TABLE meta_scn1.meta_hypothesis (
  hypothesis_id STRING, family STRING, statement STRING,
  explains_components ARRAY<STRING>, required_tables ARRAY<STRING>, method_ids ARRAY<STRING>,
  support_rule STRING, contradict_rule STRING, default_nature STRING,
  params JSON,                -- machine-readable thresholds the procedures read
  prior STRING, data_available BOOL,
  status STRING,              -- proposed | approved | active | retired
  source STRING, owner STRING, version INT64, valid_from DATE, valid_to DATE);
-- Full column-by-column design: SCENARIO1_REGISTRIES_AND_PROCEDURES.md, section 2

CREATE TABLE meta_scn1.meta_hypothesis_question (
  hypothesis_id STRING, question_id STRING);

CREATE TABLE meta_scn1.meta_method (
  method_id STRING, name STRING,
  runtime STRING,          -- bigquery_sql | cloud_run_python | bigquery_ml | none
  endpoint STRING,         -- procedure name or Cloud Run URL
  input_tables ARRAY<STRING>, output_table STRING,
  min_data_rule STRING, slice STRING, status STRING);   -- status: live | planned

CREATE TABLE meta_scn1.meta_check (
  check_id STRING, name STRING, rule STRING, action STRING, protects_against STRING);

CREATE TABLE meta_scn1.meta_selection_rule (
  rule_id STRING, condition STRING, action STRING, rule_order INT64);

CREATE TABLE meta_scn1.meta_feedback (
  run_id STRING, question_id STRING, hypothesis_id STRING,
  decision STRING, comment STRING, user_id STRING, created_at TIMESTAMP);
```

### 4.1 Question catalogue (`meta_question`)

| ID | Question | Metric | Default comparison | Hypotheses in scope |
|---|---|---|---|---|
| Q01 | Why did **net sales** change? | `net_sales` | Same quarter or year last year | H1, H2, H3, H4, H7, H8, H9, H11, H12 + checks |
| Q02 | Why did **gross margin %** change? | `gm_pct` | FY vs PY | H1–H12 + checks |
| Q03 | Why did **gross profit** change? | `gross_profit` | FY vs PY | H1–H12 + checks |
| Q04 | Why did **net price** fall (for the portfolio or a molecule)? | `net_price_per_dose` | YoY | H1, H2, H3, H4, H12, C1 |
| Q05 | Why did **volume** fall? | `units` | YoY | H1, H2, H4, H9, H11, C2, C4 |
| Q06 | Why did **gross-to-net** rise? | `gtn_pct` | YoY | H3, H4, H11 |
| Q07 | Why did **customer X** change? | any metric, for one customer | YoY | H3, H4, H9, H11, C2 |
| Q08 | Why did **molecule or segment X** change? | any metric, for one molecule or segment | YoY | H1, H2, H5, H6, H12, C1 |
| Q09 | Why did **unit cost or COGS** rise? | `unit_cost` | YoY | H5, H6, H7 |
| Q10 | Why did **market share** change? | `market_share` | YoY | H1, H2, H9, H11 |
| Q11 | Is it **structural or one-off**? | reads the findings | — | Labels each driver found by Q01–Q10 |
| Q12 | What is **masking** the real trend? | reads the findings | — | H7, H10, data-quality checks |
| Q13 | **When** did it start, and is it speeding up? | any metric | Monthly | M10 change-point |
| Q14 | Is it **real or a data problem**? | any metric | — | C5, C6, M1 |
| Q15 | **What was** ⟨metric⟩ in ⟨period⟩? | any metric (from the user's words) | YoY | `proc_metric_value` (answer type `value`) |
| Q16 | **What is** ⟨metric⟩ for ⟨customer, molecule, segment or channel⟩? | any metric | YoY | `proc_metric_value` |
| Q17 | **How does** ⟨metric⟩ compare with last year? | any metric | YoY | `proc_metric_value` |

- **Methods per question:** `meta_question.method_ids` lists the methods a question needs beyond its hypotheses' methods. Q01–Q10 carry R1's `[M1, M2, M4, CHECKS]`; Q13 needs `[M1, M10]`; Q15–Q17 need `[M1, VALUE, CHECKS]`. When all of them are `planned` (Q13 today), the answer names the missing method.
- **Scope:** portfolio, customer, molecule, segment and (on Q01–Q07) **channel**. Names resolve to ids with `engine_scn1.tvf_entities()`, e.g. "Wholesaler Alpha" → `customer` `CUS-W1`, "Molecule L" → `molecule` `MOL-001`. A therapeutic class (e.g. Oncology) is recognised but `scope_supported = FALSE`, so the AI says that scope isn't supported.
- **"Last quarter"** means the latest **Indian fiscal quarter** (`fiscal_quarter` in `gold_pnl_monthly`). Today that is Jul–Sep 2026 (FY27 Q2), compared with Jul–Sep 2025. The answer always states the exact months.

"What if", forecast and "what should we do?" questions follow a why-answer. They use M12, M13 and `vw_margin_floor`, not the hypothesis registry.

### 4.2 Metric definitions (`meta_metric`): starting rows

| metric_id | Formula over `gold_fct_margin` | Unit |
|---|---|---|
| `net_sales` | `SUM(net_sales_inr)` | INR (shown in ₹ Cr) |
| `gross_sales` | `SUM(gross_sales_inr)` | INR |
| `gtn_pct` | `100 * SUM(deductions_usd) / SUM(gross_sales_usd)` | % |
| `chargeback_rate` | `100 * SUM(chargebacks_usd) / SUM(gross_sales_usd)` | % |
| `gross_profit` | `SUM(gross_profit_inr)` | INR |
| `gm_pct` | `100 * SUM(gross_profit_inr) / SUM(net_sales_inr)` | % |
| `run_rate_gm_pct` | `100 * SUM(run_rate_gross_profit_inr) / SUM(net_sales_inr)` | % |
| `cc_gm_pct_revenue_only` | `100 * (SUM(net_sales_inr_cc) - SUM(cogs_inr) - SUM(one_off_provision_inr)) / SUM(net_sales_inr_cc)` (only revenue is restated) | % |
| `net_price_per_dose` | `SUM(net_sales_usd) / SUM(doses)` | USD |
| `units` | `SUM(units)` | packs |
| `unit_cost` | `SUM(cogs_inr) / SUM(doses)` | INR per dose |
| `market_share` | from `gold_market_monthly`: `our_share_pct` weighted by `market_units` | % |

GTN % is defined in **USD** everywhere, including `vw_kpi_summary`, so the dashboard and the AI show the same number.

Dimensions available on every metric: `month`, `analysis_period`, `fiscal_year`, `fiscal_quarter`, `molecule_id`, `molecule_segment`, `therapeutic_class`, `customer_id`, `customer_type`, `channel`, `sku_id`, `pack_size`, `site_id`, `line_id`.

### 4.3 Driver trees (`meta_driver_tree`)

```
net_sales ─┬─ volume ─────┬─ market size
           │              └─ our share ── (competitor entry, contract loss, service, destocking)
           ├─ list price
           ├─ gross-to-net ─┬─ chargebacks
           │                ├─ rebates
           │                ├─ returns
           │                └─ admin fees
           ├─ mix (molecule, pack size, customer)
           └─ FX (USD → INR)

gross_margin ─┬─ everything under net_sales
              ├─ unit cost ─┬─ materials (partly priced in USD)
              │             ├─ variable conversion
              │             ├─ fixed conversion ── absorption (utilisation)
              │             └─ launch cost premium
              ├─ one-off provisions
              └─ FX on cost
```

The engine always splits the change into these components first (M2). It then tests the hypotheses that explain each component.

### 4.4 Hypothesis registry (`meta_hypothesis`)

All thresholds are **starting values** to tune with the business.

| ID | Family | Hypothesis | Explains | Gold tables | Methods | Supported if | Contradicted if | Nature | Prior | Data available |
|---|---|---|---|---|---|---|---|---|---|---|
| H1 | Exclusivity loss | The exclusivity-loss molecule's decline is mostly lost volume share, plus lower price on the volume it kept | volume, list price, mix | market_monthly, fct_margin, dim_molecule | M2, M5 | FY units ≥20% below PY **and** price per dose ≥10% below PY, both stepping down after the entry event | No step after entry | Structural, multi-year | High | Yes |
| H2 | Competition | Erosion is concentrated in a few molecules after new competitors enter | list price, volume, mix | market_monthly, fct_margin, dim_molecule | M4, M5, M6 | Price per dose falls ≥5% within 6 months of entry; the entry comes **before** the decline; the decline is ≥3 pp more than in control molecules | Decline starts before entry, or controls fall just as much | Structural while the number of competitors stays high | High | Yes |
| H3 | Gross-to-net | Net price fell because of deductions, not list price | gross-to-net | fct_margin | M3 | List price moves within ±1% while the deduction rate rises ≥1 pp | List price explains >50% of the net price change | Until the next contract | Med–High | Yes |
| H4 | Contracts | Contract resets at one or two large buyers drove the losses | gross-to-net, share | customer_monthly, fct_margin | M7 | Chargeback rate steps up ≥1 pp within 1 month of a reset, with ≥70% of the effect in ≤2 customers | No step at the reset, or the effect is spread evenly | Until the next cycle (`term_months`) | Medium | Yes |
| H5 | Launches | New launches dilute margin while they ramp up | unit cost, mix | fct_margin, dim_molecule | M8 | Launch GM is ≥10 pp below Mature GM in the same class in months 0–6, and the gap narrows with age | No pattern with age | Transient, 6–12 months | Medium | Yes |
| H6 | Absorption | Lower volume on the exclusivity-loss molecule leaves fixed cost under-absorbed | fixed conversion | plant_monthly | M9 | Line utilisation down ≥10 pp **and** fixed cost per unit up ≥10% | Fixed cost per unit flat | Until the line is refilled | Medium | Yes |
| H7 | FX | A weaker INR is hiding worse underlying erosion | FX | pnl_monthly, fct_margin | M9, M2 | Constant-currency change is ≥0.5 pp worse than reported | No gap between reported and constant currency | Transient (follows USD/INR) | Medium | Yes |
| H8 | Scope | Part of the decline is outside US generics | — | business_unit_monthly | M15 (portfolio only) | The rest of the company moves the same way as the company total and is ≥10% of the company-wide change | The rest of the company within ±2% of last year, or moving the other way | — | Medium | Yes (since 10 Dec) |
| H9 | Service | Supply or service problems cost share | volume, share | fct_margin (`units_ordered`), market_monthly | M11 | Fill rate drops ≥3 pp one to two months before a share loss | Fill rate stable (±1 pp) | Transient | Low–Med | Yes (service columns in `gold_fct_margin`) |
| H10 | One-offs | One-off items are sitting inside the run-rate | one-off provisions | pnl_monthly | M1 | Non-recurring items are ≥0.5% of net sales in the period | No items flagged | Transient, a single month | Medium | Yes |
| H11 | Buyer power | Buyer consolidation increased their bargaining power | gross-to-net, share | buyer_group_monthly, fct_margin | M7 | A customer joins a buyer group that already has a member, and the group's gross-to-net rate rises ≥1 pp in the 6 months from the event | No consolidation in scope, or the rate within ±0.5 pp after the event | Structural, until the group's contracts are renegotiated | Low–Med | Yes (since 10 Dec) |
| H12 | Supply | A competitor exit or shortage gave temporary price relief | list price | market_monthly, shortage_monthly, fct_margin | M14 | Competitor count falls or the molecule goes on the shortage list, and list price per dose rises ≥3% in the 3 months after | No exit or shortage in scope, or list price within ±1% after the event | Transient, until competitors return or supply recovers | Low–Med | Yes (since 10 Dec) |

### 4.5 Checks that must be run (`meta_check`)

When a check fires, it **limits what a hypothesis may claim**. A check never becomes a driver itself.

| ID | Check | Rule | Action |
|---|---|---|---|
| C1 | Pack-size mix | Price per pack and price per dose differ by >5 pp | It is a mix effect, not price erosion. Use price per dose. |
| C2 | Stocking timing | Units fall >20% below the trailing 3-month average and recover within 4 months (`stocking_timing_flag`) | It is timing, not lost share. |
| C3 | Out-of-portfolio events | `molecule_in_portfolio = false` | Ignore the event. |
| C4 | Seasonality | Compare the same month YoY only. A pattern seen in all 3 years is seasonal. | Do not call it a driver. |
| C5 | Data quality | **Estimated** deductions (DQ2) are at least 1% of net sales in a scope (`params.min_estimated_share_pct`). Remapped codes, removed duplicates and the renumbered cost centre are resolved data: caveat only. | Cap at B only the findings whose `scope` is in the check's `evidence.capped_scopes`; otherwise a caveat. |
| C6 | Reconciliation | Any month in scope has `gold_pnl_monthly.reconciles = false` (gap >0.5%) | Stop and flag the problem. Don't analyse. |

`proc_checks` writes a C1, C2 or C5 row only when the question is in that check's `applies_to_questions`. At molecule or segment scope, C2 is a customer-level flag for customers that bought in scope, and its caveat says so.

### 4.6 Method registry (`meta_method`)

| ID | Method | Runtime | Endpoint | Reads | Slice |
|---|---|---|---|---|---|
| M1 | Reconciliation and one-off screen | bigquery_sql | `engine_scn1.proc_m1_reconcile` | gold_pnl_monthly | Core |
| M2 | Price/volume/mix bridge (Shapley, so the order doesn't matter) | cloud_run_python | `/m2-bridge` | gold_fct_margin | Core |
| M3 | Gross-to-net breakdown | bigquery_sql | `engine_scn1.proc_m3_gtn` | gold_fct_margin | Core |
| M4 | Pareto of the biggest losses | bigquery_sql | `engine_scn1.proc_m4_pareto` | gold_fct_margin | Core |
| M5 | Competitor-entry event study | bigquery_sql | `engine_scn1.proc_m5_entry_event` | gold_market_monthly, gold_dim_molecule, gold_fct_margin | Core |
| M6 | Difference-in-differences vs control molecules | cloud_run_python | `/m6-did` | gold_market_monthly, gold_dim_molecule (`is_control`), gold_fct_margin | Stretch |
| M7 | Customer and contract analysis (H4), buyer consolidation (H11) | bigquery_sql | `engine_scn1.proc_m7_contract` | gold_customer_monthly, gold_buyer_group_monthly, gold_fct_margin | Core |
| M8 | Launch cohorts | bigquery_sql | `engine_scn1.proc_m8_cohort` | gold_fct_margin, gold_dim_molecule | Stretch |
| M9 | Cost, absorption and FX | bigquery_sql | `engine_scn1.proc_m9_cost_fx` | gold_plant_monthly, gold_pnl_monthly, gold_fct_margin | Core |
| M10 | Change-point detection | cloud_run_python | `/m10-changepoint` | gold_fct_margin (added up to month) | Stretch |
| M11 | Service impact | bigquery_sql | `engine_scn1.proc_m11_service` | gold_fct_margin, gold_market_monthly | Live (10 Dec) |
| M12 | What-if and margin floor (Monte Carlo, P10/P50/P90) | cloud_run_python | `/m12-whatif` | vw_margin_floor, gold_fct_margin | Core |
| M13 | Forecast | bigquery_ml | `engine_scn1` ARIMA_PLUS model | gold_fct_margin (added up to month) | Roadmap |
| M14 | Shortage or competitor exit | bigquery_sql | `engine_scn1.proc_m14_exit` | gold_market_monthly, gold_shortage_monthly, gold_fct_margin, gold_dim_molecule | Live (10 Dec) |
| M15 | Business unit split (US Generics vs rest of company) | bigquery_sql | `engine_scn1.proc_m15_business_unit` | gold_business_unit_monthly | Live (10 Dec) |
| VALUE | Metric value for a window and its comparison | bigquery_sql | `engine_scn1.proc_metric_value` | gold_fct_margin, gold_market_monthly, gold_dim_molecule | Core (live) |

The Cloud Run endpoint paths are placeholders.

### 4.7 Selection rules (`meta_selection_rule`)

| ID | Rule |
|---|---|
| R1 | Always run M1, M2 and M4 first. |
| R2 | For a price hypothesis, run M3 before M5 or M7 (net vs list price first). |
| R3 | Competitor activity → M5, plus M6 when control molecules exist. |
| R4 | A customer or channel → M7, plus check C2. |
| R5 | Launch → M8. Cost → M9, with FX kept separate. |
| R6 | If more than 10% of the change is unexplained → start a new round on the largest M4 loss cells, reporting which components remain unexplained. **Unexplained share** = Σ \|M2 contribution\| of components that no `supported` hypothesis explains ÷ Σ \|M2 contribution\| of all components. A component counts as explained only when the hypothesis lists it (or a child of it in `meta_driver_tree`) **and its effect points the same way as the component** (A2, corrected 2 Dec 2026). M2's `residual` row is rounding only. |
| R7 | A finding that feeds a large decision → also run M12. |
| R8 | Not enough data (`data_available = FALSE`) → record it with `proc_record_not_tested(…, 'no_data')`: grade D, and say so. |
| R9 | No live method (none of the hypothesis's `method_ids` is `live`; no hypothesis is in this state since M11 and M14 went live on 10 Dec) → record it with `proc_record_not_tested(…, 'no_live_method')`: grade D, call nothing. |
| R10 | A `supported` hypothesis whose effect points the **opposite** way from the change is an **offset**, not a driver. Verdict and grade are unchanged and the finding row is written as normal, but it does not count as explaining a component under R6. (Added 2 Dec 2026; H5 is the case that produced it.) |

### 4.8 Confidence grades

| Grade | Meaning | Shown on screen as |
|---|---|---|
| A | The parts add up to the total by construction (accounting identity: M1, M3, M9), **or** a causal comparison with controls (M6) | Strong support |
| B | Strong association with the right timing (M4, M5, M7, M8, M10, M11) | Partial support |
| C | `inconclusive`: plausible, but the evidence is weak | Speculative ("is associated with") |
| D | Not tested: no data (R8) or no live method (R9) | Not enough data |

- This is the rubric the procedures implement (`SCENARIO1_REGISTRIES_AND_PROCEDURES.md` §1, rule 8), and the scoring harness uses it too.
- **Contradicted rows keep their grade**, meaning the confidence in the contradiction. Show them as "Contradicted (A)" or "Contradicted (B)", never as "—".
- **Wording:** no causal language below B.
- C5 caps at **B** only the findings whose scope is listed in its `capped_scopes` (estimated deductions ≥ 1% of that scope's net sales).

### 4.9 Integrity checks (run after every registry change; later as Dataform assertions)

- Every `required_tables` entry in `meta_hypothesis` exists in `gold_scn1.INFORMATION_SCHEMA.TABLES`.
- Every `method_ids` entry exists in `meta_method`.
- Every `metric_id` in `meta_question` exists in `meta_metric`.
- Every hypothesis has `data_available` set. Every live method has a routine in `engine_scn1`.
- Every `meta_question.method_ids` entry exists in `meta_method`; every alias in `meta_entity_alias` points at an entity that exists; every question in `meta_check.applies_to_questions` exists.

---

## 5. Engine layer (`engine_scn1` + Cloud Run)

| What | Where |
|---|---|
| SQL methods: M1, M3, M4, M5, M7, M8, M9, M11, M14, M15 | BigQuery stored procedures in `engine_scn1` |
| Forecast (M13) | BigQuery ML `ARIMA_PLUS` model in `engine_scn1` |
| Python methods: M2 (Shapley), M6 (difference-in-differences), M10 (change-point), M12 (Monte Carlo) | Cloud Run service. It reads gold and writes back to BigQuery. |
| Master copy | Git, deployed by Dataform (SQL) and Cloud Build (Python) |

### Procedure contract

```sql
CALL engine_scn1.proc_m3_gtn('run-0042', DATE '2026-07-01', DATE '2026-09-01', 'YoY');
--                            run_id      period_start       period_end         comparison
```

Every procedure, and every Cloud Run method, must:
- read **only** its gold input table(s);
- write its results to `gold_scn1.gold_driver_findings`, tagged with `run_id`, `hypothesis_id` and `method_id`;
- fill in `evidence_query` so that every finding can be traced back to its source.

Optional parameters to add: `question_id`, and a `scope` (a customer, molecule or segment filter).

### Permissions: authorized routines

The routines are **authorized on `gold_scn1`**. They reach gold through that authorization, so whoever calls them needs **no access to gold** at all. This is set up in BigQuery today.

| Authorized on `gold_scn1` | Access it gets |
|---|---|
| The 10 procedures (`proc_m1_reconcile`, `proc_m3_gtn`, `proc_m4_pareto`, `proc_m5_entry_event`, `proc_m7_contract`, `proc_m8_cohort`, `proc_m9_cost_fx`, `proc_checks`, `proc_metric_value`, `proc_record_not_tested`) | `roles/bigquery.routineDataEditor`: read gold, write findings |
| `tvf_base` (totals used inside the procedures) | read |
| `tvf_findings(run_id)` (the agent's only way to read results) | read |
| `tvf_entities()` (names → ids for customers, molecules, segments, channels) | read |

**The agent's runtime account** should have only:
- `roles/bigquery.jobUser` on the project, to run queries;
- `roles/bigquery.dataViewer` on `engine_scn1`, to call the routines;
- `roles/bigquery.dataViewer` on `meta_scn1`, to read the registries;
- `roles/bigquery.dataEditor` on `meta_scn1.meta_feedback` only, so the app can write analyst feedback (A1; this line was missing before 2 Dec 2026);
- **nothing** on `gold_scn1`, `silver_scn1`, `bronze_scn1` or `eval_scn1`.

The agent reads results with `SELECT * FROM engine_scn1.tvf_findings('run-0042')`, never from `gold_driver_findings` directly. It writes not-tested rows with `CALL engine_scn1.proc_record_not_tested(run_id, question_id, metric_id, hypothesis_id, 'no_data' | 'no_live_method')`, or, for a cause whose method doesn't support the question's scope, `CALL engine_scn1.proc_record_not_tested_with_scope(…, 'scope_not_supported', scope_type)`. So it needs no write grant on gold either.

**Rules that keep this safe:**
- **Check the authorization after every deploy.** On 1 Dec 2026, `CREATE OR REPLACE` kept the existing authorizations, but a dropped and recreated routine, or a new one, needs adding. So the deploy step lists gold's access list (`bq show --format=prettyjson`), adds any routine that's missing, and runs `bq update --source`.
- **Only data engineering may create or change routines in `engine_scn1`.** An authorized procedure can change gold data, so whoever can edit it effectively has that power.
- **Watch project-wide roles.** Gold's access list also includes `projectReaders`, `projectWriters` and `projectOwners`. Anyone with a project-wide Viewer, Editor, Owner or Admin role can already read gold directly, whatever is set up here. The agent's runtime account must not have any of those roles.

---

## 6. How the AI answers a question (runtime flow)

```
 ┌──────────────┐   1 Understand          ┌───────────────┐
 │  User asks   │ ──────────────────────▶ │   AI layer    │ ◀── meta_question, meta_metric
 └──────────────┘                         │               │
                    2 Plan                │               │ ◀── meta_driver_tree, meta_hypothesis,
                                          │               │     meta_selection_rule, meta_feedback (priors)
                    3 Calculate           │               │ ──▶ CALL engine_scn1.proc_* / Cloud Run
                                          │               │       (the routines read gold; the AI never does)
                    4 Read results        │               │ ◀── engine_scn1.tvf_findings(run_id)
                    5 Check               │               │ ◀── support/contradict rules, meta_check,
                                          │               │     data-quality flags; if >10% unexplained, back to 2 (R6)
                    6 Write the answer    │               │ ──▶ only from findings
                    7 Save feedback       └───────────────┘ ──▶ meta_feedback
```

### Which registry is used when

| Step | Registries the AI reads (or writes) |
|---|---|
| 1 Understand | `meta_question`, `meta_metric`; `engine_scn1.tvf_entities()` for names |
| 2 Plan | `meta_selection_rule`, `meta_driver_tree`, `meta_hypothesis` (+ `meta_hypothesis_question`), `meta_feedback` |
| 3 Calculate | `meta_method`, `meta_question.method_ids` |
| 4 Read results | `engine_scn1.tvf_findings(run_id)` (not a registry) |
| 5 Check | `meta_hypothesis` (pass/fail rules), `meta_check`, `meta_selection_rule` (R6) |
| 6 Write the answer | Findings only |
| 7 Save feedback | writes to `meta_feedback` |

The registries are small, so the AI can load them all into the cache at once. The order above is the order it **uses** them in, not the order they are loaded.

### Walking through one question

The CFO asks: ***"Why are sales down 3% last quarter?"***

#### What happens first of all
Before any cause is tested, **M1 and check C6 compare our data with the official P&L**. If any month in the period differs by more than 0.5%, the AI stops and says "data problem". Explaining a wrong number is worse than not answering.

#### Step 1: Understand the question
The AI reads `meta_question` and `meta_metric`.
- It matches the words to **Q01, "Why did net sales change?"**.
- Q01's row says the metric is `net_sales`, compared with the same quarter last year.
- The `net_sales` row in `meta_metric` says: `SUM(net_sales_inr)` from `gold_fct_margin`.
- **Result:** the AI knows exactly which number, which period (Jul–Sep 2026 vs Jul–Sep 2025) and which table.

#### Step 2: Make a plan
The AI reads `meta_selection_rule`, `meta_driver_tree`, `meta_hypothesis` and `meta_feedback`.
- **Selection rule R1:** always start with M1 (does our data match the official P&L?), M2 (split the change into parts) and M4 (where is the biggest loss?).
- **Driver tree:** net sales = volume + list price + discounts (gross-to-net) + mix + exchange rate.
- **Hypotheses:** for each part, list the causes that could explain it.
  - Volume could be lost exclusivity (H1), new competitors (H2) or service problems (H9).
  - List price could be lost exclusivity (H1), new competitors (H2), or a competitor exit or shortage (H12).
  - Discounts could be higher deductions (H3) or contract resets (H4).
  - Exchange rate is H7. Mix is handled by check C1.
- **Causes we can't test** are recorded with `proc_record_not_tested`, grade D, straight away: no data (rule R8; no hypothesis is in this state since 10 Dec), or a method that doesn't support the scope (`scope_not_supported`, e.g. H9 at customer level or H8 below portfolio level). They are never guessed.
- **Margin-only causes** (H5 launches, H6 absorption, H10 one-offs) are skipped for a sales question. The AI offers the margin view as a follow-up.
- **Feedback:** if analysts rejected a cause last time, it gets a lower priority.
- **Result:** a to-do list of causes to test, in order.

#### Step 3: Run the calculations
The AI reads `meta_method`.
- Each cause names its test. For example, H3 → M3 → procedure `proc_m3_gtn`, which reads `gold_fct_margin`.
- The AI calls the procedure. **BigQuery does the maths** and writes one row per finding into `gold_driver_findings`.

#### Step 4: Read the results
The AI reads this run's rows with `engine_scn1.tvf_findings(run_id)`.

#### Step 5: Check the results
The AI reads the pass/fail rules in `meta_hypothesis`, then `meta_check`, then `meta_selection_rule` again.
- **Pass/fail:** H3 passes only if list price stayed within ±1% while the deduction rate rose by at least 1 pp.
- **Traps:** was the volume dip just a wholesaler running down stock (C2)? A pack-size change (C1)? Seasonality (C4)?
- **Data quality:** C5 caps at B only the findings whose scope has estimated deductions ≥ 1% (its `capped_scopes`). For Jul–Sep 2026 nothing was estimated, so nothing is capped; the remapped pack codes are a caveat only.
- **Rule R6:** if more than 10% of the change is still unexplained, go back to step 2 for the biggest unexplained cells.

#### Step 6: Write the answer, using only the stored findings
Every driver is listed by size, with:
- its confidence grade;
- whether it is structural or transient;
- the checks that fired;
- the data caveats.

No number may appear that isn't in the findings.

*Example of the answer's shape (illustrative wording, not real results):* "Net sales fell x.x% in Jul–Sep 2026 vs Jul–Sep 2025 (the measured change, from `proc_metric_value`, not the user's figure). About half is new competitors on 6 molecules (structural, confidence B). About a third is higher chargebacks at two wholesalers after contract resets (lasts until the next contract, B). Note: some pack codes were remapped; this doesn't affect the totals."

#### Step 7: Save feedback
The analyst clicks accept or reject, and the decision goes into `meta_feedback`. It adjusts the priorities for the next run.

### Example planning query

```sql
-- Which causes could explain net sales, and which can be tested today?
SELECT h.hypothesis_id, h.statement, h.method_ids, h.required_tables, h.prior
FROM meta_scn1.meta_hypothesis h
JOIN meta_scn1.meta_driver_tree d
  ON d.component_id IN UNNEST(h.explains_components)
WHERE d.metric_id = 'net_sales' AND h.status = 'active' AND h.data_available;
```

---

## 7. Where things sit in the target architecture

| Architecture box | Scenario 1 component |
|---|---|
| Ingestion and pipelines | Bronze → silver → gold SQL. To move into Dataform, with assertions. |
| Governed data | `gold_scn1`, `meta_scn1`. LookML mirrors `meta_metric`. Dataplex catalogs the tables and lineage. The feedback library is `meta_feedback` (raw decision log, written by the AI app) plus Vertex AI Memory Bank (short lessons). Question matching uses the embedding columns on `meta_question`, filled by the AI team's pipeline. |
| Deterministic engines | Driver engine = procedures in `engine_scn1`. Forecast = BQML. Scenario simulator = the Cloud Run M12 service. |
| AI orchestration | Vertex AI. Registries cached in Memorystore. |
| Experience | Cloud Run app behind IAP, and Looker dashboards |

---

## 8. Evaluation

- `eval_scn1` holds the generator's **answer key**: the clean data, the planted drivers, the traps and the exact driver contributions.
- Use it only to **score** the engine's findings after a run:
  - Were the right drivers found?
  - Are the sizes close to the true contributions?
  - Were the traps avoided?
  - Were the untestable hypotheses graded D?
- **Never** use it as an input, a prompt or a tuning target. The gold segmentation was deliberately not tuned to it.
  - Known gap: the rule gives 17 Mature and 21 Tail molecules, close to but not exactly the answer key's split. Three molecules sit at the boundary.

---

## 9. Open items and next steps

| # | Item | Owner |
|---|---|---|
| 1 | ~~Create `meta_scn1` and load the registry rows. Add the integrity checks.~~ Done 30 Nov; review fixes 1 Dec. | Data engineering |
| 2 | ~~Create `engine_scn1` and write the core procedures.~~ Done: M1, M3, M4, M5, M7, M8, M9, checks, `proc_metric_value`, `proc_record_not_tested`. | Data engineering |
| 3 | Build the Cloud Run Python service: M2 Shapley bridge and M12 what-if (then M6, M10) | AI engineering |
| 4 | ~~Migrate gold to the 7-table design.~~ Done 30 Nov. | Data engineering |
| 5 | Agree the thresholds with the business: hypothesis support and contradict rules, the 20% margin floor, the `action_tag` rules | Business and analytics |
| 6 | Move the bronze → gold SQL and the registries into Git + Dataform | Data engineering |
| 7 | Set up the engine service account with the permissions in §5 | Platform |
| 8 | Build a scoring harness that compares `gold_driver_findings` with `eval_scn1` | AI engineering |
