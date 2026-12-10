-- Scenario 1: company results by business unit (ext_business_unit_monthly -> gold_business_unit_monthly), 10 Dec 2026
-- generate_world.py writes one 'Rest of company' row per month (net sales Rs 400 Cr, gross profit Rs 140 Cr, flat YoY),
-- so bronze is built from the months of ext_market_monthly (same rows as the file). Gold adds 'US Generics' from the official P&L.
-- Run before 2026-12-10_proc_m15_business_unit.sql.

CREATE OR REPLACE TABLE bronze_scn1.ext_business_unit_monthly AS
SELECT month, 'Rest of company' AS business_unit, 4.0e9 AS net_sales_inr, 1.4e9 AS gross_profit_inr
FROM (SELECT DISTINCT month FROM bronze_scn1.ext_market_monthly);

CREATE OR REPLACE TABLE silver_scn1.ext_business_unit_monthly AS
SELECT PARSE_DATE('%Y-%m', month) AS month, business_unit, net_sales_inr, gross_profit_inr
FROM bronze_scn1.ext_business_unit_monthly;

CREATE OR REPLACE TABLE gold_scn1.gold_business_unit_monthly AS
SELECT month, analysis_period, 'US Generics' AS business_unit,
       pnl_net_inr AS net_sales_inr, pnl_net_inr - pnl_cogs_inr - pnl_one_off_inr AS gross_profit_inr
FROM gold_scn1.gold_pnl_monthly
UNION ALL
SELECT b.month, p.analysis_period, b.business_unit, b.net_sales_inr, b.gross_profit_inr
FROM silver_scn1.ext_business_unit_monthly b
JOIN gold_scn1.gold_pnl_monthly p USING (month);

ALTER TABLE gold_scn1.gold_business_unit_monthly ADD PRIMARY KEY (month, business_unit) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_business_unit_monthly
  ADD CONSTRAINT fk_business_unit_month FOREIGN KEY (month) REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;

INSERT INTO meta_scn1.meta_table_catalog
  (table_name, layer, grain, primary_key, description, refresh_schedule, last_refreshed, used_by_methods, owner)
VALUES ('gold_business_unit_monthly', 'gold', 'one row per business unit x month', ['month', 'business_unit'],
        'Company net sales and gross profit by business unit (US Generics from the official P&L, plus the rest of the company)',
        'manual rebuild (POC)', CURRENT_TIMESTAMP(), ['M15'], 'Data engineering');

-- Checks (expect 72 / 0 / 0): rows, duplicate keys, US Generics rows that differ from gold_pnl_monthly.
-- SELECT COUNT(*) FROM gold_scn1.gold_business_unit_monthly;
-- SELECT COUNT(*) - COUNT(DISTINCT FORMAT('%t|%s', month, business_unit)) FROM gold_scn1.gold_business_unit_monthly;
-- SELECT COUNT(*) FROM gold_scn1.gold_business_unit_monthly b JOIN gold_scn1.gold_pnl_monthly p USING (month)
--   WHERE b.business_unit = 'US Generics' AND ABS(b.net_sales_inr - p.pnl_net_inr) > 1;

-- Rollback: DROP TABLE gold_scn1.gold_business_unit_monthly; DROP TABLE silver_scn1.ext_business_unit_monthly;
--           DROP TABLE bronze_scn1.ext_business_unit_monthly; DELETE FROM meta_scn1.meta_table_catalog WHERE table_name = 'gold_business_unit_monthly';
