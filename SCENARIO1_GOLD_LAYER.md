# Scenario 1: Gold Layer (10 tables)

**Status:** built in BigQuery on 30 Nov 2026; it replaced the old 18-table gold layer, and all cardinality checks in §5 pass. Updated 1 Dec 2026 with the review fixes: `parent_finding_id` on findings, GTN % in USD in `vw_kpi_summary`, and the half-year split in `vw_margin_floor` taken from the calendar. Updated 10 Dec 2026: `gold_shortage_monthly` added (drug shortage list, used by M14) `gold_buyer_group_monthly` (buyer groups, used by M7 for H11) and `gold_business_unit_monthly` (US Generics vs the rest of the company, used by M15 for H8).
**Project / dataset:** `agentic-sales-515705.gold_scn1` (`asia-south1`)

## The two rules this design follows

1. **All data comes from gold.**
   - The calculation procedures and the dashboards read **only** these 10 tables, plus views on them.
   - **The AI gets its numbers only through procedures and findings; only procedures and methods query gold tables.** The agent's account has no grant on `gold_scn1`: it calls authorized routines in `engine_scn1` and reads results with `engine_scn1.tvf_findings(run_id)`.
   - Silver and bronze are read only while gold is being built.
   - Everything a hypothesis, check or dashboard needs is inside these 10 tables. The table in §2 shows where each item lives.
2. **Cardinality is controlled.**
   - Every table has **one declared grain and a primary key**.
   - Every relationship is **one-to-many**, from a context table to the central fact.
   - No table mixes two grains. The old `gold_cost_absorption_fx` held line rows and month rows in one table; that is gone.
   - Duplicate keys, orphan rows and row counts are tested after every build (§5).

---

## Schema: every gold column and its data type

Types are BigQuery types:
- They follow from the source files (Parquet) and the build SQL in §4.
- All columns are `NULLABLE` in BigQuery, because the tables are built with `CREATE TABLE … AS SELECT`. Key columns are never null in practice; the checks in §5 test that.

**Key column:**
- **PK** = part of the primary key.
- **FK** = points to another gold table.
- **FK→meta** = points to a registry in `meta_scn1`.

### `gold_fct_margin`: one row per pack × customer × month (20,248 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | first day of the month → `gold_pnl_monthly`, and with other keys → the monthly context tables |
| 2 | `analysis_period` | STRING | | `PRE`, `PY` or `FY` |
| 3 | `fiscal_year` | STRING | | Indian fiscal year, e.g. `FY26` |
| 4 | `fiscal_quarter` | INT64 | | 1–4 within the fiscal year |
| 5 | `sku_id` | STRING | PK | the pack |
| 6 | `molecule_id` | STRING | FK | → `gold_dim_molecule`, and with `month` → `gold_market_monthly` |
| 7 | `molecule_segment` | STRING | | copied from `gold_dim_molecule` |
| 8 | `therapeutic_class` | STRING | | copied from `gold_dim_molecule` |
| 9 | `pack_size` | INT64 | | doses per pack |
| 10 | `site_id` | STRING | | factory site |
| 11 | `line_id` | STRING | FK | with `month` → `gold_plant_monthly` |
| 12 | `customer_id` | STRING | PK, FK | with `month` → `gold_customer_monthly` |
| 13 | `customer_type` | STRING | | Wholesaler, Retail sourcing group, … |
| 14 | `channel` | STRING | | Wholesale, Direct retail, … |
| 15 | `units` | INT64 | | packs shipped |
| 16 | `doses` | INT64 | | units × pack_size |
| 17 | `units_ordered` | INT64 | | packs ordered (service) |
| 18 | `backorder_units` | INT64 | | packs not shipped (service) |
| 19 | `gross_price_usd` | FLOAT64 | | list (invoice) price per pack |
| 20 | `gross_sales_usd` | FLOAT64 | | units × gross price |
| 21 | `chargebacks_usd` | FLOAT64 | | |
| 22 | `rebates_usd` | FLOAT64 | | |
| 23 | `returns_usd` | FLOAT64 | | |
| 24 | `admin_fees_usd` | FLOAT64 | | |
| 25 | `deductions_usd` | FLOAT64 | | sum of the 4 deductions |
| 26 | `net_sales_usd` | FLOAT64 | | gross sales − deductions |
| 27 | `fx_usd_inr` | FLOAT64 | | month's exchange rate |
| 28 | `gross_sales_inr` | FLOAT64 | | |
| 29 | `deductions_inr` | FLOAT64 | | |
| 30 | `net_sales_inr` | FLOAT64 | | |
| 31 | `net_sales_inr_cc` | FLOAT64 | | net sales at the PY average rate (BR-11) |
| 32 | `cogs_inr` | FLOAT64 | | cost of goods, split to customers by units (BR-07) |
| 33 | `material_inr` | FLOAT64 | | part of cogs |
| 34 | `var_conv_inr` | FLOAT64 | | part of cogs |
| 35 | `fixed_conv_inr` | FLOAT64 | | part of cogs |
| 36 | `one_off_provision_inr` | FLOAT64 | | one-offs not inside unit cost (BR-08) |
| 37 | `deduction_source` | STRING | | `reported` or `imputed_from_pnl` |
| 38 | `is_sku_remapped` | BOOL | | the row came in under an old pack code |
| 39 | `gross_profit_inr` | FLOAT64 | | net sales − cogs − one-offs (BR-09) |
| 40 | `run_rate_gross_profit_inr` | FLOAT64 | | net sales − cogs (BR-10) |
| 41 | `net_price_per_dose_usd` | FLOAT64 | | BR-12 |
| 42 | `list_price_per_dose_usd` | FLOAT64 | | |
| 43 | `dq_flags` | STRING | | `imputed_deductions`, `remapped_sku`, both, or NULL |

### `gold_dim_molecule`: one row per medicine (60 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `molecule_id` | STRING | PK | |
| 2 | `molecule_name` | STRING | | |
| 3 | `therapeutic_class` | STRING | | |
| 4 | `dosage_form` | STRING | | |
| 5 | `exclusivity_status` | STRING | | NULL unless the medicine is losing exclusivity |
| 6 | `launch_date` | DATE | | NULL unless launched within the 36 months |
| 7 | `molecule_segment` | STRING | | Exclusivity loss, New entrant, Launch, Mature or Tail (BR-14 to BR-18) |
| 8 | `first_entry_month` | DATE | | first competitor launch; NULL if none |
| 9 | `n_entrant_launches` | INT64 | | competitor `Launch` events |
| 10 | `n_events_any` | INT64 | | all competitor events (in portfolio) |
| 11 | `is_control` | BOOL | | Mature with no competitor events: the comparison group for M5/M6 |
| 12 | `py_gross_profit_inr` | FLOAT64 | | prior-year gross profit, used for the Mature/Tail split |

### `gold_market_monthly`: one row per medicine × month (2,160 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | → `gold_pnl_monthly` |
| 2 | `analysis_period` | STRING | | |
| 3 | `molecule_id` | STRING | PK, FK | → `gold_dim_molecule` |
| 4 | `market_units` | INT64 | | total market volume (packs) |
| 5 | `our_share_pct` | FLOAT64 | | our share of the market; NULL when the market is 0 |
| 6 | `n_competitors` | INT64 | | |
| 7 | `market_price_index` | FLOAT64 | | |
| 8 | `months_since_entry` | INT64 | | months from the first competitor entry; negative before; NULL if none |

### `gold_shortage_monthly`: one row per medicine × month (2,160 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | → `gold_pnl_monthly` |
| 2 | `analysis_period` | STRING | | |
| 3 | `molecule_id` | STRING | PK, FK | → `gold_dim_molecule` |
| 4 | `on_shortage_list` | BOOL | | the medicine is on the drug shortage list that month (FALSE in every row for seed 42) |

### `gold_customer_monthly`: one row per customer × month (288 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | → `gold_pnl_monthly` |
| 2 | `customer_id` | STRING | PK | |
| 3 | `analysis_period` | STRING | | |
| 4 | `customer_name` | STRING | | |
| 5 | `customer_type` | STRING | | |
| 6 | `channel` | STRING | | |
| 7 | `contract_id` | STRING | | contract in force that month; NULL before the first contract |
| 8 | `contract_start_month` | DATE | | |
| 9 | `term_months` | INT64 | | contract length |
| 10 | `reset_month` | DATE | | nearest contract reset; NULL if the customer never had one |
| 11 | `months_from_reset` | INT64 | | negative before the reset |
| 12 | `units` | INT64 | | customer's packs that month (only to explain the flag below) |
| 13 | `trailing_3m_units` | FLOAT64 | | average of the 3 previous months |
| 14 | `stocking_timing_flag` | BOOL | | dip of >20% that recovers within 4 months (BR-31, check C2) |

### `gold_buyer_group_monthly`: one row per customer × month (288 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | with `customer_id` → `gold_customer_monthly` |
| 2 | `analysis_period` | STRING | | |
| 3 | `customer_id` | STRING | PK, FK | |
| 4 | `buyer_group_id` | STRING | | the buying group the customer belongs to that month; equals `customer_id` in every row for seed 42 (no consolidation) |

### `gold_business_unit_monthly`: one row per business unit × month (72 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | → `gold_pnl_monthly` |
| 2 | `analysis_period` | STRING | | |
| 3 | `business_unit` | STRING | PK | `US Generics` (from the official P&L) or `Rest of company` |
| 4 | `net_sales_inr` | FLOAT64 | | |
| 5 | `gross_profit_inr` | FLOAT64 | | net sales − cost of goods − one-offs |

### `gold_plant_monthly`: one row per factory line × month (432 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK, FK | → `gold_pnl_monthly` |
| 2 | `line_id` | STRING | PK | |
| 3 | `analysis_period` | STRING | | |
| 4 | `site_id` | STRING | | |
| 5 | `capacity_units` | INT64 | | |
| 6 | `produced_units` | INT64 | | from the utilisation feed |
| 7 | `utilisation_pct` | FLOAT64 | | 0–100 |
| 8 | `yield_pct` | FLOAT64 | | |
| 9 | `units_produced` | INT64 | | from the cost ledger |
| 10 | `fixed_cost_inr` | FLOAT64 | | |
| 11 | `material_cost_inr` | FLOAT64 | | |
| 12 | `var_conv_cost_inr` | FLOAT64 | | |
| 13 | `fixed_cost_per_unit_inr` | FLOAT64 | | fixed cost ÷ units produced (absorption, H6) |
| 14 | `cost_centre_restated` | BOOL | | the month used a renumbered cost centre (DQ4) |

### `gold_pnl_monthly`: one row per month, also the calendar (36 rows)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `month` | DATE | PK | |
| 2 | `analysis_period` | STRING | | |
| 3 | `fiscal_year` | STRING | | |
| 4 | `fiscal_quarter` | INT64 | | |
| 5 | `usd_inr` | FLOAT64 | | exchange rate (H7) |
| 6 | `pnl_gross_inr` | FLOAT64 | | official P&L |
| 7 | `detail_gross_inr` | FLOAT64 | | our detail total |
| 8 | `pnl_deductions_inr` | FLOAT64 | | |
| 9 | `detail_deductions_inr` | FLOAT64 | | |
| 10 | `pnl_net_inr` | FLOAT64 | | |
| 11 | `detail_net_inr` | FLOAT64 | | |
| 12 | `pnl_cogs_inr` | FLOAT64 | | |
| 13 | `detail_cogs_inr` | FLOAT64 | | |
| 14 | `pnl_one_off_inr` | FLOAT64 | | |
| 15 | `detail_one_off_inr` | FLOAT64 | | |
| 16 | `pnl_gm_pct` | FLOAT64 | | |
| 17 | `detail_gm_pct` | FLOAT64 | | |
| 18 | `non_recurring_items` | STRING | | e.g. the one-off write-down and its pack (H10) |
| 19 | `imputed_rows` | INT64 | | rows with estimated deductions (DQ2) |
| 20 | `remapped_rows` | INT64 | | rows with an old pack code (DQ3) |
| 21 | `cost_centre_rows` | INT64 | | cost rows with a renumbered cost centre (DQ4) |
| 22 | `duplicate_rows_removed` | INT64 | | duplicates removed from the raw file (DQ1) |
| 23 | `gross_gap_pct` | FLOAT64 | | detail vs P&L |
| 24 | `deductions_gap_pct` | FLOAT64 | | |
| 25 | `net_gap_pct` | FLOAT64 | | |
| 26 | `cogs_gap_pct` | FLOAT64 | | |
| 27 | `reconciles` | BOOL | | net and cost gaps both within 0.5% (check C6) |
| 28 | `dq_issue_ids` | ARRAY<STRING> | | e.g. `["DQ1", "DQ2"]`; empty array if none |

### `gold_driver_findings`: one row per finding (empty until the first run)

| # | Column | Type | Key | Meaning |
|---|---|---|---|---|
| 1 | `run_id` | STRING | PK | one investigation, e.g. `run-0042` |
| 2 | `finding_id` | STRING | PK | `GENERATE_UUID()` |
| 3 | `question_id` | STRING | FK→meta | `meta_question` |
| 4 | `metric_id` | STRING | FK→meta | `meta_metric` |
| 5 | `hypothesis_id` | STRING | FK→meta | `meta_hypothesis`; set on verdict and not-tested rows only, NULL on check and measurement rows (including breakdown rows) |
| 6 | `check_id` | STRING | FK→meta | `meta_check`; NULL unless a check row |
| 7 | `method_id` | STRING | FK→meta | `meta_method` |
| 8 | `period_scope` | STRING | | e.g. `2026-07-01 to 2026-09-01 vs 2025-07-01 to 2025-09-01` |
| 9 | `comparison` | STRING | | `YoY` |
| 10 | `driver` | STRING | | what moved |
| 11 | `scope` | STRING | | where (portfolio, a customer, a medicine, a line) |
| 12 | `contribution_value` | FLOAT64 | | size, in `contribution_unit` |
| 13 | `contribution_unit` | STRING | | `USD net sales`, `INR net sales` or `INR gross profit` |
| 14 | `contribution_pp` | FLOAT64 | | size in percentage points |
| 15 | `share_of_change` | FLOAT64 | | share of the total change (0–1) |
| 16 | `verdict` | STRING | | supported, contradicted, inconclusive, measured, check_passed, check_fired, not_tested |
| 17 | `confidence_grade` | STRING | | A, B, C or D |
| 18 | `structural_or_transient` | STRING | | |
| 19 | `expected_duration` | STRING | | |
| 20 | `caveats` | STRING | | |
| 21 | `evidence` | JSON | | the measured values behind the verdict |
| 22 | `evidence_query` | STRING | | the `CALL` that produced the row |
| 23 | `analyst_override` | STRING | | set by an analyst, if they disagree |
| 24 | `created_at` | TIMESTAMP | | |
| 25 | `parent_finding_id` | STRING | | on breakdown rows: the `finding_id` of the verdict row they break down (M3 deduction types, M7 customers, M9 lines); NULL otherwise |

In BigQuery the physical column order of `gold_driver_findings` differs from the list above. `finding_id`, `check_id`, `contribution_unit`, `evidence` and `parent_finding_id` are added at the end by the `ALTER` in §4.7. Every procedure names the columns it inserts, so the order doesn't matter.

---
## 1. The 10 tables at a glance

```
                       gold_dim_molecule (1 row per medicine)
                          │1                       │1
                          │                        │
                          ▼*                       ▼*
 gold_customer_monthly ──1:*──► gold_fct_margin ◄──*:1── gold_market_monthly
 (1 row per customer          (1 row per pack ×         (1 row per medicine × month)
  × month)                     customer × month)
                          ▲*                       ▲*
                          │1                       │1
                gold_plant_monthly            gold_pnl_monthly
                (1 row per factory            (1 row per month: the calendar,
                 line × month)                 P&L tie-out, FX rate, data quality)

 gold_driver_findings (1 row per finding): written by the calculations; points to the registries, not to gold rows
 gold_shortage_monthly (1 row per medicine × month): same key as gold_market_monthly; read by M14
 gold_buyer_group_monthly (1 row per customer × month): same key as gold_customer_monthly; read by M7 (H11)
 gold_business_unit_monthly (1 row per business unit × month): company results; read by M15 (H8)
```

| # | Table | Grain: one row per… | Primary key | Rows (seed 42) | Replaces |
|---|---|---|---|---|---|
| 1 | `gold_fct_margin` | pack (SKU) × customer × month | `month, sku_id, customer_id` | 20,248 | same table, plus service columns |
| 2 | `gold_dim_molecule` | medicine | `molecule_id` | 60 | `gold_dim_molecule_segment` |
| 3 | `gold_market_monthly` | medicine × month | `month, molecule_id` | 2,160 | `gold_molecule_month_panel` |
| 4 | `gold_customer_monthly` | customer × month | `month, customer_id` | 288 | `gold_customer_contract_panel` |
| 5 | `gold_plant_monthly` | factory line × month | `month, line_id` | 432 | line rows of `gold_cost_absorption_fx` |
| 6 | `gold_pnl_monthly` | month | `month` | 36 | `gold_pnl_reconciliation`, plus the FX rate and data-quality flags |
| 7 | `gold_driver_findings` | finding | `run_id, finding_id` | 0 until the first run | same table, plus 4 columns |
| 8 | `gold_shortage_monthly` | medicine × month | `month, molecule_id` | 2,160 | new (10 Dec) |
| 9 | `gold_buyer_group_monthly` | customer × month | `month, customer_id` | 288 | new (10 Dec) |
| 10 | `gold_business_unit_monthly` | business unit × month | `month, business_unit` | 72 | new (10 Dec) |

### Relationships (all one-to-many; the arrows in the diagram point to the "many" side)

| One side | Many side | Join on | Meaning |
|---|---|---|---|
| `gold_dim_molecule` | `gold_fct_margin` | `molecule_id` | each sale belongs to one medicine |
| `gold_dim_molecule` | `gold_market_monthly` | `molecule_id` | each market row describes one medicine |
| `gold_dim_molecule` | `gold_shortage_monthly` | `molecule_id` | each shortage row describes one medicine |
| `gold_customer_monthly` | `gold_buyer_group_monthly` | `month, customer_id` | one to one: the customer's buyer group that month |
| `gold_market_monthly` | `gold_fct_margin` | `month, molecule_id` | each sale has one market context row |
| `gold_customer_monthly` | `gold_fct_margin` | `month, customer_id` | each sale has one customer/contract row |
| `gold_plant_monthly` | `gold_fct_margin` | `month, line_id` | each sale's pack is made on one line |
| `gold_pnl_monthly` | `gold_fct_margin`, `gold_market_monthly`, `gold_shortage_monthly`, `gold_customer_monthly`, `gold_plant_monthly`, `gold_business_unit_monthly` | `month` | the month calendar: every monthly row belongs to one month |

### Three join rules (these stop numbers from being double-counted)

1. **Join the fact to a context table only on that table's full key**, for example `month + customer_id` for `gold_customer_monthly`. This keeps one context row per sale.
2. **To combine fact numbers with a context table's numbers, add the fact up to the context table's grain first.** For example, sum sales by `month + molecule_id` before joining `gold_market_monthly`. Never sum a context column after joining it to the fact, because it repeats on every sale row.
3. **Context tables never store our own sales totals.**
   - Sales, discounts, cost and profit live only in `gold_fct_margin`, so there is exactly one source for every money figure.
   - Three deliberate exceptions:
     - `gold_customer_monthly.units` is kept only to explain the stocking-timing flag that is calculated from it;
     - `gold_plant_monthly` holds **production** cost (what a line spent making goods in the month), not the cost of goods sold;
     - `gold_pnl_monthly` holds the official P&L figures and our detail totals **only for the tie-out** (check C6).
   - **Procedures must never add these to fact figures.**

---

## 2. Where everything now lives

| Needed for | Data | Table |
|---|---|---|
| All sales and margin numbers, dashboards, M2, M3, M4 | units, doses, prices, the 4 deduction types, net sales (USD, INR, constant currency), cost by type, one-offs, gross profit | `gold_fct_margin` |
| Service (H9, M11) | units ordered, backorders | `gold_fct_margin` (same grain as sales) |
| Pack-size check (C1) | units vs doses | `gold_fct_margin` |
| Row-level data quality (C5) | `dq_flags`, `deduction_source`, `is_sku_remapped` | `gold_fct_margin` |
| Medicine groups, launches, rival entry, control molecules (H1, H2, H5, M6) | segment, `launch_date`, `first_entry_month`, `is_control` | `gold_dim_molecule` |
| Market share and competitors (H1, H2, H9, H12, KPI) | market units, our share, number of competitors, price index, months since entry | `gold_market_monthly` |
| Drug shortages (H12, M14) | on the shortage list or not | `gold_shortage_monthly` |
| Buyer groups (H11, M7) | the buying group each customer belongs to | `gold_buyer_group_monthly` |
| Company outside US generics (H8, M15) | net sales and gross profit by business unit | `gold_business_unit_monthly` |
| Contracts and stocking (H4, C2) | contract in force, nearest reset, months from reset, stocking-timing flag | `gold_customer_monthly` |
| Factory absorption (H6) | capacity, utilisation, fixed / material / variable cost, fixed cost per unit | `gold_plant_monthly` |
| P&L tie-out (C6), one-offs (H10), FX (H7), month-level data quality (C5), calendar | official P&L vs detail, gaps, `reconciles`, non-recurring items, `usd_inr`, `dq_issue_ids`, `analysis_period` | `gold_pnl_monthly` |
| Results | findings | `gold_driver_findings` |
| Out-of-portfolio events (C3) | excluded when `gold_dim_molecule` is built (BR-19) | built in |

---

## 3. Columns of each table

Every column, with its data type, key and meaning, is listed in the **Schema** section at the top of this document.

---

## 4. Build SQL

### 4.1 `gold_dim_molecule`

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_dim_molecule AS
WITH ev AS (   -- competitor events in our portfolio only (BR-19)
  SELECT molecule_id,
         COUNT(*)                                                      AS n_events_any,
         COUNTIF(event_type = 'Launch')                                AS n_entrant_launches,
         MIN(IF(STARTS_WITH(event_type, 'Launch'), event_month, NULL)) AS first_entry_month
  FROM silver_scn1.ext_competitor_events
  WHERE molecule_in_portfolio
  GROUP BY molecule_id
),
py_gp AS (
  SELECT k.molecule_id, SUM(s.net_sales_inr) AS net_inr
  FROM silver_scn1.fact_sales_monthly s
  JOIN silver_scn1.dim_sku k USING (sku_id)
  JOIN silver_scn1.dim_period p USING (month)
  WHERE p.analysis_period = 'PY'
  GROUP BY 1
),
py_cost AS (
  SELECT k.molecule_id, SUM(c.cogs_inr) AS cogs_inr
  FROM silver_scn1.fact_cogs_monthly c
  JOIN silver_scn1.dim_sku k USING (sku_id)
  JOIN silver_scn1.dim_period p USING (month)
  WHERE p.analysis_period = 'PY'
  GROUP BY 1
),
base AS (
  SELECT m.molecule_id, m.molecule_name, m.therapeutic_class, m.dosage_form, m.exclusivity_status, m.launch_date,
         IFNULL(e.n_events_any, 0)       AS n_events_any,
         IFNULL(e.n_entrant_launches, 0) AS n_entrant_launches,
         e.first_entry_month,
         IFNULL(g.net_inr, 0) - IFNULL(c.cogs_inr, 0) AS py_gross_profit_inr,
         CASE                                          -- BR-18 precedence
           WHEN m.exclusivity_status IS NOT NULL    THEN 'Exclusivity loss'
           WHEN IFNULL(e.n_entrant_launches, 0) > 0 THEN 'New entrant'
           WHEN m.launch_date IS NOT NULL           THEN 'Launch'
         END AS rule_segment
  FROM silver_scn1.dim_molecule m
  LEFT JOIN ev e      USING (molecule_id)
  LEFT JOIN py_gp g   USING (molecule_id)
  LEFT JOIN py_cost c USING (molecule_id)
),
ranked AS (    -- BR-17: the rest ranked by PY gross profit; top 80% of cumulative GP = Mature
  SELECT molecule_id,
         SUM(py_gross_profit_inr) OVER (ORDER BY py_gross_profit_inr DESC
                                        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING)
           / SUM(py_gross_profit_inr) OVER () AS cum_share_before
  FROM base
  WHERE rule_segment IS NULL
),
seg AS (
  SELECT b.*, COALESCE(b.rule_segment, IF(IFNULL(r.cum_share_before, 0) < 0.80, 'Mature', 'Tail')) AS molecule_segment
  FROM base b LEFT JOIN ranked r USING (molecule_id)
)
SELECT molecule_id, molecule_name, therapeutic_class, dosage_form, exclusivity_status, launch_date,
       molecule_segment, first_entry_month, n_entrant_launches, n_events_any,
       molecule_segment = 'Mature' AND n_events_any = 0 AS is_control,
       py_gross_profit_inr
FROM seg;
```

### 4.2 `gold_pnl_monthly` (build second: it is the calendar)

The detail totals come from the silver sales and cost facts. This table must exist before the fact, because the fact copies the calendar columns from it.

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_pnl_monthly AS
WITH s AS (     -- detail sales, cost allocated later in the fact, so tie cost to the cost ledger here
  SELECT month,
         SUM(gross_sales_usd * fx_usd_inr) AS detail_gross_inr,
         SUM((chargebacks_usd + rebates_usd + returns_usd + admin_fees_usd) * fx_usd_inr) AS detail_deductions_inr,
         SUM(net_sales_inr)                AS detail_net_inr,
         COUNTIF(deduction_source = 'imputed_from_pnl') AS imputed_rows,
         COUNTIF(is_sku_remapped)                       AS remapped_rows
  FROM silver_scn1.fact_sales_monthly
  GROUP BY month
),
c AS (
  SELECT month, SUM(cogs_inr) AS detail_cogs_inr,
         COUNTIF(cost_centre <> source_cost_centre) AS cost_centre_rows
  FROM silver_scn1.fact_cogs_monthly
  GROUP BY month
),
oo AS (         -- one-offs not already inside unit cost (BR-08)
  SELECT month,
         SUM(IF(NOT included_in_unit_cost, amount_inr, 0)) AS detail_one_off_inr,
         STRING_AGG(IF(is_non_recurring, CONCAT(provision_type, ' (', sku_id, ')'), NULL), '; ') AS non_recurring_items
  FROM silver_scn1.fact_provisions
  GROUP BY month
),
dup AS (        -- DQ1: duplicate rows removed between bronze and silver
  SELECT b.month, b.n - IFNULL(sv.n, 0) AS duplicate_rows_removed
  FROM (SELECT PARSE_DATE('%Y-%m', month) AS month, COUNT(*) AS n
        FROM bronze_scn1.fact_sales_monthly GROUP BY 1) b
  LEFT JOIN (SELECT month, COUNT(*) AS n FROM silver_scn1.fact_sales_monthly GROUP BY 1) sv USING (month)
),
j AS (
  SELECT p.month, dp.analysis_period, dp.fiscal_year, dp.fiscal_quarter, fx.usd_inr,
         p.gross_sales_inr AS pnl_gross_inr,       s.detail_gross_inr,
         p.deductions_inr  AS pnl_deductions_inr,  s.detail_deductions_inr,
         p.net_sales_inr   AS pnl_net_inr,         s.detail_net_inr,
         p.cogs_inr        AS pnl_cogs_inr,        c.detail_cogs_inr,
         p.provisions_one_off_inr AS pnl_one_off_inr, IFNULL(oo.detail_one_off_inr, 0) AS detail_one_off_inr,
         p.gross_margin_pct AS pnl_gm_pct,
         100 * SAFE_DIVIDE(s.detail_net_inr - c.detail_cogs_inr - IFNULL(oo.detail_one_off_inr, 0),
                           s.detail_net_inr) AS detail_gm_pct,
         oo.non_recurring_items,
         s.imputed_rows, s.remapped_rows, IFNULL(c.cost_centre_rows, 0) AS cost_centre_rows,
         IFNULL(d.duplicate_rows_removed, 0) AS duplicate_rows_removed
  FROM silver_scn1.pnl_us_generics_monthly p
  JOIN silver_scn1.dim_period dp     USING (month)
  JOIN silver_scn1.ext_fx_monthly fx USING (month)
  LEFT JOIN s   USING (month)
  LEFT JOIN c   USING (month)
  LEFT JOIN oo  USING (month)
  LEFT JOIN dup d USING (month)
)
SELECT *,
  100 * SAFE_DIVIDE(detail_gross_inr - pnl_gross_inr, pnl_gross_inr)                AS gross_gap_pct,
  100 * SAFE_DIVIDE(detail_deductions_inr - pnl_deductions_inr, pnl_deductions_inr) AS deductions_gap_pct,
  100 * SAFE_DIVIDE(detail_net_inr - pnl_net_inr, pnl_net_inr)                      AS net_gap_pct,
  100 * SAFE_DIVIDE(detail_cogs_inr - pnl_cogs_inr, pnl_cogs_inr)                   AS cogs_gap_pct,
  ABS(SAFE_DIVIDE(detail_net_inr - pnl_net_inr, pnl_net_inr)) <= 0.005
    AND ABS(SAFE_DIVIDE(detail_cogs_inr - pnl_cogs_inr, pnl_cogs_inr)) <= 0.005     AS reconciles,
  ARRAY(SELECT x FROM UNNEST([
          IF(duplicate_rows_removed > 0, 'DQ1', NULL), IF(imputed_rows > 0, 'DQ2', NULL),
          IF(remapped_rows > 0, 'DQ3', NULL),          IF(cost_centre_rows > 0, 'DQ4', NULL)]) AS x
        WHERE x IS NOT NULL) AS dq_issue_ids
FROM j;
```

`gold_pnl_monthly` ties to the official P&L using the **silver** totals. A second check in §5 then confirms that `gold_fct_margin` adds up to the same totals, so the fact and the tie-out can never disagree unnoticed.

### 4.3 `gold_fct_margin`

This is the same logic as today's table, with three changes: it reads the calendar from `gold_pnl_monthly`, it adds the service columns, and it reads the medicine group from `gold_dim_molecule`. Every lookup is aggregated to the sales grain first, so no join can multiply rows.

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_fct_margin AS
WITH units_sm AS (
  SELECT month, sku_id, SUM(units) AS units_total
  FROM silver_scn1.fact_sales_monthly GROUP BY 1, 2
),
cost_sm AS (   -- cost exists per SKU-month only
  SELECT month, sku_id,
         SUM(cogs_inr)                                         AS cogs_inr,
         SUM(actual_material_per_unit_inr   * units_produced)  AS material_inr,
         SUM(actual_var_conv_per_unit_inr   * units_produced)  AS var_conv_inr,
         SUM(actual_fixed_conv_per_unit_inr * units_produced)  AS fixed_conv_inr
  FROM silver_scn1.fact_cogs_monthly GROUP BY 1, 2
),
oneoff_sm AS ( -- BR-08: only provisions NOT already inside unit cost
  SELECT month, sku_id, SUM(amount_inr) AS one_off_inr
  FROM silver_scn1.fact_provisions WHERE NOT included_in_unit_cost GROUP BY 1, 2
),
svc AS (       -- service at the same grain as sales
  SELECT month, sku_id, customer_id,
         SUM(units_ordered) AS units_ordered, SUM(backorder_units) AS backorder_units
  FROM silver_scn1.fact_service_monthly GROUP BY 1, 2, 3
),
py_fx AS (
  SELECT AVG(usd_inr) AS py_avg_usd_inr FROM gold_scn1.gold_pnl_monthly WHERE analysis_period = 'PY'
),
alloc AS (     -- BR-07: split SKU-month cost and one-offs across customers by units
  SELECT s.*, k.molecule_id, k.pack_size, k.site_id, k.line_id,
         SAFE_DIVIDE(s.units, u.units_total) AS unit_share,
         c.cogs_inr AS sku_cogs_inr, c.material_inr AS sku_material_inr, c.var_conv_inr AS sku_var_conv_inr,
         c.fixed_conv_inr AS sku_fixed_conv_inr, o.one_off_inr AS sku_one_off_inr,
         v.units_ordered, v.backorder_units
  FROM silver_scn1.fact_sales_monthly s
  JOIN silver_scn1.dim_sku k  USING (sku_id)
  JOIN units_sm u             USING (month, sku_id)
  LEFT JOIN cost_sm c         USING (month, sku_id)
  LEFT JOIN oneoff_sm o       USING (month, sku_id)
  LEFT JOIN svc v             USING (month, sku_id, customer_id)
),
calc AS (
  SELECT
    a.month, p.analysis_period, p.fiscal_year, p.fiscal_quarter,
    a.sku_id, a.molecule_id, g.molecule_segment, g.therapeutic_class, a.pack_size, a.site_id, a.line_id,
    a.customer_id, cu.customer_type, a.channel,
    a.units, a.units * a.pack_size AS doses, a.units_ordered, a.backorder_units,
    a.gross_price_usd, a.gross_sales_usd,
    a.chargebacks_usd, a.rebates_usd, a.returns_usd, a.admin_fees_usd,
    a.chargebacks_usd + a.rebates_usd + a.returns_usd + a.admin_fees_usd AS deductions_usd,
    a.net_sales_usd, a.fx_usd_inr,
    a.gross_sales_usd * a.fx_usd_inr AS gross_sales_inr,
    (a.chargebacks_usd + a.rebates_usd + a.returns_usd + a.admin_fees_usd) * a.fx_usd_inr AS deductions_inr,
    a.net_sales_inr,
    a.net_sales_usd * x.py_avg_usd_inr AS net_sales_inr_cc,            -- BR-11
    IFNULL(a.sku_cogs_inr, 0)       * a.unit_share AS cogs_inr,
    IFNULL(a.sku_material_inr, 0)   * a.unit_share AS material_inr,
    IFNULL(a.sku_var_conv_inr, 0)   * a.unit_share AS var_conv_inr,
    IFNULL(a.sku_fixed_conv_inr, 0) * a.unit_share AS fixed_conv_inr,
    IFNULL(a.sku_one_off_inr, 0)    * a.unit_share AS one_off_provision_inr,
    a.deduction_source, a.is_sku_remapped
  FROM alloc a
  JOIN gold_scn1.gold_pnl_monthly p   USING (month)
  JOIN silver_scn1.dim_customer cu    USING (customer_id)
  JOIN gold_scn1.gold_dim_molecule g  USING (molecule_id)
  CROSS JOIN py_fx x
)
SELECT *,
  net_sales_inr - cogs_inr - one_off_provision_inr AS gross_profit_inr,            -- BR-09
  net_sales_inr - cogs_inr                         AS run_rate_gross_profit_inr,   -- BR-10
  SAFE_DIVIDE(net_sales_usd, doses)                AS net_price_per_dose_usd,      -- BR-12
  SAFE_DIVIDE(gross_sales_usd, doses)              AS list_price_per_dose_usd,
  NULLIF(ARRAY_TO_STRING([IF(deduction_source = 'imputed_from_pnl', 'imputed_deductions', NULL),
                          IF(is_sku_remapped, 'remapped_sku', NULL)], ','), '') AS dq_flags
FROM calc;
```

### 4.4 `gold_market_monthly`

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_market_monthly AS
SELECT m.month, p.analysis_period, m.molecule_id,
       m.market_units, m.our_share_pct, m.n_competitors, m.market_price_index,
       IF(d.first_entry_month IS NULL, NULL, DATE_DIFF(m.month, d.first_entry_month, MONTH)) AS months_since_entry
FROM silver_scn1.ext_market_monthly m
JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)     -- portfolio medicines only
JOIN gold_scn1.gold_pnl_monthly p  USING (month);
```

### 4.4a `gold_shortage_monthly` (added 10 Dec)

Source: `ext_shortage_monthly` from `generate_world.py`, loaded to bronze and silver like the other tables (migration `2026-12-10_gold_shortage_monthly.sql`).

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_shortage_monthly AS
SELECT s.month, p.analysis_period, s.molecule_id, s.on_shortage_list
FROM silver_scn1.ext_shortage_monthly s
JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)     -- portfolio medicines only
JOIN gold_scn1.gold_pnl_monthly p  USING (month);
```

### 4.5 `gold_customer_monthly`

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_customer_monthly AS
WITH grid AS (            -- every customer x every month: exactly 1 row each
  SELECT c.customer_id, c.customer_name, c.customer_type, c.channel, p.month, p.analysis_period
  FROM silver_scn1.dim_customer c
  CROSS JOIN gold_scn1.gold_pnl_monthly p
),
current_contract AS (    -- contract in force: latest start on or before the month
  SELECT g.customer_id, g.month, k.contract_id, k.start_month AS contract_start_month, k.term_months
  FROM grid g
  JOIN silver_scn1.dim_contract_calendar k
    ON k.customer_id = g.customer_id AND k.start_month <= g.month
  QUALIFY ROW_NUMBER() OVER (PARTITION BY g.customer_id, g.month
                             ORDER BY k.start_month DESC, k.contract_id DESC) = 1
),
nearest_reset AS (       -- the closest 'Renewal / reset', before or after the month
  SELECT g.customer_id, g.month, k.start_month AS reset_month
  FROM grid g
  JOIN silver_scn1.dim_contract_calendar k
    ON k.customer_id = g.customer_id AND k.event_type = 'Renewal / reset'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY g.customer_id, g.month
                             ORDER BY ABS(DATE_DIFF(g.month, k.start_month, MONTH)), k.start_month) = 1
),
u AS (                   -- customer units, from the gold fact (built before this table)
  SELECT g.customer_id, g.month, IFNULL(SUM(f.units), 0) AS units
  FROM grid g
  LEFT JOIN gold_scn1.gold_fct_margin f USING (customer_id, month)
  GROUP BY 1, 2
),
st AS (                  -- BR-31: a dip of more than 20% below the trailing 3 months that recovers within 4 months
  SELECT customer_id, month, units,
         AVG(units) OVER (PARTITION BY customer_id ORDER BY month ROWS BETWEEN 3 PRECEDING AND 1 PRECEDING) AS trailing_3m_units,
         MAX(units) OVER (PARTITION BY customer_id ORDER BY month ROWS BETWEEN 1 FOLLOWING AND 4 FOLLOWING) AS next_4m_max_units
  FROM u
)
SELECT g.month, g.customer_id, g.analysis_period, g.customer_name, g.customer_type, g.channel,
       cc.contract_id, cc.contract_start_month, cc.term_months,
       nr.reset_month,
       IF(nr.reset_month IS NULL, NULL, DATE_DIFF(g.month, nr.reset_month, MONTH)) AS months_from_reset,
       st.units, st.trailing_3m_units,
       IFNULL(st.units < 0.8 * st.trailing_3m_units AND st.next_4m_max_units >= st.trailing_3m_units, FALSE)
         AS stocking_timing_flag
FROM grid g
LEFT JOIN current_contract cc USING (customer_id, month)
LEFT JOIN nearest_reset nr    USING (customer_id, month)
LEFT JOIN st                  USING (customer_id, month);
```

### 4.5a `gold_buyer_group_monthly` (added 10 Dec)

Source: `ext_buyer_group_monthly` from `generate_world.py`, loaded to bronze and silver like the other tables (migration `2026-12-10_gold_buyer_group_monthly.sql`).

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_buyer_group_monthly AS
SELECT b.month, c.analysis_period, b.customer_id, b.buyer_group_id
FROM silver_scn1.ext_buyer_group_monthly b
JOIN gold_scn1.gold_customer_monthly c USING (month, customer_id);
```

### 4.6 `gold_plant_monthly`

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_plant_monthly AS
WITH c AS (
  SELECT month, line_id,
         SUM(units_produced)                                   AS units_produced,
         SUM(actual_fixed_conv_per_unit_inr * units_produced)  AS fixed_cost_inr,
         SUM(actual_material_per_unit_inr   * units_produced)  AS material_cost_inr,
         SUM(actual_var_conv_per_unit_inr   * units_produced)  AS var_conv_cost_inr,
         LOGICAL_OR(cost_centre <> source_cost_centre)         AS cost_centre_restated
  FROM silver_scn1.fact_cogs_monthly
  GROUP BY month, line_id
)
SELECT u.month, u.line_id, p.analysis_period, u.site_id,
       u.capacity_units, u.produced_units, u.utilisation_pct, u.yield_pct,
       c.units_produced, c.fixed_cost_inr, c.material_cost_inr, c.var_conv_cost_inr,
       SAFE_DIVIDE(c.fixed_cost_inr, c.units_produced) AS fixed_cost_per_unit_inr,
       IFNULL(c.cost_centre_restated, FALSE)           AS cost_centre_restated
FROM silver_scn1.fact_utilisation_monthly u
JOIN gold_scn1.gold_pnl_monthly p USING (month)
LEFT JOIN c USING (month, line_id);
```

### 4.6a `gold_business_unit_monthly` (added 10 Dec)

Source: `ext_business_unit_monthly` from `generate_world.py` (the rest of the company), plus US Generics from the official P&L (migration `2026-12-10_gold_business_unit_monthly.sql`).

```sql
CREATE OR REPLACE TABLE gold_scn1.gold_business_unit_monthly AS
SELECT month, analysis_period, 'US Generics' AS business_unit,
       pnl_net_inr AS net_sales_inr, pnl_net_inr - pnl_cogs_inr - pnl_one_off_inr AS gross_profit_inr
FROM gold_scn1.gold_pnl_monthly
UNION ALL
SELECT b.month, p.analysis_period, b.business_unit, b.net_sales_inr, b.gross_profit_inr
FROM silver_scn1.ext_business_unit_monthly b
JOIN gold_scn1.gold_pnl_monthly p USING (month);
```

### 4.7 `gold_driver_findings`

The table already exists. Add the new columns (`parent_finding_id` was added on 1 Dec 2026):

```sql
ALTER TABLE gold_scn1.gold_driver_findings
  ADD COLUMN IF NOT EXISTS finding_id STRING,          -- GENERATE_UUID() at insert
  ADD COLUMN IF NOT EXISTS check_id STRING,
  ADD COLUMN IF NOT EXISTS contribution_unit STRING,
  ADD COLUMN IF NOT EXISTS evidence JSON,
  ADD COLUMN IF NOT EXISTS parent_finding_id STRING;   -- breakdown row -> its verdict row
```

### 4.8 Declared keys

BigQuery does not enforce these constraints, but it records them in the schema for every tool and reader, and its query planner uses them. The checks in §5 are what actually enforce them. Because the tables are rebuilt with `CREATE OR REPLACE`, run this block after every rebuild.

```sql
ALTER TABLE gold_scn1.gold_dim_molecule     ADD PRIMARY KEY (molecule_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_pnl_monthly      ADD PRIMARY KEY (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_fct_margin       ADD PRIMARY KEY (month, sku_id, customer_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_market_monthly   ADD PRIMARY KEY (month, molecule_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_shortage_monthly ADD PRIMARY KEY (month, molecule_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_buyer_group_monthly ADD PRIMARY KEY (month, customer_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_business_unit_monthly ADD PRIMARY KEY (month, business_unit) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_customer_monthly ADD PRIMARY KEY (month, customer_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_plant_monthly    ADD PRIMARY KEY (month, line_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_driver_findings  ADD PRIMARY KEY (run_id, finding_id) NOT ENFORCED;

ALTER TABLE gold_scn1.gold_fct_margin
  ADD CONSTRAINT fk_fct_molecule FOREIGN KEY (molecule_id)          REFERENCES gold_scn1.gold_dim_molecule (molecule_id) NOT ENFORCED,
  ADD CONSTRAINT fk_fct_market   FOREIGN KEY (month, molecule_id)   REFERENCES gold_scn1.gold_market_monthly (month, molecule_id) NOT ENFORCED,
  ADD CONSTRAINT fk_fct_customer FOREIGN KEY (month, customer_id)   REFERENCES gold_scn1.gold_customer_monthly (month, customer_id) NOT ENFORCED,
  ADD CONSTRAINT fk_fct_plant    FOREIGN KEY (month, line_id)       REFERENCES gold_scn1.gold_plant_monthly (month, line_id) NOT ENFORCED,
  ADD CONSTRAINT fk_fct_month    FOREIGN KEY (month)                REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_market_monthly
  ADD CONSTRAINT fk_market_molecule FOREIGN KEY (molecule_id) REFERENCES gold_scn1.gold_dim_molecule (molecule_id) NOT ENFORCED,
  ADD CONSTRAINT fk_market_month    FOREIGN KEY (month)       REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_shortage_monthly
  ADD CONSTRAINT fk_shortage_molecule FOREIGN KEY (molecule_id) REFERENCES gold_scn1.gold_dim_molecule (molecule_id) NOT ENFORCED,
  ADD CONSTRAINT fk_shortage_month    FOREIGN KEY (month)       REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_buyer_group_monthly
  ADD CONSTRAINT fk_buyer_group_customer FOREIGN KEY (month, customer_id) REFERENCES gold_scn1.gold_customer_monthly (month, customer_id) NOT ENFORCED,
  ADD CONSTRAINT fk_buyer_group_month    FOREIGN KEY (month)              REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_business_unit_monthly
  ADD CONSTRAINT fk_business_unit_month FOREIGN KEY (month) REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_customer_monthly
  ADD CONSTRAINT fk_customer_month FOREIGN KEY (month) REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_plant_monthly
  ADD CONSTRAINT fk_plant_month FOREIGN KEY (month) REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;
```

### 4.9 Dashboard views (no stored data; they read only the gold tables)

These keep the dashboard working with the same columns as the old tables.

- **Changed 1 Dec 2026:** `vw_kpi_summary.gtn_pct` is in USD, matching `meta_metric.gtn_pct` (FY moves from 23.570% to 23.567%; PRE and PY are unchanged). `vw_margin_floor` takes its half-year split from `gold_pnl_monthly` instead of a fixed date; its output is identical.
- **Thresholds still in SQL:** `vw_signals` (10%, 20%, 20% GM, 3 pp) and the `vw_margin_floor` action rules. They move to a `meta_threshold` registry once the business agrees the values (handoff §9, item 5).

```sql
CREATE OR REPLACE VIEW gold_scn1.vw_kpi_summary AS
WITH f AS (
  SELECT analysis_period,
         SUM(gross_sales_inr) AS gross_sales_inr, SUM(deductions_inr) AS deductions_inr,
         SUM(net_sales_inr) AS net_sales_inr, SUM(net_sales_inr_cc) AS net_sales_inr_cc,
         SUM(cogs_inr) AS cogs_inr, SUM(one_off_provision_inr) AS one_off_inr,
         SUM(units) AS units, SUM(doses) AS doses,
         SUM(gross_sales_usd) AS gross_sales_usd, SUM(deductions_usd) AS deductions_usd   -- GTN % is defined in USD (meta_metric.gtn_pct)
  FROM gold_scn1.gold_fct_margin GROUP BY 1
),
mk AS (   -- market share weighted by market units
  SELECT analysis_period,
         100 * SAFE_DIVIDE(SUM(our_share_pct / 100 * market_units), SUM(market_units)) AS market_share_pct
  FROM gold_scn1.gold_market_monthly WHERE our_share_pct IS NOT NULL GROUP BY 1
),
k AS (
  SELECT f.analysis_period,
         CASE f.analysis_period WHEN 'PRE' THEN 0 WHEN 'PY' THEN 1 ELSE 2 END AS period_order,
         f.net_sales_inr, f.gross_sales_inr, f.deductions_inr, f.cogs_inr, f.one_off_inr,
         f.net_sales_inr - f.cogs_inr - f.one_off_inr AS gross_profit_inr, f.units, f.doses,
         100 * SAFE_DIVIDE(f.deductions_usd, f.gross_sales_usd)                             AS gtn_pct,
         100 * SAFE_DIVIDE(f.net_sales_inr - f.cogs_inr - f.one_off_inr, f.net_sales_inr)   AS gm_pct,
         100 * SAFE_DIVIDE(f.net_sales_inr - f.cogs_inr, f.net_sales_inr)                   AS run_rate_gm_pct,
         100 * SAFE_DIVIDE(f.net_sales_inr_cc - f.cogs_inr - f.one_off_inr, f.net_sales_inr_cc) AS cc_gm_pct_revenue_only,
         mk.market_share_pct
  FROM f LEFT JOIN mk USING (analysis_period)
)
SELECT *,
  gm_pct - LAG(gm_pct) OVER (ORDER BY period_order)                   AS gm_change_pp,
  run_rate_gm_pct - LAG(run_rate_gm_pct) OVER (ORDER BY period_order) AS run_rate_gm_change_pp,
  100 * SAFE_DIVIDE(net_sales_inr - LAG(net_sales_inr) OVER (ORDER BY period_order),
                    LAG(net_sales_inr) OVER (ORDER BY period_order))  AS net_sales_change_pct
FROM k;

CREATE OR REPLACE VIEW gold_scn1.vw_monthly_trend AS
WITH m AS (
  SELECT month, analysis_period, SUM(net_sales_inr) AS net_sales_inr, SUM(cogs_inr) AS cogs_inr,
         SUM(one_off_provision_inr) AS one_off_inr, SUM(units) AS units,
         LOGICAL_OR(deduction_source = 'imputed_from_pnl') AS has_imputed_deductions
  FROM gold_scn1.gold_fct_margin GROUP BY 1, 2
)
SELECT m.month, m.analysis_period, m.net_sales_inr, m.cogs_inr, m.one_off_inr, m.units,
       m.net_sales_inr - m.cogs_inr - m.one_off_inr AS gross_profit_inr,
       100 * SAFE_DIVIDE(m.net_sales_inr - m.cogs_inr - m.one_off_inr, m.net_sales_inr) AS gm_pct,
       m.one_off_inr > 0 AS has_one_off, m.has_imputed_deductions,
       ly.net_sales_inr AS net_sales_inr_same_month_ly,
       100 * SAFE_DIVIDE(ly.net_sales_inr - ly.cogs_inr - ly.one_off_inr, ly.net_sales_inr) AS gm_pct_same_month_ly,
       100 * SAFE_DIVIDE(m.net_sales_inr - ly.net_sales_inr, ly.net_sales_inr) AS net_sales_yoy_pct
FROM m LEFT JOIN m AS ly ON ly.month = DATE_SUB(m.month, INTERVAL 12 MONTH);   -- BR-34: YoY only

CREATE OR REPLACE VIEW gold_scn1.vw_segment_mix AS
WITH s AS (
  SELECT analysis_period, molecule_segment, SUM(net_sales_inr) AS net_sales_inr, SUM(gross_profit_inr) AS gross_profit_inr
  FROM gold_scn1.gold_fct_margin GROUP BY 1, 2
)
SELECT *,
  100 * SAFE_DIVIDE(gross_profit_inr, net_sales_inr) AS gm_pct,
  100 * SAFE_DIVIDE(net_sales_inr, SUM(net_sales_inr) OVER (PARTITION BY analysis_period))       AS net_sales_share_pct,
  100 * SAFE_DIVIDE(gross_profit_inr, SUM(gross_profit_inr) OVER (PARTITION BY analysis_period)) AS gross_profit_share_pct
FROM s;

CREATE OR REPLACE VIEW gold_scn1.vw_customer_performance AS
WITH c AS (
  SELECT analysis_period, CASE analysis_period WHEN 'PRE' THEN 0 WHEN 'PY' THEN 1 ELSE 2 END AS period_order,
         customer_id, ANY_VALUE(customer_type) AS customer_type, ANY_VALUE(channel) AS channel,
         SUM(gross_sales_usd) AS gross_sales_usd, SUM(chargebacks_usd) AS chargebacks_usd,
         SUM(deductions_usd) AS deductions_usd, SUM(net_sales_usd) AS net_sales_usd,
         SUM(net_sales_inr) AS net_sales_inr, SUM(gross_profit_inr) AS gross_profit_inr, SUM(units) AS units,
         LOGICAL_OR(deduction_source = 'imputed_from_pnl') AS has_imputed_deductions
  FROM gold_scn1.gold_fct_margin GROUP BY 1, 2, 3
),
r AS (
  SELECT *, 100 * SAFE_DIVIDE(deductions_usd, gross_sales_usd) AS gtn_pct,
            100 * SAFE_DIVIDE(chargebacks_usd, gross_sales_usd) AS chargeback_rate_pct,
            100 * SAFE_DIVIDE(gross_profit_inr, net_sales_inr) AS gm_pct
  FROM c
)
SELECT *,
  gm_pct - LAG(gm_pct) OVER w                           AS gm_change_pp,
  chargeback_rate_pct - LAG(chargeback_rate_pct) OVER w AS chargeback_rate_change_pp,
  100 * SAFE_DIVIDE(net_sales_inr - LAG(net_sales_inr) OVER w, LAG(net_sales_inr) OVER w) AS net_sales_change_pct
FROM r WINDOW w AS (PARTITION BY customer_id ORDER BY period_order);

CREATE OR REPLACE VIEW gold_scn1.vw_molecule_performance AS
WITH f AS (   -- fact added up to molecule x period BEFORE joining market (join rule 2)
  SELECT analysis_period, CASE analysis_period WHEN 'PRE' THEN 0 WHEN 'PY' THEN 1 ELSE 2 END AS period_order,
         molecule_id, ANY_VALUE(molecule_segment) AS molecule_segment, ANY_VALUE(therapeutic_class) AS therapeutic_class,
         SUM(units) AS units, SUM(doses) AS doses, SUM(net_sales_usd) AS net_sales_usd,
         SUM(net_sales_inr) AS net_sales_inr, SUM(gross_profit_inr) AS gross_profit_inr
  FROM gold_scn1.gold_fct_margin GROUP BY 1, 2, 3
),
mk AS (
  SELECT analysis_period, molecule_id, AVG(n_competitors) AS avg_competitors, AVG(our_share_pct) AS avg_market_share_pct
  FROM gold_scn1.gold_market_monthly GROUP BY 1, 2
),
r AS (
  SELECT f.*, mk.avg_competitors, mk.avg_market_share_pct,
         SAFE_DIVIDE(f.net_sales_usd, f.doses) AS net_price_per_dose_usd,
         100 * SAFE_DIVIDE(f.gross_profit_inr, f.net_sales_inr) AS gm_pct
  FROM f LEFT JOIN mk USING (analysis_period, molecule_id)
)
SELECT *,
  gm_pct - LAG(gm_pct) OVER w AS gm_change_pp,
  100 * SAFE_DIVIDE(net_price_per_dose_usd - LAG(net_price_per_dose_usd) OVER w, LAG(net_price_per_dose_usd) OVER w) AS price_per_dose_change_pct,
  100 * SAFE_DIVIDE(units - LAG(units) OVER w, LAG(units) OVER w) AS units_change_pct,
  avg_competitors - LAG(avg_competitors) OVER w AS competitors_change
FROM r WINDOW w AS (PARTITION BY molecule_id ORDER BY period_order);

CREATE OR REPLACE VIEW gold_scn1.vw_signals AS   -- BR-25, FY vs PY
WITH mol AS (
  SELECT molecule_id, ANY_VALUE(molecule_segment) AS molecule_segment,
         SAFE_DIVIDE(SUM(IF(analysis_period = 'PY', net_sales_usd, 0)), SUM(IF(analysis_period = 'PY', doses, 0))) AS price_py,
         SAFE_DIVIDE(SUM(IF(analysis_period = 'FY', net_sales_usd, 0)), SUM(IF(analysis_period = 'FY', doses, 0))) AS price_fy,
         SUM(IF(analysis_period = 'PY', units, 0)) AS units_py, SUM(IF(analysis_period = 'FY', units, 0)) AS units_fy,
         SUM(IF(analysis_period = 'PY', gross_profit_inr, 0)) AS gp_py, SUM(IF(analysis_period = 'FY', gross_profit_inr, 0)) AS gp_fy,
         SUM(IF(analysis_period = 'FY', net_sales_inr, 0)) AS net_fy
  FROM gold_scn1.gold_fct_margin GROUP BY 1
),
cust AS (
  SELECT customer_id, molecule_segment,
         100 * SAFE_DIVIDE(SUM(IF(analysis_period = 'PY', chargebacks_usd, 0)), SUM(IF(analysis_period = 'PY', gross_sales_usd, 0))) AS cb_rate_py,
         100 * SAFE_DIVIDE(SUM(IF(analysis_period = 'FY', chargebacks_usd, 0)), SUM(IF(analysis_period = 'FY', gross_sales_usd, 0))) AS cb_rate_fy,
         SUM(IF(analysis_period = 'FY', gross_sales_inr, 0)) AS gross_fy_inr
  FROM gold_scn1.gold_fct_margin GROUP BY 1, 2
)
SELECT 'price_drop' AS signal_type, 'molecule' AS scope_type, molecule_id AS scope_id, molecule_segment,
       100 * (price_fy / price_py - 1) AS metric_value, 'net price per dose down 10% or more' AS rule,
       gp_fy - gp_py AS gross_profit_change_inr
FROM mol WHERE price_py > 0 AND price_fy / price_py - 1 <= -0.10
UNION ALL
SELECT 'volume_drop', 'molecule', molecule_id, molecule_segment, 100 * (units_fy / units_py - 1), 'units down 20% or more', gp_fy - gp_py
FROM mol WHERE units_py > 0 AND units_fy / units_py - 1 <= -0.20
UNION ALL
SELECT 'margin_below_floor', 'molecule', molecule_id, molecule_segment, 100 * SAFE_DIVIDE(gp_fy, net_fy), 'final-year gross margin below 20%', gp_fy - gp_py
FROM mol WHERE net_fy > 0 AND SAFE_DIVIDE(gp_fy, net_fy) < 0.20
UNION ALL
SELECT 'chargeback_jump', 'customer x segment', CONCAT(customer_id, ' x ', molecule_segment), molecule_segment,
       cb_rate_fy - cb_rate_py, 'chargeback rate up 3 pp or more', -(cb_rate_fy - cb_rate_py) / 100 * gross_fy_inr
FROM cust WHERE cb_rate_fy - cb_rate_py >= 3;

CREATE OR REPLACE VIEW gold_scn1.vw_margin_floor AS   -- BR-38, BR-39 (thresholds are assumptions to validate)
WITH cal AS (   -- the analysis year's months from the fiscal calendar; the first 6 are its first half
  SELECT month, ROW_NUMBER() OVER (ORDER BY month) <= 6 AS is_h1
  FROM gold_scn1.gold_pnl_monthly WHERE analysis_period = 'FY'
),
fy AS (
  SELECT molecule_id, ANY_VALUE(molecule_segment) AS molecule_segment,
         SUM(net_sales_inr) AS net_sales_inr, SUM(doses) AS doses, SUM(gross_profit_inr) AS gross_profit_inr,
         SUM(material_inr + var_conv_inr) AS variable_cost_inr,
         SAFE_DIVIDE(SUM(IF(cal.is_h1, gross_profit_inr, 0)), SUM(IF(cal.is_h1, net_sales_inr, 0)))         AS gm_h1,
         SAFE_DIVIDE(SUM(IF(NOT cal.is_h1, gross_profit_inr, 0)), SUM(IF(NOT cal.is_h1, net_sales_inr, 0))) AS gm_h2
  FROM gold_scn1.gold_fct_margin JOIN cal USING (month) WHERE analysis_period = 'FY' GROUP BY 1
),
mk AS (
  SELECT molecule_id,
         AVG(IF(analysis_period = 'PY', n_competitors, NULL)) AS competitors_py,
         AVG(IF(analysis_period = 'FY', n_competitors, NULL)) AS competitors_fy,
         AVG(IF(analysis_period = 'PY', our_share_pct, NULL)) AS share_py,
         AVG(IF(analysis_period = 'FY', our_share_pct, NULL)) AS share_fy
  FROM gold_scn1.gold_market_monthly GROUP BY 1
),
r AS (
  SELECT fy.molecule_id, fy.molecule_segment, fy.net_sales_inr, fy.gross_profit_inr, fy.doses,
         SAFE_DIVIDE(fy.net_sales_inr, fy.doses)                        AS net_price_per_dose_inr,
         SAFE_DIVIDE(fy.variable_cost_inr, fy.doses)                    AS variable_cost_per_dose_inr,
         SAFE_DIVIDE(fy.net_sales_inr - fy.variable_cost_inr, fy.doses) AS contribution_per_dose_inr,
         100 * SAFE_DIVIDE(fy.gross_profit_inr, fy.net_sales_inr)       AS gm_pct,
         100 * fy.gm_h1 AS gm_pct_fy_h1, 100 * fy.gm_h2 AS gm_pct_fy_h2,
         mk.competitors_fy - mk.competitors_py AS competitors_change,
         mk.share_fy - mk.share_py             AS share_change_pp,
         100 * SAFE_DIVIDE(fy.net_sales_inr, SUM(fy.net_sales_inr) OVER ()) AS net_sales_share_pct
  FROM fy LEFT JOIN mk USING (molecule_id)
)
SELECT *,
  CASE
    WHEN contribution_per_dose_inr <= 0                              THEN 'Exit candidate'
    WHEN gm_pct < 20 AND competitors_change > 0                      THEN 'Reprice / walk away'
    WHEN molecule_segment = 'Launch' AND gm_pct_fy_h2 > gm_pct_fy_h1 THEN 'Invest'
    WHEN molecule_segment = 'Tail' AND net_sales_share_pct < 0.5     THEN 'Rationalise'
    WHEN gm_pct >= 20 AND share_change_pp < 0                        THEN 'Defend'
    ELSE 'Maintain'
  END AS action_tag
FROM r;
```

The analysis tables that used to sit in gold (gross-to-net, biggest losses, launch cohort and price/volume/mix inputs) are no longer stored. Each calculation procedure works them out from `gold_fct_margin` for whatever period it is asked about. See `SCENARIO1_REGISTRIES_AND_PROCEDURES.md`.

---

## 5. Cardinality and consistency checks

Run this after every rebuild. **It must return no rows.** Each row it returns names a broken rule.

```sql
WITH checks AS (
  -- 1. Primary keys are unique ------------------------------------------------------------
  SELECT 'duplicate key: gold_dim_molecule' AS failed_check, COUNT(*) AS bad_rows
  FROM (SELECT molecule_id FROM gold_scn1.gold_dim_molecule GROUP BY 1 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_pnl_monthly', COUNT(*)
  FROM (SELECT month FROM gold_scn1.gold_pnl_monthly GROUP BY 1 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_fct_margin', COUNT(*)
  FROM (SELECT month, sku_id, customer_id FROM gold_scn1.gold_fct_margin GROUP BY 1, 2, 3 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_market_monthly', COUNT(*)
  FROM (SELECT month, molecule_id FROM gold_scn1.gold_market_monthly GROUP BY 1, 2 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_customer_monthly', COUNT(*)
  FROM (SELECT month, customer_id FROM gold_scn1.gold_customer_monthly GROUP BY 1, 2 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_plant_monthly', COUNT(*)
  FROM (SELECT month, line_id FROM gold_scn1.gold_plant_monthly GROUP BY 1, 2 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'duplicate key: gold_driver_findings', COUNT(*)
  FROM (SELECT run_id, finding_id FROM gold_scn1.gold_driver_findings GROUP BY 1, 2 HAVING COUNT(*) > 1)
  UNION ALL SELECT 'null key: gold_fct_margin', COUNTIF(month IS NULL OR sku_id IS NULL OR customer_id IS NULL)
  FROM gold_scn1.gold_fct_margin

  -- 2. Every fact row finds exactly one row in each context table (no orphans) -------------
  UNION ALL SELECT 'orphan: fact -> dim_molecule', COUNT(*)
  FROM gold_scn1.gold_fct_margin f LEFT JOIN gold_scn1.gold_dim_molecule d USING (molecule_id) WHERE d.molecule_id IS NULL
  UNION ALL SELECT 'orphan: fact -> market_monthly', COUNT(*)
  FROM gold_scn1.gold_fct_margin f LEFT JOIN gold_scn1.gold_market_monthly m USING (month, molecule_id) WHERE m.month IS NULL
  UNION ALL SELECT 'orphan: fact -> customer_monthly', COUNT(*)
  FROM gold_scn1.gold_fct_margin f LEFT JOIN gold_scn1.gold_customer_monthly c USING (month, customer_id) WHERE c.month IS NULL
  UNION ALL SELECT 'orphan: fact -> plant_monthly', COUNT(*)
  FROM gold_scn1.gold_fct_margin f LEFT JOIN gold_scn1.gold_plant_monthly p USING (month, line_id) WHERE p.month IS NULL
  UNION ALL SELECT 'orphan: fact -> pnl_monthly', COUNT(*)
  FROM gold_scn1.gold_fct_margin f LEFT JOIN gold_scn1.gold_pnl_monthly p USING (month) WHERE p.month IS NULL
  UNION ALL SELECT 'orphan: market -> dim_molecule', COUNT(*)
  FROM gold_scn1.gold_market_monthly m LEFT JOIN gold_scn1.gold_dim_molecule d USING (molecule_id) WHERE d.molecule_id IS NULL

  -- 3. Expected row counts ------------------------------------------------------------------
  UNION ALL SELECT 'row count: fact vs silver sales', ABS((SELECT COUNT(*) FROM gold_scn1.gold_fct_margin)
                                                       - (SELECT COUNT(*) FROM silver_scn1.fact_sales_monthly))
  UNION ALL SELECT 'row count: market = molecules x months', ABS((SELECT COUNT(*) FROM gold_scn1.gold_market_monthly)
       - (SELECT COUNT(*) FROM gold_scn1.gold_dim_molecule) * (SELECT COUNT(*) FROM gold_scn1.gold_pnl_monthly))
  UNION ALL SELECT 'row count: shortage = molecules x months', ABS((SELECT COUNT(*) FROM gold_scn1.gold_shortage_monthly)
       - (SELECT COUNT(*) FROM gold_scn1.gold_dim_molecule) * (SELECT COUNT(*) FROM gold_scn1.gold_pnl_monthly))
  UNION ALL SELECT 'row count: buyer_group = customer_monthly', ABS((SELECT COUNT(*) FROM gold_scn1.gold_buyer_group_monthly)
       - (SELECT COUNT(*) FROM gold_scn1.gold_customer_monthly))
  UNION ALL SELECT 'row count: business_unit = 2 x months', ABS((SELECT COUNT(*) FROM gold_scn1.gold_business_unit_monthly)
       - 2 * (SELECT COUNT(*) FROM gold_scn1.gold_pnl_monthly))
  UNION ALL SELECT 'row count: customer_monthly = customers x months', ABS((SELECT COUNT(*) FROM gold_scn1.gold_customer_monthly)
       - (SELECT COUNT(*) FROM silver_scn1.dim_customer) * (SELECT COUNT(*) FROM gold_scn1.gold_pnl_monthly))
  UNION ALL SELECT 'row count: pnl_monthly = 36', ABS((SELECT COUNT(*) FROM gold_scn1.gold_pnl_monthly) - 36)

  -- 4. One source of truth: the fact adds up to the P&L tie-out ------------------------------
  UNION ALL SELECT 'fact net sales <> pnl_monthly detail', COUNT(*)
  FROM (SELECT month, SUM(net_sales_inr) AS n, SUM(cogs_inr) AS c FROM gold_scn1.gold_fct_margin GROUP BY 1) f
  JOIN gold_scn1.gold_pnl_monthly p USING (month)
  WHERE ABS(f.n - p.detail_net_inr) > 1 OR ABS(f.c - p.detail_cogs_inr) > 1
  UNION ALL SELECT 'months that do not reconcile to the P&L', COUNTIF(NOT reconciles) FROM gold_scn1.gold_pnl_monthly

  -- 5. Copied attributes agree with their source ---------------------------------------------
  UNION ALL SELECT 'segment copy differs from dim_molecule', COUNT(*)
  FROM gold_scn1.gold_fct_margin f JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)
  WHERE f.molecule_segment IS DISTINCT FROM d.molecule_segment
)
SELECT * FROM checks WHERE bad_rows > 0;
```

About check 4: the cost allocated to customers by units adds back exactly to each SKU-month's cost, so the fact's monthly `cogs_inr` must equal the cost ledger. (In today's gold the gap is 0.) If that check ever fires, the usual cause is cost booked for a SKU-month with no sales, which has no fact row to land on. It is not a sign of a broken join.

---

## 6. Build order and migration

| Step | Build | Reads |
|---|---|---|
| 1 | `gold_dim_molecule` | silver |
| 2 | `gold_pnl_monthly` | silver, and bronze (only to count duplicates) |
| 3 | `gold_fct_margin` | silver, steps 1–2 |
| 4 | `gold_market_monthly` | silver, steps 1–2 |
| 4a | `gold_shortage_monthly` (added 10 Dec) | silver, steps 1–2 |
| 5 | `gold_customer_monthly` | silver, steps 2–3 |
| 5a | `gold_buyer_group_monthly` (added 10 Dec) | silver, step 5 |
| 6 | `gold_plant_monthly` | silver, step 2 |
| 6a | `gold_business_unit_monthly` (added 10 Dec) | silver, step 2 |
| 7 | `ALTER` on `gold_driver_findings`; declared keys (§4.8) | — |
| 8 | Dashboard views (§4.9) | steps 3–4 |
| 9 | Checks (§5): no rows returned | all |
| 10 | Drop the 16 old tables listed below, **only after steps 1–9 pass** | — |

Tables to drop in step 10: `gold_dim_molecule_segment`, `gold_kpi_summary`, `gold_monthly_trend`, `gold_segment_mix`, `gold_customer_performance`, `gold_molecule_performance`, `gold_signals`, `gold_pnl_reconciliation`, `gold_pvm_inputs`, `gold_gross_to_net`, `gold_gm_change_by_cell`, `gold_molecule_month_panel`, `gold_customer_contract_panel`, `gold_launch_cohort`, `gold_cost_absorption_fx`, `gold_margin_floor`.

That is 16 names: the 11 summary tables plus the 5 tables that are renamed or merged into the new 7. `gold_fct_margin` and `gold_driver_findings` are rebuilt or altered in place, so they are not dropped.

After the migration, `gold_scn1` holds **7 tables and 7 views**, and nothing else. `gold_shortage_monthly`, `gold_buyer_group_monthly` and `gold_business_unit_monthly` were added on 10 Dec, so it now holds **10 tables and 7 views**.

If a dashboard already points at an old table name, such as `gold_kpi_summary`, either point it at the matching `vw_` view, or create the view under the old name instead.
