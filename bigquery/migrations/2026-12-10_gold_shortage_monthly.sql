-- Scenario 1: drug shortage list (ext_shortage_monthly -> gold_shortage_monthly), 10 Dec 2026
-- generate_world.py writes ext_shortage_monthly = ext_market_monthly's (month, molecule_id) with
-- on_shortage_list FALSE, so bronze is built from bronze ext_market_monthly (same rows as the file).
-- Run before 2026-12-10_proc_m14_exit.sql.

CREATE OR REPLACE TABLE bronze_scn1.ext_shortage_monthly AS
SELECT month, molecule_id, FALSE AS on_shortage_list
FROM bronze_scn1.ext_market_monthly;

CREATE OR REPLACE TABLE silver_scn1.ext_shortage_monthly AS
SELECT PARSE_DATE('%Y-%m', month) AS month, molecule_id, on_shortage_list
FROM bronze_scn1.ext_shortage_monthly;

CREATE OR REPLACE TABLE gold_scn1.gold_shortage_monthly AS
SELECT s.month, p.analysis_period, s.molecule_id, s.on_shortage_list
FROM silver_scn1.ext_shortage_monthly s
JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)     -- portfolio medicines only
JOIN gold_scn1.gold_pnl_monthly p  USING (month);

ALTER TABLE gold_scn1.gold_shortage_monthly ADD PRIMARY KEY (month, molecule_id) NOT ENFORCED;
ALTER TABLE gold_scn1.gold_shortage_monthly
  ADD CONSTRAINT fk_shortage_molecule FOREIGN KEY (molecule_id) REFERENCES gold_scn1.gold_dim_molecule (molecule_id) NOT ENFORCED,
  ADD CONSTRAINT fk_shortage_month    FOREIGN KEY (month)       REFERENCES gold_scn1.gold_pnl_monthly (month) NOT ENFORCED;

INSERT INTO meta_scn1.meta_table_catalog
  (table_name, layer, grain, primary_key, description, refresh_schedule, last_refreshed, used_by_methods, owner)
VALUES ('gold_shortage_monthly', 'gold', 'one row per medicine x month', ['month', 'molecule_id'],
        'Whether the medicine is on the drug shortage list that month', 'manual rebuild (POC)',
        CURRENT_TIMESTAMP(), ['M14'], 'Data engineering');

UPDATE meta_scn1.meta_table_catalog
SET used_by_methods = ARRAY_CONCAT(used_by_methods, ['M14'])
WHERE table_name IN ('gold_market_monthly', 'gold_fct_margin') AND 'M14' NOT IN UNNEST(used_by_methods);

-- Checks (expect 2160 / 0 / 0): rows, duplicate keys, grid mismatches vs gold_market_monthly.
-- SELECT COUNT(*) FROM gold_scn1.gold_shortage_monthly;
-- SELECT COUNT(*) - COUNT(DISTINCT FORMAT('%t|%s', month, molecule_id)) FROM gold_scn1.gold_shortage_monthly;
-- SELECT COUNT(*) FROM gold_scn1.gold_market_monthly k FULL JOIN gold_scn1.gold_shortage_monthly g USING (month, molecule_id)
--   WHERE k.molecule_id IS NULL OR g.molecule_id IS NULL;

-- Rollback: DROP TABLE gold_scn1.gold_shortage_monthly; DROP TABLE silver_scn1.ext_shortage_monthly;
--           DROP TABLE bronze_scn1.ext_shortage_monthly; DELETE FROM meta_scn1.meta_table_catalog WHERE table_name = 'gold_shortage_monthly';
--           remove 'M14' from used_by_methods of gold_market_monthly and gold_fct_margin.
