CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_checks(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- Checks C1, C2 and C5 for the scope. A check row is written only when the question is in that
  -- check's meta_check.applies_to_questions (F2). C5 fires only on estimated data (DQ2) at or above
  -- min_estimated_share_pct, and lists the finding scopes whose grade the AI caps (A4).
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_checks(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE c1_gap FLOAT64;
  DECLARE c5_min FLOAT64;
  DECLARE run_c1 BOOL;
  DECLARE run_c2 BOOL;
  DECLARE run_c5 BOOL;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'CHECKS'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'CHECKS does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET (c1_gap, run_c1) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.max_pack_vs_dose_gap_pp') AS FLOAT64),
                     IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C1');
  SET run_c2 = (
    SELECT IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C2');
  SET (c5_min, run_c5) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_estimated_share_pct') AS FLOAT64),
                     IFNULL(p_question_id IN UNNEST(applies_to_questions) AND status = 'active', FALSE)
    FROM meta_scn1.meta_check WHERE check_id = 'C5');
  IF run_c5 AND c5_min IS NULL THEN
    RAISE USING MESSAGE = 'meta_check C5 needs params.min_estimated_share_pct';
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'CHECKS';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH f AS (
    SELECT *, month BETWEEN p_period_start AND p_period_end AS is_cur,
           'imputed_deductions' IN UNNEST(SPLIT(IFNULL(dq_flags, ''), ',')) AS is_estimated,   -- DQ2
           'remapped_sku'       IN UNNEST(SPLIT(IFNULL(dq_flags, ''), ',')) AS is_remapped     -- DQ3 (resolved)
    FROM gold_scn1.gold_fct_margin
    WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
  ),
  c1 AS (   -- C1: price per pack vs price per dose (1 row)
    SELECT
      100 * (SAFE_DIVIDE(SAFE_DIVIDE(SUM(IF(is_cur, net_sales_usd, 0)), SUM(IF(is_cur, units, 0))),
                         SAFE_DIVIDE(SUM(IF(NOT is_cur, net_sales_usd, 0)), SUM(IF(NOT is_cur, units, 0)))) - 1) AS pack_price_chg_pct,
      100 * (SAFE_DIVIDE(SAFE_DIVIDE(SUM(IF(is_cur, net_sales_usd, 0)), SUM(IF(is_cur, doses, 0))),
                         SAFE_DIVIDE(SUM(IF(NOT is_cur, net_sales_usd, 0)), SUM(IF(NOT is_cur, doses, 0)))) - 1) AS dose_price_chg_pct
    FROM f
  ),
  c2 AS (   -- C2: stocking-timing months in the current window, only for customers that bought in scope.
            -- The flag is customer x month: gold has no molecule split for it.
    SELECT STRING_AGG(CONCAT(customer_id, ' ', FORMAT_DATE('%b-%y', month)), ', ' ORDER BY customer_id, month) AS stocking_months,
           COUNT(*) AS n_flags
    FROM gold_scn1.gold_customer_monthly
    WHERE month BETWEEN p_period_start AND p_period_end AND stocking_timing_flag
      AND customer_id IN (SELECT DISTINCT customer_id FROM f WHERE is_cur)
  ),
  c5g AS (  -- C5: estimated and remapped shares for the whole scope and for each customer, molecule, segment, channel
    SELECT g.level, g.scope_key,
      100 * SAFE_DIVIDE(SUM(IF(is_estimated, ABS(net_sales_usd), 0)), SUM(ABS(net_sales_usd))) AS estimated_share_pct,
      100 * SAFE_DIVIDE(SUM(IF(is_remapped,  ABS(net_sales_usd), 0)), SUM(ABS(net_sales_usd))) AS remapped_share_pct
    FROM f, UNNEST([
      STRUCT('scope' AS level, scope_label AS scope_key),
      STRUCT('customer', CONCAT('customer: ', customer_id)),
      STRUCT('molecule', CONCAT('molecule: ', molecule_id)),
      STRUCT('segment',  CONCAT('segment: ', molecule_segment)),
      STRUCT('channel',  CONCAT('channel: ', channel))]) AS g
    WHERE g.level = 'scope' OR g.scope_key <> scope_label
    GROUP BY g.level, g.scope_key
  ),
  c5 AS (
    SELECT
      MAX(IF(level = 'scope', estimated_share_pct, NULL)) AS estimated_share_pct,
      MAX(IF(level = 'scope', remapped_share_pct,  NULL)) AS remapped_share_pct,
      ARRAY_AGG(IF(estimated_share_pct >= c5_min, scope_key, NULL) IGNORE NULLS ORDER BY scope_key) AS capped_scopes,
      ARRAY_AGG(IF(level <> 'scope' AND estimated_share_pct > 0,
                   STRUCT(scope_key AS scope, ROUND(estimated_share_pct, 2) AS estimated_share_pct), NULL)
                IGNORE NULLS ORDER BY estimated_share_pct DESC) AS estimated_by_scope
    FROM c5g
  ),
  c5m AS (  -- C5: data-quality issues recorded for the months (month level)
    SELECT ARRAY_AGG(DISTINCT x IGNORE NULLS) AS dq_issue_ids
    FROM gold_scn1.gold_pnl_monthly, UNNEST(dq_issue_ids) AS x
    WHERE month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), 'C1', 'CHECKS', 'pack-size mix', scope_label, CAST(NULL AS FLOAT64), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         IF(ABS(pack_price_chg_pct - dose_price_chg_pct) > c1_gap, 'check_fired', 'check_passed'),
         CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         IF(ABS(pack_price_chg_pct - dose_price_chg_pct) > c1_gap,
            'Pack-size mix moved: use price per dose, not price per pack', NULL),
         TO_JSON(STRUCT(pack_price_chg_pct, dose_price_chg_pct)), call_text, CURRENT_TIMESTAMP()
  FROM c1
  WHERE run_c1
  UNION ALL
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C2', 'CHECKS', 'stocking timing', scope_label, NULL, NULL, NULL, NULL,
         IF(n_flags > 0, 'check_fired', 'check_passed'), NULL, NULL, NULL,
         IF(n_flags > 0,
            CONCAT(IF(p_scope_type IN ('molecule', 'segment'),
                      'Customer-level flag (gold has no molecule split), for customers that bought in scope. ', ''),
                   'Volume dips that recover are timing, not lost share: ', stocking_months), NULL),
         TO_JSON(STRUCT(n_flags, stocking_months, 'customer' AS flag_level)), call_text, CURRENT_TIMESTAMP()
  FROM c2
  WHERE run_c2
  UNION ALL
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         NULL, 'C5', 'CHECKS', 'data quality', scope_label, NULL, NULL, NULL, NULL,
         IF(ARRAY_LENGTH(capped_scopes) > 0, 'check_fired', 'check_passed'), NULL, NULL, NULL,
         CASE
           WHEN ARRAY_LENGTH(capped_scopes) > 0 THEN
             FORMAT('Estimated deductions (DQ2) are %.1f%% of net sales in scope; cap at B only the findings whose scope is in capped_scopes (%s)',
                    estimated_share_pct, ARRAY_TO_STRING(capped_scopes, ', '))
           WHEN estimated_share_pct > 0 OR remapped_share_pct > 0 THEN
             FORMAT('Caveat only, no cap: estimated deductions %.1f%% of net sales in scope (below %.1f%%); remapped pack codes %.1f%% (DQ3, resolved)',
                    estimated_share_pct, c5_min, remapped_share_pct)
         END,
         TO_JSON(STRUCT(estimated_share_pct, remapped_share_pct, c5_min AS min_estimated_share_pct,
                        capped_scopes, estimated_by_scope, c5m.dq_issue_ids)),
         call_text, CURRENT_TIMESTAMP()
  FROM c5 CROSS JOIN c5m
  WHERE run_c5;
END;