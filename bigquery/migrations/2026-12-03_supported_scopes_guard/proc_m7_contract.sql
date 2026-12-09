CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m7_contract(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m7_contract(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_step FLOAT64;
  DECLARE n_before INT64;
  DECLARE n_after INT64;
  DECLARE max_cust INT64;
  DECLARE min_conc FLOAT64;
  DECLARE spread_conc FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;
  DECLARE h4_id STRING DEFAULT GENERATE_UUID();   -- verdict row id; per-customer rows point to it (parent_finding_id)
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M7'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M7 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));

  SET (min_step, n_before, n_after, max_cust, min_conc, spread_conc, nature, duration) = (
    SELECT AS STRUCT
      CAST(JSON_VALUE(params, '$.min_cb_step_pp')           AS FLOAT64),
      CAST(JSON_VALUE(params, '$.months_before')            AS INT64),
      CAST(JSON_VALUE(params, '$.months_after')             AS INT64),
      CAST(JSON_VALUE(params, '$.max_customers')            AS INT64),
      CAST(JSON_VALUE(params, '$.min_concentration')        AS FLOAT64),
      CAST(JSON_VALUE(params, '$.spread_max_concentration') AS FLOAT64),
      default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H4' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M7');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M7';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at, parent_finding_id)
  WITH cs AS (       -- the fact added up to the customer grain FIRST: 1 row per customer x month
    SELECT month, customer_id,
           SUM(gross_sales_usd) AS gross_usd, SUM(chargebacks_usd) AS cb_usd,
           LOGICAL_OR(deduction_source = 'imputed_from_pnl') AS imputed
    FROM gold_scn1.gold_fct_margin
    WHERE engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
    GROUP BY month, customer_id
  ),
  t AS (             -- still 1 row per customer x month (joined on the full key)
    SELECT c.month, c.customer_id, c.channel, c.reset_month, c.months_from_reset, c.stocking_timing_flag,
           cs.gross_usd, cs.cb_usd, cs.imputed
    FROM gold_scn1.gold_customer_monthly c
    JOIN cs USING (month, customer_id)
  ),
  resets AS (        -- 1 row per customer: its latest reset near the two windows
    SELECT customer_id, reset_month,
      SAFE_DIVIDE(SUM(IF(months_from_reset BETWEEN -n_before AND -1, cb_usd, 0)),
                  SUM(IF(months_from_reset BETWEEN -n_before AND -1, gross_usd, 0))) AS cb_before,
      SAFE_DIVIDE(SUM(IF(months_from_reset BETWEEN 0 AND n_after - 1, cb_usd, 0)),
                  SUM(IF(months_from_reset BETWEEN 0 AND n_after - 1, gross_usd, 0))) AS cb_after
    FROM t
    WHERE reset_month BETWEEN DATE_SUB(cmp_start, INTERVAL n_before MONTH) AND p_period_end
    GROUP BY customer_id, reset_month
    QUALIFY ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY reset_month DESC) = 1
  ),
  cust AS (          -- 1 row per customer
    SELECT customer_id, ANY_VALUE(channel) AS channel,
      SAFE_DIVIDE(SUM(IF(month BETWEEN p_period_start AND p_period_end, cb_usd, 0)),
                  SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_usd, 0)))     AS cb_cur,
      SAFE_DIVIDE(SUM(IF(month BETWEEN cmp_start AND cmp_end, cb_usd, 0)),
                  SUM(IF(month BETWEEN cmp_start AND cmp_end, gross_usd, 0)))               AS cb_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_usd, 0))                  AS gross_cur,
      STRING_AGG(IF(month BETWEEN p_period_start AND p_period_end AND stocking_timing_flag,
                    FORMAT_DATE('%b-%y', month), NULL), ', ' ORDER BY month)                AS stocking_months,
      LOGICAL_OR(imputed AND (month BETWEEN p_period_start AND p_period_end
                              OR month BETWEEN cmp_start AND cmp_end))                      AS imputed
    FROM t
    GROUP BY customer_id
  ),
  ranked AS (
    SELECT c.*, r.reset_month, r.cb_before, r.cb_after,
      100 * (r.cb_after - r.cb_before)                             AS step_pp,
      r.reset_month IS NOT NULL                                    AS reset_in_window,
      -(c.cb_cur - c.cb_cmp) * c.gross_cur                         AS effect_usd,
      ROW_NUMBER() OVER (ORDER BY -(c.cb_cur - c.cb_cmp) * c.gross_cur) AS adverse_rank
    FROM cust c LEFT JOIN resets r USING (customer_id)
  ),
  summ AS (
    SELECT
      COUNTIF(reset_in_window AND step_pp >= min_step)                       AS n_step,
      SAFE_DIVIDE(SUM(IF(adverse_rank <= max_cust, LEAST(effect_usd, 0), 0)),
                  SUM(LEAST(effect_usd, 0)))                                 AS concentration,
      SUM(IF(adverse_rank <= max_cust, effect_usd, 0))                       AS top_effect_usd,
      STRING_AGG(IF(adverse_rank <= max_cust, customer_id, NULL), ', ')      AS top_customers,
      LOGICAL_OR(imputed)                                                    AS imputed
    FROM ranked
  ),
  sv AS (
    SELECT *,
      CASE WHEN n_step BETWEEN 1 AND max_cust AND concentration >= min_conc THEN 'supported'
           WHEN n_step = 0 OR concentration < spread_conc THEN 'contradicted'
           ELSE 'inconclusive' END AS h4_verdict
    FROM summ
  )
  -- Row 1: H4 verdict
  SELECT h4_id, p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H4', CAST(NULL AS STRING), 'M7', 'contract resets at large buyers', scope_label,
         top_effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(top_effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(top_effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         h4_verdict, engine_scn1.grade(h4_verdict, max_grade), nature, duration,
         IF(imputed, 'Includes estimated wholesaler deductions (DQ2)', NULL),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, n_step AS customers_with_step, concentration, top_customers)),
         call_text, CURRENT_TIMESTAMP(), CAST(NULL AS STRING)
  FROM sv
  UNION ALL
  -- Rows 2+: per customer (no hypothesis_id, parent = row 1)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, NULL, 'M7', 'chargeback rate change', CONCAT('customer: ', customer_id),
         effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         'measured', NULL, NULL, NULL,
         NULLIF(CONCAT(
           IF(stocking_months IS NULL, '', CONCAT('Stocking timing in ', stocking_months, ': volume dips are timing, not lost share (C2). ')),
           IF(imputed, 'Includes estimated deductions (DQ2).', '')), ''),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, channel, reset_month, 100 * cb_before AS cb_rate_pct_before_reset,
                        100 * cb_after AS cb_rate_pct_after_reset, step_pp,
                        100 * cb_cmp AS cb_rate_pct_cmp, 100 * cb_cur AS cb_rate_pct_cur, adverse_rank)),
         call_text, CURRENT_TIMESTAMP(), h4_id
  FROM ranked
  WHERE reset_in_window OR adverse_rank <= 5;
END;