-- Scenario 1: M15 proc_m15_business_unit (H8 part of the decline is outside US generics), 10 Dec 2026
-- Splits the company-wide change (gross profit for margin metrics, else net sales) into US Generics and the rest
-- of the company. Supported when the rest of the company moves the same way and is >= min_share_pct of the company
-- change; contradicted when it stays within stable_band_pct or moves the other way. Portfolio scope only.
-- Needs 2026-12-10_gold_business_unit_monthly.sql first.

CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m15_business_unit(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m15_business_unit(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE use_gp BOOL DEFAULT p_metric_id IN ('gross_profit', 'gm_pct', 'run_rate_gm_pct', 'cc_gm_pct_revenue_only', 'unit_cost');
  DECLARE min_share FLOAT64;
  DECLARE stable_band FLOAT64;
  DECLARE max_grade STRING;

  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M15'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M15 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;
  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;

  SET (min_share, stable_band) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_share_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.stable_band_pct') AS FLOAT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H8' AND status = 'active');
  IF min_share IS NULL OR stable_band IS NULL THEN
    RAISE USING MESSAGE = 'H8 params missing in meta_hypothesis (min_share_pct, stable_band_pct)';
  END IF;
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M15');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M15';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at, parent_finding_id)
  WITH bu AS (       -- 1 row per business unit: the measure in the window and a year earlier
    SELECT business_unit,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, IF(use_gp, gross_profit_inr, net_sales_inr), 0)) AS cur,
      SUM(IF(month BETWEEN DATE_SUB(p_period_start, INTERVAL 12 MONTH) AND DATE_SUB(p_period_end, INTERVAL 12 MONTH),
             IF(use_gp, gross_profit_inr, net_sales_inr), 0)) AS cmp,
      COUNTIF(month BETWEEN DATE_SUB(p_period_start, INTERVAL 12 MONTH) AND DATE_SUB(p_period_end, INTERVAL 12 MONTH)) AS n_cmp_months
    FROM gold_scn1.gold_business_unit_monthly
    GROUP BY business_unit
  ),
  s AS (
    SELECT SUM(cur) - SUM(cmp) AS total_chg, SUM(cmp) AS total_cmp,
      SUM(IF(business_unit != 'US Generics', cur - cmp, 0)) AS other_chg,
      SUM(IF(business_unit != 'US Generics', cmp, 0)) AS other_cmp,
      SUM(IF(business_unit = 'US Generics', cur - cmp, 0)) AS us_chg,
      LOGICAL_AND(n_cmp_months > 0) AS has_cmp,
      ARRAY_AGG(STRUCT(business_unit, cur, cmp, cur - cmp AS change) ORDER BY business_unit) AS units
    FROM bu
  ),
  v AS (
    SELECT s.*,
      100 * SAFE_DIVIDE(other_chg, other_cmp) AS other_chg_pct,
      100 * SAFE_DIVIDE(other_chg, total_chg) AS other_share_pct,
      CASE WHEN NOT has_cmp OR other_cmp IS NULL OR other_cmp = 0 THEN 'inconclusive'
           WHEN SIGN(other_chg) = SIGN(total_chg) AND total_chg != 0
                AND 100 * SAFE_DIVIDE(other_chg, total_chg) >= min_share THEN 'supported'
           WHEN ABS(100 * SAFE_DIVIDE(other_chg, other_cmp)) <= stable_band
                OR SIGN(other_chg) = -SIGN(total_chg) THEN 'contradicted'
           ELSE 'inconclusive' END AS verdict
    FROM s
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H8', CAST(NULL AS STRING), 'M15', 'outside US generics', 'portfolio',
         IF(v.verdict = 'supported', v.other_chg, 0), IF(use_gp, 'INR gross profit', 'INR net sales'),
         100 * SAFE_DIVIDE(IF(v.verdict = 'supported', v.other_chg, 0), v.total_cmp),
         SAFE_DIVIDE(IF(v.verdict = 'supported', v.other_chg, 0), v.total_chg),
         v.verdict, engine_scn1.grade(v.verdict, max_grade), h.default_nature, h.expected_duration,
         CASE WHEN NOT v.has_cmp THEN 'No company data for the comparison window'
              WHEN v.verdict = 'contradicted' THEN 'The rest of the company did not drive the change; it sits inside US generics' END,
         TO_JSON(STRUCT('pct_of_company_comparison' AS pp_basis, IF(use_gp, 'gross_profit_inr', 'net_sales_inr') AS measure,
                        min_share AS min_share_pct, stable_band AS stable_band_pct, v.total_chg, v.us_chg, v.other_chg,
                        v.other_chg_pct, v.other_share_pct, v.units)),
         call_text, CURRENT_TIMESTAMP(), CAST(NULL AS STRING)
  FROM v
  LEFT JOIN meta_scn1.meta_hypothesis h ON h.hypothesis_id = 'H8' AND h.status = 'active';
END;

-- Registry: H8 becomes testable through M15 (portfolio only).
UPDATE meta_scn1.meta_hypothesis
SET data_available = TRUE,
    required_tables = ['gold_business_unit_monthly'],
    method_ids = ['M15'],
    params = JSON '{"min_share_pct": 10, "stable_band_pct": 2}',
    support_rule = "The rest of the company moves the same way as the company total and is at least 10% of the company-wide change",
    contradict_rule = "The rest of the company stays within plus or minus 2% of last year, or moves the other way"
WHERE hypothesis_id = 'H8';

INSERT INTO meta_scn1.meta_method
  (method_id, name, runtime, endpoint, input_tables, output_table, params, max_confidence, min_data_rule, slice, status, version, supported_scopes)
VALUES ('M15', 'Business unit split', 'bigquery_sql', 'engine_scn1.proc_m15_business_unit', ['gold_business_unit_monthly'],
        'gold_driver_findings', JSON '{}', 'A', 'company results by business unit for both windows', 'Core', 'live', 1, ['portfolio']);

-- After deploy: authorize proc_m15_business_unit on gold_scn1 (17 -> 18 routines).
-- Rollback: DROP PROCEDURE engine_scn1.proc_m15_business_unit; DELETE FROM meta_scn1.meta_method WHERE method_id = 'M15';
--           restore H8 (data_available FALSE, required_tables [], method_ids ['M2', 'M4'], params {},
--           support_rule 'Not testable: only US generics data is available', contradict_rule 'Not testable').
