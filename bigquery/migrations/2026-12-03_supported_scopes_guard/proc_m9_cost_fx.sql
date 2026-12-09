CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m9_cost_fx(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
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
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M9'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M9 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, util_cmp, util_cur, util_chg_pp, fixed_cost_per_unit_chg_pct)),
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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, n_lines_qualifying, qualifying_effect_inr, total_effect_inr)),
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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, fx_cmp_avg, fx_cur_avg, fx_effect_inr, fx_gap_pp)),
         call_text, CURRENT_TIMESTAMP(), NULL
  FROM h7w;
END;