-- Scenario 1: M11 proc_m11_service (H9 supply or service problems), 10 Dec 2026
-- Fill rate = units / units_ordered. Supported when a molecule that lost share had a
-- fill-rate drop >= min_fill_rate_drop_pp in the lag_months before; contradicted when
-- fill rate stayed within stable_band_pp. Params come from meta_hypothesis H9.

CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m11_service(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m11_service(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_drop FLOAT64;
  DECLARE stable_band FLOAT64;
  DECLARE lag_min INT64;
  DECLARE lag_max INT64;
  DECLARE max_grade STRING;

  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M11'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M11 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;
  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;

  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (min_drop, stable_band, lag_min, lag_max) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_fill_rate_drop_pp') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.stable_band_pp') AS FLOAT64),
                     (SELECT MIN(CAST(JSON_VALUE(l) AS INT64)) FROM UNNEST(JSON_QUERY_ARRAY(params, '$.lag_months')) l),
                     (SELECT MAX(CAST(JSON_VALUE(l) AS INT64)) FROM UNNEST(JSON_QUERY_ARRAY(params, '$.lag_months')) l)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H9' AND status = 'active');
  IF min_drop IS NULL OR stable_band IS NULL OR lag_min IS NULL THEN
    RAISE USING MESSAGE = 'H9 params missing in meta_hypothesis (min_fill_rate_drop_pp, stable_band_pp, lag_months)';
  END IF;
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M11');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M11';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH ours AS (     -- 1 row per month x molecule in scope
    SELECT f.month, f.molecule_id,
           SUM(f.units) AS units, SUM(f.units_ordered) AS units_ordered, SUM(f.net_sales_usd) AS net_usd
    FROM gold_scn1.gold_fct_margin f
    JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)
    WHERE engine_scn1.in_scope(p_scope_type, p_scope_id, f.molecule_id, NULL, d.molecule_segment, NULL)
    GROUP BY f.month, f.molecule_id
  ),
  panel AS (
    SELECT o.*, 100 * SAFE_DIVIDE(o.units, o.units_ordered) AS fill_pct, k.market_units, k.our_share_pct
    FROM ours o
    LEFT JOIN gold_scn1.gold_market_monthly k USING (month, molecule_id)
  ),
  mol AS (           -- 1 row per molecule: share change, and fill rate in the windows lagged by lag_min..lag_max months
    SELECT molecule_id,
      SAFE_DIVIDE(SUM(IF(month BETWEEN p_period_start AND p_period_end, our_share_pct * market_units, 0)),
                  SUM(IF(month BETWEEN p_period_start AND p_period_end AND our_share_pct IS NOT NULL, market_units, 0))) AS share_cur,
      SAFE_DIVIDE(SUM(IF(month BETWEEN cmp_start AND cmp_end, our_share_pct * market_units, 0)),
                  SUM(IF(month BETWEEN cmp_start AND cmp_end AND our_share_pct IS NOT NULL, market_units, 0)))         AS share_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, market_units, 0))                                         AS market_units_cur,
      SAFE_DIVIDE(SUM(IF(month BETWEEN p_period_start AND p_period_end, net_usd, 0)),
                  SUM(IF(month BETWEEN p_period_start AND p_period_end, units, 0)))                                   AS net_per_unit_cur,
      100 * SAFE_DIVIDE(
        SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL lag_max MONTH) AND DATE_SUB(p_period_end, INTERVAL lag_min MONTH), units, 0)),
        SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL lag_max MONTH) AND DATE_SUB(p_period_end, INTERVAL lag_min MONTH), units_ordered, 0))) AS fill_cur,
      100 * SAFE_DIVIDE(
        SUM(IF(month BETWEEN DATE_SUB(cmp_start, INTERVAL lag_max MONTH) AND DATE_SUB(cmp_end, INTERVAL lag_min MONTH), units, 0)),
        SUM(IF(month BETWEEN DATE_SUB(cmp_start, INTERVAL lag_max MONTH) AND DATE_SUB(cmp_end, INTERVAL lag_min MONTH), units_ordered, 0)))         AS fill_cmp,
      MIN(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL lag_max MONTH) AND DATE_SUB(p_period_end, INTERVAL lag_min MONTH), fill_pct, NULL))   AS fill_min_month
    FROM panel
    GROUP BY molecule_id
  ),
  mv AS (            -- verdict per molecule that lost share
    SELECT *,
      share_cur - share_cmp AS share_change_pp,
      fill_cur - fill_cmp   AS fill_change_pp,
      fill_cmp - fill_min_month AS worst_month_drop_pp,
      CASE
        WHEN fill_cur IS NULL OR fill_cmp IS NULL THEN 'inconclusive'
        WHEN fill_cmp - fill_min_month >= min_drop OR fill_cmp - fill_cur >= min_drop THEN 'supported'
        WHEN ABS(fill_cur - fill_cmp) <= stable_band AND fill_cmp - fill_min_month < min_drop THEN 'contradicted'
        ELSE 'inconclusive'
      END AS mol_verdict,
      (share_cur - share_cmp) / 100 * market_units_cur * net_per_unit_cur AS lost_share_usd
    FROM mol
    WHERE share_cur < share_cmp
  ),
  s AS (             -- 1 row for the scope
    SELECT
      COUNT(*) AS n_share_loss,
      COUNTIF(mol_verdict = 'supported')    AS n_supported,
      COUNTIF(mol_verdict = 'contradicted') AS n_contradicted,
      COUNTIF(mol_verdict = 'inconclusive') AS n_inconclusive,
      IFNULL(SUM(IF(mol_verdict = 'supported', lost_share_usd, 0)), 0) AS effect_usd,
      MAX(ABS(fill_change_pp)) AS max_abs_fill_change_pp,
      MAX(worst_month_drop_pp) AS max_worst_month_drop_pp,
      ARRAY_AGG(IF(mol_verdict != 'contradicted',
                   STRUCT(molecule_id, mol_verdict AS verdict, share_change_pp, fill_cmp, fill_cur, fill_change_pp, worst_month_drop_pp),
                   NULL) IGNORE NULLS ORDER BY molecule_id) AS flagged_molecules
    FROM mv
  ),
  v AS (
    SELECT s.*,
      CASE WHEN n_supported > 0 THEN 'supported'
           WHEN n_inconclusive > 0 THEN 'inconclusive'
           ELSE 'contradicted' END AS verdict
    FROM s
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H9', CAST(NULL AS STRING), 'M11',
         'service',
         IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio'),
         v.effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(v.effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(v.effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         v.verdict, engine_scn1.grade(v.verdict, max_grade),
         h.default_nature, h.expected_duration,
         CASE WHEN v.n_share_loss = 0 THEN 'No molecule in scope lost market share, so service cannot explain a share loss'
              WHEN v.verdict = 'contradicted' THEN FORMAT('Fill rate stable within %.0f pp for all %d molecule(s) that lost share', stable_band, v.n_share_loss)
         END,
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, lag_min, lag_max, min_drop AS min_fill_rate_drop_pp,
                        stable_band AS stable_band_pp, v.n_share_loss AS molecules_with_share_loss, v.n_supported,
                        v.n_contradicted, v.n_inconclusive, v.max_abs_fill_change_pp, v.max_worst_month_drop_pp,
                        v.flagged_molecules)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  LEFT JOIN meta_scn1.meta_hypothesis h
    ON h.hypothesis_id = 'H9' AND h.status = 'active';
END;

-- Registry: M11 goes live. Market share has no customer or channel split, so those scopes are removed.
UPDATE meta_scn1.meta_method
SET status = 'live', supported_scopes = ['portfolio', 'molecule', 'segment']
WHERE method_id = 'M11';

-- After deploy: authorize proc_m11_service on gold_scn1 (15 -> 16 routines).
-- Rollback: DROP PROCEDURE engine_scn1.proc_m11_service;
--           UPDATE meta_scn1.meta_method SET status = 'planned', supported_scopes = ['portfolio', 'molecule', 'customer', 'segment', 'channel'] WHERE method_id = 'M11';
