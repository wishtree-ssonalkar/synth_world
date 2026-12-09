CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m1_reconcile(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- preamble ---------------------------------------------------------------
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m1_reconcile(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE n_months INT64 DEFAULT DATE_DIFF(p_period_end, p_period_start, MONTH) + 1;
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  -- method-specific ----------------------------------------------------------
  DECLARE min_share FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M1'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M1 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, NULL, NULL));

  SET (min_share, nature, duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_share_of_net_pct') AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H10' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M1');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M1';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH w AS (            -- one row per month (the table's grain), both windows
    SELECT r.*, r.month BETWEEN p_period_start AND p_period_end AS is_cur
    FROM gold_scn1.gold_pnl_monthly r
    WHERE r.month BETWEEN p_period_start AND p_period_end
       OR r.month BETWEEN cmp_start AND cmp_end
  ),
  s AS (
    SELECT
      COUNT(*)                                                             AS months_found,
      COUNTIF(NOT reconciles)                                              AS months_failed,
      MAX(ABS(net_gap_pct))                                                AS worst_net_gap_pct,
      STRING_AGG(IF(reconciles, NULL, FORMAT_DATE('%b-%y', month)), ', ')  AS failed_months,
      SUM(IF(is_cur, pnl_net_inr, 0))                                      AS net_cur,
      SUM(IF(is_cur, IFNULL(pnl_one_off_inr, 0), 0))                       AS one_off_cur,
      SUM(IF(NOT is_cur, IFNULL(pnl_one_off_inr, 0), 0))                   AS one_off_cmp,
      STRING_AGG(IF(is_cur, non_recurring_items, NULL), '; ')              AS items_cur
    FROM w
  ),
  v AS (
    SELECT *,
      100 * SAFE_DIVIDE(one_off_cur, net_cur) AS one_off_share_pct,
      CASE WHEN one_off_cur = 0 THEN 'contradicted'
           WHEN 100 * SAFE_DIVIDE(one_off_cur, net_cur) >= min_share THEN 'supported'
           ELSE 'inconclusive' END AS h10_verdict
    FROM s
  )
  -- Row 1: check C6
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C6', 'M1', 'P&L reconciliation', 'portfolio',
         NULL, NULL, NULL, NULL,
         IF(months_failed = 0 AND months_found = 2 * n_months, 'check_passed', 'check_fired'),
         NULL, NULL, NULL,
         CASE WHEN months_found < 2 * n_months THEN 'Some months in the window have no data. Stop.'
              WHEN months_failed > 0 THEN CONCAT('Detail does not tie to the P&L in ', failed_months, '. Stop and flag.')
         END,
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, months_found, 2 * n_months AS months_expected, months_failed, worst_net_gap_pct)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  UNION ALL
  -- Row 2: hypothesis H10 (a positive value means fewer one-offs, which helps profit)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H10', NULL, 'M1', 'one-off provisions', 'portfolio',
         -(one_off_cur - one_off_cmp), 'INR gross profit',
         100 * SAFE_DIVIDE(-(one_off_cur - one_off_cmp), base.ns_cmp_inr),
         SAFE_DIVIDE(-(one_off_cur - one_off_cmp), base.gp_cur_inr - base.gp_cmp_inr),
         h10_verdict, engine_scn1.grade(h10_verdict, max_grade), nature, duration,
         IF(items_cur IS NULL, NULL, CONCAT('Non-recurring items: ', items_cur)),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, one_off_cur, one_off_cmp, one_off_share_pct, min_share AS threshold_pct)),
         call_text, CURRENT_TIMESTAMP()
  FROM v;
END;