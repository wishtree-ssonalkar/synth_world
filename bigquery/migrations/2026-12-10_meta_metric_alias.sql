-- Scenario 1: meta_metric_alias, 10 Dec 2026
-- Metric short names (GM, gross margin %, GTN, ...) mapped to metric_id.

CREATE TABLE IF NOT EXISTS meta_scn1.meta_metric_alias (
  metric_id  STRING NOT NULL,
  alias      STRING NOT NULL,
  note       STRING,
  added_by   STRING,
  added_at   TIMESTAMP
)
OPTIONS (description = 'Short names users type for a metric (e.g. GM -> gm_pct). One alias maps to exactly one metric_id. Added 10 Dec 2026, gap #6.');

MERGE meta_scn1.meta_metric_alias t
USING (
  SELECT metric_id, alias, note FROM UNNEST([
    STRUCT('gm_pct' AS metric_id, 'GM' AS alias, CAST(NULL AS STRING) AS note),
    ('gm_pct', 'GM%', NULL),
    ('gm_pct', 'GM %', NULL),
    ('gm_pct', 'gross margin', NULL),
    ('gm_pct', 'gross margin %', NULL),
    ('gm_pct', 'gross margin percent', NULL),
    ('run_rate_gm_pct', 'run-rate GM', NULL),
    ('run_rate_gm_pct', 'run-rate margin', NULL),
    ('run_rate_gm_pct', 'GM excluding one-offs', NULL),
    ('cc_gm_pct_revenue_only', 'CC GM', NULL),
    ('cc_gm_pct_revenue_only', 'constant-currency GM', NULL),
    ('cc_gm_pct_revenue_only', 'GM at constant currency', NULL),
    ('gross_profit', 'GP', NULL),
    ('gtn_pct', 'GTN', NULL),
    ('gtn_pct', 'GTN %', NULL),
    ('gtn_pct', 'gross to net', NULL),
    ('gtn_pct', 'gross-to-net', NULL),
    ('chargeback_rate', 'CB rate', NULL),
    ('chargeback_rate', 'chargeback %', NULL),
    ('net_price_per_dose', 'price per dose', NULL),
    ('unit_cost', 'cost per dose', NULL),
    ('unit_cost', 'COGS per dose', NULL)
  ])
) s
ON LOWER(t.alias) = LOWER(s.alias)
WHEN NOT MATCHED THEN
  INSERT (metric_id, alias, note, added_by, added_at)
  VALUES (s.metric_id, s.alias, s.note, 'data engineering', CURRENT_TIMESTAMP());

-- Integrity checks: each must return 0 rows.
-- l) metric aliases pointing at metrics that do not exist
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

-- Rollback: DROP TABLE meta_scn1.meta_metric_alias;
