CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_metric_value(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  -- B3: the value of one meta_metric for the scope, in the window and the same months a year earlier.
  -- Writes 3 measured rows (current, comparison, change). The formulas below are the meta_metric.formula_sql
  -- formulas written out (no dynamic SQL), so the procedure works as an authorized routine and runs only
  -- known calculations. A new meta_metric row needs a matching branch here (the procedure refuses it otherwise).
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_metric_value(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE m STRUCT<name STRING, unit STRING, display_unit STRING, gold_table STRING, formula_sql STRING>;
  DECLARE v STRUCT<value_cur FLOAT64, value_cmp FLOAT64, rows_cur INT64, rows_cmp INT64>;
  DECLARE divisor FLOAT64;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'VALUE'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'VALUE does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;

  -- allowed_dimensions guard (3 Dec 2026). meta_metric already records which
  -- dimensions each metric actually has; nothing read it. market_share is
  -- month/analysis_period/molecule_id only, because gold_market_monthly has no
  -- customer column, so a customer, channel or molecule_customer scope used to
  -- return an empty result instead of a refusal. The supported_scopes guard
  -- above cannot express this: it is per-metric, not per-method.
  -- Fails closed: an unknown metric_id or scope_type matches no branch.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_metric m
      WHERE m.metric_id = p_metric_id
        AND (IFNULL(p_scope_type, 'portfolio') = 'portfolio'
          OR (p_scope_type = 'molecule' AND 'molecule_id' IN UNNEST(m.allowed_dimensions))
          OR (p_scope_type = 'customer' AND 'customer_id' IN UNNEST(m.allowed_dimensions))
          OR (p_scope_type = 'segment'  AND 'molecule_segment' IN UNNEST(m.allowed_dimensions))
          OR (p_scope_type = 'channel'  AND 'channel' IN UNNEST(m.allowed_dimensions))
          OR (p_scope_type = 'molecule_customer'
              AND 'molecule_id' IN UNNEST(m.allowed_dimensions)
              AND 'customer_id' IN UNNEST(m.allowed_dimensions)))) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'Metric %s has no %s dimension (see meta_scn1.meta_metric.allowed_dimensions)',
      IFNULL(p_metric_id, 'NULL'), IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET m = (SELECT AS STRUCT name, unit, display_unit, gold_table, formula_sql
           FROM meta_scn1.meta_metric WHERE metric_id = p_metric_id);
  IF m.name IS NULL THEN
    RAISE USING MESSAGE = FORMAT('Unknown metric: %s', IFNULL(p_metric_id, 'NULL'));
  END IF;
  IF p_metric_id NOT IN ('net_sales', 'gross_sales', 'gross_profit', 'units', 'gm_pct', 'run_rate_gm_pct',
                         'cc_gm_pct_revenue_only', 'gtn_pct', 'chargeback_rate', 'net_price_per_dose',
                         'unit_cost', 'market_share') THEN
    RAISE USING MESSAGE = FORMAT('No calculation for metric %s in proc_metric_value yet', p_metric_id);
  END IF;
  SET divisor = IF(m.display_unit = 'Rs Cr', 1e7, 1);

  IF m.gold_table = 'gold_fct_margin' THEN
    SET v = (
      WITH w AS (   -- the fact added up to one row per window
        SELECT month BETWEEN p_period_start AND p_period_end AS is_cur, COUNT(*) AS n,
          SUM(net_sales_inr) AS ns_inr, SUM(net_sales_inr_cc) AS ns_cc, SUM(cogs_inr) AS cogs,
          SUM(one_off_provision_inr) AS one_off, SUM(gross_profit_inr) AS gp, SUM(run_rate_gross_profit_inr) AS rr_gp,
          SUM(gross_sales_inr) AS gs_inr, SUM(chargebacks_usd) AS cb_usd, SUM(gross_sales_usd) AS gs_usd,
          SUM(deductions_usd) AS ded_usd, SUM(net_sales_usd) AS ns_usd, SUM(doses) AS doses, SUM(units) AS units
        FROM gold_scn1.gold_fct_margin
        WHERE (month BETWEEN p_period_start AND p_period_end OR month BETWEEN cmp_start AND cmp_end)
          AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, customer_id, molecule_segment, channel)
        GROUP BY 1
      ),
      x AS (
        SELECT is_cur, n,
          CASE p_metric_id
            WHEN 'net_sales'              THEN ns_inr
            WHEN 'gross_sales'            THEN gs_inr
            WHEN 'gross_profit'           THEN gp
            WHEN 'units'                  THEN units
            WHEN 'gm_pct'                 THEN 100 * SAFE_DIVIDE(gp, ns_inr)
            WHEN 'run_rate_gm_pct'        THEN 100 * SAFE_DIVIDE(rr_gp, ns_inr)
            WHEN 'cc_gm_pct_revenue_only' THEN 100 * SAFE_DIVIDE(ns_cc - cogs - one_off, ns_cc)
            WHEN 'gtn_pct'                THEN 100 * SAFE_DIVIDE(ded_usd, gs_usd)
            WHEN 'chargeback_rate'        THEN 100 * SAFE_DIVIDE(cb_usd, gs_usd)
            WHEN 'net_price_per_dose'     THEN SAFE_DIVIDE(ns_usd, doses)
            WHEN 'unit_cost'              THEN SAFE_DIVIDE(cogs, doses)
          END AS value
        FROM w
      )
      SELECT AS STRUCT MAX(IF(is_cur, value, NULL)) AS value_cur, MAX(IF(NOT is_cur, value, NULL)) AS value_cmp,
             IFNULL(MAX(IF(is_cur, n, NULL)), 0) AS rows_cur, IFNULL(MAX(IF(NOT is_cur, n, NULL)), 0) AS rows_cmp
      FROM x);
  ELSEIF m.gold_table = 'gold_market_monthly' THEN
    IF p_scope_type IN ('customer', 'channel') THEN
      RAISE USING MESSAGE = 'Market share has no customer or channel split';
    END IF;
    SET v = (
      WITH w AS (   -- same filter as vw_kpi_summary: months where our share is known
        SELECT k.month BETWEEN p_period_start AND p_period_end AS is_cur, COUNT(*) AS n,
               100 * SAFE_DIVIDE(SUM(k.our_share_pct / 100 * k.market_units), SUM(k.market_units)) AS value
        FROM gold_scn1.gold_market_monthly k
        JOIN gold_scn1.gold_dim_molecule d ON d.molecule_id = k.molecule_id
        WHERE (k.month BETWEEN p_period_start AND p_period_end OR k.month BETWEEN cmp_start AND cmp_end)
          AND k.our_share_pct IS NOT NULL
          AND engine_scn1.in_scope(p_scope_type, p_scope_id, k.molecule_id, NULL, d.molecule_segment, NULL)
        GROUP BY 1
      )
      SELECT AS STRUCT MAX(IF(is_cur, value, NULL)) AS value_cur, MAX(IF(NOT is_cur, value, NULL)) AS value_cmp,
             IFNULL(MAX(IF(is_cur, n, NULL)), 0) AS rows_cur, IFNULL(MAX(IF(NOT is_cur, n, NULL)), 0) AS rows_cmp
      FROM w);
  ELSE
    RAISE USING MESSAGE = FORMAT('Metric %s reads %s, which proc_metric_value does not support', p_metric_id, m.gold_table);
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings
  WHERE run_id = p_run_id AND method_id = 'VALUE' AND metric_id = p_metric_id
    AND scope = scope_label AND period_scope = period_label;

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         CAST(NULL AS STRING), CAST(NULL AS STRING), 'VALUE',
         FORMAT('%s (%s)', m.name, r.part), scope_label, r.value, m.unit,
         CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         'measured', CAST(NULL AS STRING), CAST(NULL AS STRING), CAST(NULL AS STRING),
         r.caveat,
         TO_JSON(STRUCT(p_metric_id AS metric_id, r.part, r.window_start, r.window_end, r.value,
                        r.value / divisor AS value_display, m.display_unit, m.unit,
                        v.value_cur, v.value_cmp,
                        IF(m.unit = 'pct', v.value_cur - v.value_cmp, NULL)                        AS change_pp,
                        IF(m.unit = 'pct', NULL, 100 * SAFE_DIVIDE(v.value_cur - v.value_cmp, ABS(v.value_cmp))) AS change_pct,
                        v.rows_cur, v.rows_cmp, m.formula_sql)),
         call_text, CURRENT_TIMESTAMP()
  FROM UNNEST([
    STRUCT('current' AS part, p_period_start AS window_start, p_period_end AS window_end, v.value_cur AS value,
           IF(v.rows_cur = 0, 'No data in the current window', CAST(NULL AS STRING)) AS caveat),
    STRUCT('comparison', cmp_start, cmp_end, v.value_cmp,
           IF(v.rows_cmp = 0, 'No data in the comparison window (data starts Oct-23)', NULL)),
    STRUCT('change', p_period_start, p_period_end, v.value_cur - v.value_cmp,
           IF(v.rows_cur = 0 OR v.rows_cmp = 0, 'Change not available: a window has no data', NULL))]) AS r;
END;