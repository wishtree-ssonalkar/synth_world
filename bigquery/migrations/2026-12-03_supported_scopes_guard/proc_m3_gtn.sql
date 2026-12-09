CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m3_gtn(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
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
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M3'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M3 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, lp0 AS list_price_per_dose_cmp, lp1 AS list_price_per_dose_cur, list_chg_pct,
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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, lp0 AS list_price_per_dose_cmp, lp1 AS list_price_per_dose_cur, list_chg_pct)),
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
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, 100 * d.rate0 AS rate_pct_cmp, 100 * d.rate1 AS rate_pct_cur,
                        100 * (d.rate1 - d.rate0) AS rate_change_pp)),
         call_text, CURRENT_TIMESTAMP(), h3_id
  FROM v, UNNEST([
    STRUCT('chargebacks' AS name, SAFE_DIVIDE(v.cb1, v.g1) AS rate1, SAFE_DIVIDE(v.cb0, v.g0) AS rate0),
    STRUCT('rebates'     AS name, SAFE_DIVIDE(v.rb1, v.g1) AS rate1, SAFE_DIVIDE(v.rb0, v.g0) AS rate0),
    STRUCT('returns'     AS name, SAFE_DIVIDE(v.rt1, v.g1) AS rate1, SAFE_DIVIDE(v.rt0, v.g0) AS rate0),
    STRUCT('admin fees'  AS name, SAFE_DIVIDE(v.af1, v.g1) AS rate1, SAFE_DIVIDE(v.af0, v.g0) AS rate0)
  ]) AS d;
END;