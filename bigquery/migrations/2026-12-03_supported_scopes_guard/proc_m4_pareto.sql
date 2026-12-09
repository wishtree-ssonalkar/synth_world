CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m4_pareto(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m4_pareto(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE coverage FLOAT64;
  DECLARE max_cells INT64;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M4'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M4 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (coverage, max_cells) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.loss_coverage') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.max_cells') AS INT64)
    FROM meta_scn1.meta_method WHERE method_id = 'M4');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M4';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH cells AS (   -- one row per molecule x customer
    SELECT molecule_id, customer_id, ANY_VALUE(molecule_segment) AS molecule_segment,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, net_sales_inr, 0))    AS ns_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           net_sales_inr, 0))    AS ns_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, gross_profit_inr, 0)) AS gp_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           gross_profit_inr, 0)) AS gp_cmp,
      LOGICAL_OR(dq_flags IS NOT NULL)                                            AS has_dq_flags
    FROM gold_scn1.gold_fct_margin
    WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
    GROUP BY molecule_id, customer_id
  ),
  m AS (
    SELECT *, IF(p_metric_id = 'net_sales', ns_cur - ns_cmp, gp_cur - gp_cmp) AS chg FROM cells
  ),
  r AS (
    SELECT *,
      ROW_NUMBER() OVER (ORDER BY chg) AS loss_rank,
      SAFE_DIVIDE(SUM(LEAST(chg, 0)) OVER (ORDER BY chg ROWS UNBOUNDED PRECEDING) - LEAST(chg, 0),
                  SUM(LEAST(chg, 0)) OVER ()) AS cum_share_before,
      SUM(chg) OVER () AS total_chg
    FROM m
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), CAST(NULL AS STRING), 'M4', 'loss cell', CONCAT(molecule_id, ' x ', customer_id),
         chg, IF(p_metric_id = 'net_sales', 'INR net sales', 'INR gross profit'),
         100 * SAFE_DIVIDE(chg, base.ns_cmp_inr),
         SAFE_DIVIDE(chg, total_chg),
         'measured', CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         IF(has_dq_flags, 'Cell contains estimated or remapped rows', NULL),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, loss_rank, molecule_segment, ns_cmp, ns_cur, gp_cmp, gp_cur, cum_share_before)),
         call_text, CURRENT_TIMESTAMP()
  FROM r
  WHERE chg < 0 AND loss_rank <= max_cells AND cum_share_before < coverage;
END;