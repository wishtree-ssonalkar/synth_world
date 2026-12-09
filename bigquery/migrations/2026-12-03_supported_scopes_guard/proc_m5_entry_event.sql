CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m5_entry_event(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE cmp_start DATE DEFAULT DATE_SUB(p_period_start, INTERVAL 12 MONTH);
  DECLARE cmp_end   DATE DEFAULT DATE_SUB(p_period_end,   INTERVAL 12 MONTH);
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m5_entry_event(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE h1_units FLOAT64;
  DECLARE h1_price FLOAT64;
  DECLARE no_step FLOAT64;
  DECLARE h2_drop FLOAT64;
  DECLARE h2_gap FLOAT64;
  DECLARE h2_pretrend FLOAT64;
  DECLARE win INT64;
  DECLARE max_grade STRING;
  -- supported_scopes guard (3 Dec 2026). The registry decides which scope
  -- types this method answers. Added because a molecule_customer scope
  -- reached in_scope with a NULL customer in the market and cohort panels,
  -- filtering every row out and returning an empty result instead of a
  -- refusal. Fails closed: a missing meta_method row also raises.
  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M5'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M5 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;


  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;
  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));

  SET (h1_units, h1_price, no_step) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_units_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.min_price_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.no_step_band_pct')   AS FLOAT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H1' AND status = 'active');
  SET (h2_drop, h2_gap, h2_pretrend, win) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_price_drop_pct')     AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.min_gap_vs_control_pp')  AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.max_pre_trend_drop_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.window_months')          AS INT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H2' AND status = 'active');
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M5');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M5';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH ours AS (     -- the fact added up to the market grain FIRST: 1 row per month x molecule
    SELECT month, molecule_id, SUM(net_sales_usd) AS net_usd, SUM(doses) AS doses, SUM(units) AS units
    FROM gold_scn1.gold_fct_margin
    GROUP BY month, molecule_id
  ),
  panel AS (         -- 1 row per month x molecule, every medicine (controls are never scope-filtered)
    SELECT k.month, k.molecule_id, k.months_since_entry,
           d.molecule_segment, d.first_entry_month, d.is_control,
           o.net_usd, o.doses, o.units
    FROM gold_scn1.gold_market_monthly k
    JOIN gold_scn1.gold_dim_molecule d USING (molecule_id)
    LEFT JOIN ours o USING (month, molecule_id)
  ),
  treated AS (       -- 1 row per medicine in scope that had an entry near the period
    SELECT
      molecule_id,
      ANY_VALUE(molecule_segment)  AS molecule_segment,
      ANY_VALUE(first_entry_month) AS entry_month,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN -12 AND -7, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN -12 AND -7, doses, 0)))   AS price_pre_early,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN -6 AND -1, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN -6 AND -1, doses, 0)))    AS price_pre,
      SAFE_DIVIDE(SUM(IF(months_since_entry BETWEEN 1 AND win, net_usd, 0)),
                  SUM(IF(months_since_entry BETWEEN 1 AND win, doses, 0)))    AS price_post,
      AVG(IF(months_since_entry BETWEEN -6 AND -1, units, NULL))              AS units_pre,
      AVG(IF(months_since_entry BETWEEN 1 AND win, units, NULL))              AS units_post,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, net_usd, 0))      AS net_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end, net_usd, 0))                AS net_cmp,
      SUM(IF(month BETWEEN p_period_start AND p_period_end, doses, 0))        AS doses_cur,
      SUM(IF(month BETWEEN cmp_start AND cmp_end, doses, 0))                  AS doses_cmp
    FROM panel
    WHERE molecule_segment IN ('Exclusivity loss', 'New entrant')
      AND first_entry_month BETWEEN DATE_SUB(cmp_start, INTERVAL 6 MONTH) AND p_period_end
      AND engine_scn1.in_scope(p_scope_type, p_scope_id, molecule_id, NULL, molecule_segment, NULL)
    GROUP BY molecule_id
  ),
  ctrl_each AS (     -- 1 row per treated x control medicine: the control's own price change, same calendar months
    SELECT t.molecule_id, c.molecule_id AS control_id,
      SAFE_DIVIDE(
        SUM(IF(c.month BETWEEN DATE_ADD(t.entry_month, INTERVAL 1 MONTH)
                           AND DATE_ADD(t.entry_month, INTERVAL win MONTH), c.net_usd, 0)),
        SUM(IF(c.month BETWEEN DATE_ADD(t.entry_month, INTERVAL 1 MONTH)
                           AND DATE_ADD(t.entry_month, INTERVAL win MONTH), c.doses, 0))) AS price_post,
      SAFE_DIVIDE(
        SUM(IF(c.month BETWEEN DATE_SUB(t.entry_month, INTERVAL 6 MONTH)
                           AND DATE_SUB(t.entry_month, INTERVAL 1 MONTH), c.net_usd, 0)),
        SUM(IF(c.month BETWEEN DATE_SUB(t.entry_month, INTERVAL 6 MONTH)
                           AND DATE_SUB(t.entry_month, INTERVAL 1 MONTH), c.doses, 0))) AS price_pre
    FROM treated t
    CROSS JOIN panel c
    WHERE c.is_control
    GROUP BY t.molecule_id, c.molecule_id
  ),
  ctrl AS (          -- 1 row per treated medicine
    SELECT molecule_id,
           100 * AVG(SAFE_DIVIDE(price_post, price_pre) - 1) AS control_price_chg_pct,
           COUNT(*) AS n_controls
    FROM ctrl_each GROUP BY molecule_id
  ),
  f AS (
    SELECT t.*, c.control_price_chg_pct, IFNULL(c.n_controls, 0) AS n_controls,
      IF(t.molecule_segment = 'Exclusivity loss', 'H1', 'H2')                    AS hypothesis_id,
      100 * (SAFE_DIVIDE(t.price_post, t.price_pre) - 1)                          AS price_step_pct,
      100 * (SAFE_DIVIDE(t.price_pre, t.price_pre_early) - 1)                     AS pre_trend_pct,
      100 * (SAFE_DIVIDE(t.units_post, t.units_pre) - 1)                          AS units_step_pct,
      t.net_cur - t.net_cmp                                                       AS net_change_usd,
      (SAFE_DIVIDE(t.net_cur, t.doses_cur) - SAFE_DIVIDE(t.net_cmp, t.doses_cmp)) * t.doses_cur AS price_effect_usd
    FROM treated t LEFT JOIN ctrl c USING (molecule_id)
  ),
  v AS (
    SELECT *,
      IF(hypothesis_id = 'H1', net_change_usd, price_effect_usd) AS effect_usd,
      CASE
        WHEN price_step_pct IS NULL THEN 'inconclusive'                   -- not enough months after entry
        WHEN hypothesis_id = 'H1' THEN
          CASE WHEN units_step_pct <= -h1_units AND price_step_pct <= -h1_price THEN 'supported'
               WHEN units_step_pct >  -no_step  AND price_step_pct >  -no_step  THEN 'contradicted'
               ELSE 'inconclusive' END
        WHEN pre_trend_pct <= -h2_pretrend THEN 'contradicted'            -- decline began before entry
        WHEN n_controls > 0 AND price_step_pct - control_price_chg_pct > -1 THEN 'contradicted'  -- controls fell as much
        WHEN price_step_pct <= -h2_drop AND n_controls > 0
             AND price_step_pct - control_price_chg_pct <= -h2_gap THEN 'supported'
        ELSE 'inconclusive'
      END AS verdict
    FROM f
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         v.hypothesis_id, CAST(NULL AS STRING), 'M5',
         IF(v.hypothesis_id = 'H1', 'exclusivity loss', 'competitor entry'),
         CONCAT('molecule: ', v.molecule_id),
         v.effect_usd, 'USD net sales',
         100 * SAFE_DIVIDE(v.effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(v.effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         v.verdict, engine_scn1.grade(v.verdict, max_grade),
         h.default_nature, h.expected_duration,
         IF(v.hypothesis_id = 'H2' AND v.n_controls = 0, 'No control molecules: timing test only', NULL),
         TO_JSON(STRUCT('pct_of_comparison_net_sales' AS pp_basis, v.entry_month, v.price_pre_early, v.price_pre, v.price_post, v.price_step_pct,
                        v.pre_trend_pct, v.units_step_pct, v.control_price_chg_pct, v.n_controls)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  LEFT JOIN meta_scn1.meta_hypothesis h
    ON h.hypothesis_id = v.hypothesis_id AND h.status = 'active';
END;