-- Scenario 1: buyer groups (ext_buyer_group_monthly -> gold_buyer_group_monthly), 10 Dec 2026
-- generate_world.py writes one row per month x customer with buyer_group_id = customer_id (no consolidation),
-- so bronze is built from bronze dim_customer x the months of ext_market_monthly (same rows as the file).
-- Run before 2026-12-10_proc_m7_h11.sql.

CREATE OR REPLACE TABLE bronze_scn1.ext_buyer_group_monthly AS
SELECT m.month, c.customer_id, c.customer_id AS buyer_group_id
FROM (SELECT DISTINCT month FROM bronze_scn1.ext_market_monthly) m
CROSS JOIN bronze_scn1.dim_customer c;

CREATE OR REPLACE TABLE silver_scn1.ext_buyer_group_monthly AS
SELECT PARSE_DATE('%Y-%m', month) AS month, customer_id, buyer_group_id
FROM bronze_scn1.ext_buyer_group_monthly;

CREATE OR REPLACE TABLE gold_scn1.gold_buyer_group_monthly AS
SELECT b.month, c.analysis_period, b.customer_id, b.buyer_group_id
FROM silver_scn1.ext_buyer_group_monthly b
JOIN gold_scn1.gold_customer_monthly c USING (month, customer_id);

ALTER TABLE gold_scn1.gold_buyer_group_monthly ADD PRIMARY KEY (month, customer_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_buyer_group_monthly
  ADD CONSTRAINT fk_buyer_group_customer FOREIGN KEY (month, customer_id) REFERENCES gold_scn1.gold_customer_monthly (month, customer_id) NOT ENFORCED,
  ADD CONSTRAINT fk_buyer_group_month    FOREIGN KEY (month)              REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;

INSERT INTO meta_scn1.meta_table_catalog
  (table_name, layer, grain, primary_key, description, refresh_schedule, last_refreshed, used_by_methods, owner)
VALUES ('gold_buyer_group_monthly', 'gold', 'one row per customer x month', ['month', 'customer_id'],
        'The buying group each customer belongs to that month', 'manual rebuild (POC)',
        CURRENT_TIMESTAMP(), ['M7'], 'Data engineering');

-- Checks (expect 288 / 0 / 0): rows, duplicate keys, grid mismatches vs gold_customer_monthly.
-- SELECT COUNT(*) FROM gold_scn1.gold_buyer_group_monthly;
-- SELECT COUNT(*) - COUNT(DISTINCT FORMAT('%t|%s', month, customer_id)) FROM gold_scn1.gold_buyer_group_monthly;
-- SELECT COUNT(*) FROM gold_scn1.gold_customer_monthly c FULL JOIN gold_scn1.gold_buyer_group_monthly b USING (month, customer_id)
--   WHERE c.customer_id IS NULL OR b.customer_id IS NULL;

-- Rollback: DROP TABLE gold_scn1.gold_buyer_group_monthly; DROP TABLE silver_scn1.ext_buyer_group_monthly;
--           DROP TABLE bronze_scn1.ext_buyer_group_monthly; DELETE FROM meta_scn1.meta_table_catalog WHERE table_name = 'gold_buyer_group_monthly';
