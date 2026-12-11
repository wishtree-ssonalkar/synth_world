# Synthetic world: Scenario 1, US Generics Margin Erosion

This seeded generator builds a fully synthetic US-generics business for the agentic hypothesis-engine PoC. It plants the drivers of the final-year gross-margin decline from Scenario 1 §9, and computes an **exact answer key** for grading the engine. Every value is a `[SYN]` design parameter, not a claim about Dr. Reddy's.

## Quick start

```bash
pip install numpy pandas pyarrow
python generate_world.py --seed 42 --out out_seed42            # planted world, auto-calibrated
python generate_world.py --seed 42 --out out_null --null       # null world: nothing planted
python generate_world.py --seeds 0-99 --out bench --keys-only \
       --intensities out_seed42/answer_key/intensities.json     # 100-seed benchmark keys
./load_bigquery.sh <gcp-project> <dataset> out_seed42/delivered
```

A single world takes about 8 seconds, including calibration.

## The world

| Element | Design |
|---|---|
| Calendar | 36 months, Oct-2023 to Sep-2026 (ends at Q2 FY27). The prior year (PY) is Oct-24 to Sep-25 and the final year (FY) is Oct-25 to Sep-26. |
| Molecules | 60 in total: 1 × Molecule L (the lenalidomide analogue), 6 × ENTRY (they face new entrants), 20 × MATURE, 15 × LAUNCH (staggered across the 3 years) and 18 × TAIL. |
| SKUs | About 80, with pack sizes, a site and a production line for each. |
| Customers | 8: 3 wholesalers, 3 retail sourcing groups, mail-order, and government. |
| Grain | Month × SKU × customer, with gross sales, chargebacks, rebates, returns and admin fees, giving net sales in USD and INR. |
| Costs | Per pack, in INR: materials (part of it priced in USD), variable conversion, and fixed conversion by line. |
| External feeds | Competitor ANDA approvals and launches, USD/INR, and a market panel (competitor count, price index, share). |

## Planted drivers, red herrings and data-quality traps

**Withheld — this is the graded answer.** The planted drivers with their target
shares and the method expected to find each one, the four red herrings with
their true contributions, and the four data-quality traps have been moved to
`eval/ANSWER_KEY_INTERNAL.md`, which is internal to data engineering. The
authoritative copy is `out_seed42/answer_key/answer_key.json` and `eval_scn1`.

If you maintain the generator you need these numbers — ask data engineering.
If you build the engine or its scoring harness, you should not have them: a
test built from a leaked root cause proves nothing.

## Output layout

```
out_seed42/
  delivered/    what the engine sees (Parquet + CSV, includes DQ traps)
  clean/        same tables without traps (used for the answer key)
  answer_key/   answer_key.json, molecule_cohorts.csv, intensities.json   <- never expose to the engine
```

The 16 tables are:
- `dim_molecule`, `dim_sku`, `dim_customer`, `dim_contract_calendar`
- `fact_sales_monthly`, `fact_cogs_monthly`, `fact_utilisation_monthly`, `fact_provisions`, `fact_service_monthly`
- `ext_competitor_events`, `ext_fx_monthly`, `ext_market_monthly`, `ext_shortage_monthly`, `ext_buyer_group_monthly`, `ext_business_unit_monthly`
- `pnl_us_generics_monthly` (the deterministic layer the engine reconciles to)

## Benchmark modes (statistical-rigour doc §10)

- **Null worlds** (`--null`): no drivers are planted, so the engine should report "no reliable driver" in at least about 95% of seeds. On seed 42 the GM moves −0.07 pp.
- **Planted worlds over many seeds**: with `--intensities` fixed, shares vary naturally with launch timing and noise. Leave out `--intensities` to calibrate every seed to exact targets. Per-driver spreads across seeds are in `eval/ANSWER_KEY_INTERNAL.md`.
- `bench/benchmark_summary.csv` holds the true shares for each seed, so false-discovery rate, power, sizing error and calibration can be scored.

## Simplifications to know about

- Production equals sales (no inventory build), and price is set at SKU-month level for all customers. Customer differences come only through gross-to-net.
- Some intensities are large because they compensate for these simplifications. They are tunable in `DEFAULT_INTENSITY` and `TARGET_SHARE`; the values, and which hypotheses carry no planted signal, are in `eval/ANSWER_KEY_INTERNAL.md`.
