CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m8_cohort(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE scope_label STRING DEFAULT IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio');
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m8_cohort(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_gap FLOAT64;
  DECLARE early_max INT64;
  DECLARE band FLOAT64;
  DECLARE nature STRING;
  DECLARE duration STRING;
  DECLARE max_grade STRING;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M8'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M8 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (min_gap, early_max, band, nature, duration) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_gap_pp')           AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.early_age_max_months') AS INT64),
                     CAST(JSON_VALUE(params, '$.no_pattern_band_pp')   AS FLOAT64),
                     default_nature, expected_duration
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H5' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M8');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M8';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH m AS (        -- the fact added up to 1 row per medicine x month
    SELECT month, molecule_id, ANY_VALUE(molecule_segment) AS molecule_segment,
           ANY_VALUE(therapeutic_class) AS therapeutic_class,
           SUM(net_sales_inr) AS ns, SUM(gross_profit_inr) AS gp
    FROM gold_scn1.gold_fct_margin
    GROUP BY month, molecule_id
  ),
  bench_class AS (   -- 1 row per month x class: Mature GM benchmark
    SELECT month, therapeutic_class, SAFE_DIVIDE(SUM(gp), SUM(ns)) AS gm
    FROM m WHERE molecule_segment = 'Mature' GROUP BY 1, 2
  ),
  bench_all AS (     -- 1 row per month: fallback when a class has no Mature medicine
    SELECT month, SAFE_DIVIDE(SUM(gp), SUM(ns)) AS gm
    FROM m WHERE molecule_segment = 'Mature' GROUP BY 1
  ),
  c AS (             -- 1 row per launch medicine x month
    SELECT m.month, m.molecule_id, m.ns AS net_sales_inr,
           DATE_DIFF(m.month, d.launch_date, MONTH) AS months_since_launch,
           100 * (SAFE_DIVIDE(m.gp, m.ns) - COALESCE(bc.gm, ba.gm)) AS gap_to_benchmark_pp
    FROM m
    JOIN gold_scn1.gold_dim_molecule d ON d.molecule_id = m.molecule_id
    LEFT JOIN bench_class bc ON bc.month = m.month AND bc.therapeutic_class = m.therapeutic_class
    LEFT JOIN bench_all ba   ON ba.month = m.month
    WHERE m.molecule_segment = 'Launch'
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, m.molecule_id, NULL, m.molecule_segment, NULL)
  ),
  pattern AS (       -- whole history: is the gap biggest when young and narrowing with age?
    SELECT
      SAFE_DIVIDE(SUM(IF(months_since_launch <= early_max, gap_to_benchmark_pp * net_sales_inr, NULL)),
                  SUM(IF(months_since_launch <= early_max AND gap_to_benchmark_pp IS NOT NULL, net_sales_inr, NULL))) AS early_gap_pp,
      SAFE_DIVIDE(SUM(IF(months_since_launch >  early_max, gap_to_benchmark_pp * net_sales_inr, NULL)),
                  SUM(IF(months_since_launch >  early_max AND gap_to_benchmark_pp IS NOT NULL, net_sales_inr, NULL))) AS later_gap_pp,
      COUNT(DISTINCT molecule_id) AS n_launches
    FROM c
  ),
  dil AS (           -- BR-32: dilution = (benchmark GM - launch GM) x launch net sales
    SELECT
      SUM(IF(month BETWEEN p_period_start AND p_period_end, -gap_to_benchmark_pp / 100 * net_sales_inr, NULL)) AS dil_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end,           -gap_to_benchmark_pp / 100 * net_sales_inr, NULL)) AS dil_cmp
    FROM c
  ),
  v AS (
    SELECT p.*, d.*,
      -(IFNULL(d.dil_cur, 0) - IFNULL(d.dil_cmp, 0)) AS effect_inr,
      CASE WHEN p.early_gap_pp <= -min_gap AND p.later_gap_pp > p.early_gap_pp THEN 'supported'
           WHEN p.early_gap_pp > 0 OR ABS(p.later_gap_pp - p.early_gap_pp) < band THEN 'contradicted'
           ELSE 'inconclusive' END AS h5_verdict
    FROM pattern p CROSS JOIN dil d
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H5', CAST(NULL AS STRING), 'M8', 'launch dilution', scope_label,
         effect_inr, 'INR gross profit',
         100 * SAFE_DIVIDE(effect_inr, base.ns_cmp_inr),
         SAFE_DIVIDE(effect_inr, base.gp_cur_inr - base.gp_cmp_inr),
         h5_verdict, engine_scn1.grade(h5_verdict, max_grade), nature, duration, CAST(NULL AS STRING),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, early_gap_pp, later_gap_pp, n_launches, dil_cmp AS dilution_inr_cmp, dil_cur AS dilution_inr_cur)),
         call_text, CURRENT_TIMESTAMP()
  FROM v;
END;