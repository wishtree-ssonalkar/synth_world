-- Scenario 1: M14 proc_m14_exit (H12 competitor exit or shortage), 10 Dec 2026
-- Events: a month where gold_market_monthly.n_competitors falls (exit) or where the molecule goes on
-- gold_shortage_monthly (shortage). Supported when list price per dose rises >= min_list_price_rise_pct
-- in the window_months after an event; contradicted when there is no event in scope or the price stays
-- within stable_band_pct. Needs 2026-12-10_gold_shortage_monthly.sql first.

CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_m14_exit(p_run_id STRING, p_question_id STRING, p_metric_id STRING, p_period_start DATE, p_period_end DATE, p_comparison STRING, p_scope_type STRING, p_scope_id STRING)
BEGIN
  DECLARE period_label STRING DEFAULT FORMAT('%t to %t vs %t to %t', p_period_start, p_period_end,
            DATE_SUB(p_period_start, INTERVAL 12 MONTH), DATE_SUB(p_period_end, INTERVAL 12 MONTH));
  DECLARE call_text STRING DEFAULT FORMAT('CALL engine_scn1.proc_m14_exit(%T, %T, %T, %T, %T, %T, %T, %T)',
            p_run_id, p_question_id, p_metric_id, p_period_start, p_period_end, p_comparison, p_scope_type, p_scope_id);
  DECLARE base STRUCT<ns_cur_usd FLOAT64, ns_cmp_usd FLOAT64, ns_cur_inr FLOAT64,
                      ns_cmp_inr FLOAT64, gp_cur_inr FLOAT64, gp_cmp_inr FLOAT64>;
  DECLARE min_rise FLOAT64;
  DECLARE stable_band FLOAT64;
  DECLARE win INT64;
  DECLARE max_grade STRING;

  IF (SELECT COUNT(*) FROM meta_scn1.meta_method
      WHERE method_id = 'M14'
        AND IFNULL(p_scope_type, 'portfolio') IN UNNEST(supported_scopes)) = 0 THEN
    RAISE USING MESSAGE = FORMAT(
      'M14 does not support scope_type %s (see meta_scn1.meta_method.supported_scopes)',
      IFNULL(p_scope_type, 'NULL'));
  END IF;
  IF p_comparison IS DISTINCT FROM 'YoY' THEN
    RAISE USING MESSAGE = 'Only YoY comparisons are allowed (BR-34, check C4)';
  END IF;

  SET base = (SELECT AS STRUCT * FROM engine_scn1.tvf_base(p_period_start, p_period_end, p_scope_type, p_scope_id));
  SET (min_rise, stable_band, win) = (
    SELECT AS STRUCT CAST(JSON_VALUE(params, '$.min_list_price_rise_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.stable_band_pct') AS FLOAT64),
                     CAST(JSON_VALUE(params, '$.window_months') AS INT64)
    FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = 'H12' AND status = 'active');
  IF min_rise IS NULL OR stable_band IS NULL OR win IS NULL THEN
    RAISE USING MESSAGE = 'H12 params missing in meta_hypothesis (min_list_price_rise_pct, stable_band_pct, window_months)';
  END IF;
  SET max_grade = (SELECT max_confidence FROM meta_scn1.meta_method WHERE method_id = 'M14');

  DELETE FROM gold_scn1.gold_driver_findings WHERE run_id = p_run_id AND method_id = 'M14';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  WITH mols AS (     -- molecules in scope
    SELECT molecule_id FROM gold_scn1.gold_dim_molecule d
    WHERE engine_scn1.in_scope(p_scope_type, p_scope_id, d.molecule_id, NULL, d.molecule_segment, NULL)
  ),
  exits AS (         -- 1 row per event: competitor count fell, or shortage started
    SELECT 'competitor_exit' AS event_type, molecule_id, month AS exit_month, prev_c - n_competitors AS competitors_lost
    FROM (SELECT k.molecule_id, k.month, k.n_competitors,
                 LAG(k.n_competitors) OVER (PARTITION BY k.molecule_id ORDER BY k.month) AS prev_c
          FROM gold_scn1.gold_market_monthly k JOIN mols USING (molecule_id))
    WHERE n_competitors < prev_c
      AND month BETWEEN DATE_SUB(p_period_start, INTERVAL win MONTH) AND p_period_end
    UNION ALL
    SELECT 'shortage', molecule_id, month, CAST(NULL AS INT64)
    FROM (SELECT g.molecule_id, g.month, g.on_shortage_list,
                 LAG(g.on_shortage_list) OVER (PARTITION BY g.molecule_id ORDER BY g.month) AS prev_s
          FROM gold_scn1.gold_shortage_monthly g JOIN mols USING (molecule_id))
    WHERE on_shortage_list AND NOT IFNULL(prev_s, FALSE)
      AND month BETWEEN DATE_SUB(p_period_start, INTERVAL win MONTH) AND p_period_end
  ),
  price AS (         -- list price per dose by molecule x month
    SELECT f.month, f.molecule_id, SUM(f.gross_sales_usd) AS gross_usd, SUM(f.doses) AS doses
    FROM gold_scn1.gold_fct_margin f JOIN mols USING (molecule_id)
    GROUP BY f.month, f.molecule_id
  ),
  ev AS (            -- verdict per exit: list price in the window after vs the window before
    SELECT e.event_type, e.molecule_id, e.exit_month, e.competitors_lost,
      SAFE_DIVIDE(SUM(IF(p.month BETWEEN DATE_SUB(e.exit_month, INTERVAL win MONTH) AND DATE_SUB(e.exit_month, INTERVAL 1 MONTH), p.gross_usd, 0)),
                  SUM(IF(p.month BETWEEN DATE_SUB(e.exit_month, INTERVAL win MONTH) AND DATE_SUB(e.exit_month, INTERVAL 1 MONTH), p.doses, 0))) AS price_pre,
      SAFE_DIVIDE(SUM(IF(p.month BETWEEN DATE_ADD(e.exit_month, INTERVAL 1 MONTH) AND DATE_ADD(e.exit_month, INTERVAL win MONTH), p.gross_usd, 0)),
                  SUM(IF(p.month BETWEEN DATE_ADD(e.exit_month, INTERVAL 1 MONTH) AND DATE_ADD(e.exit_month, INTERVAL win MONTH), p.doses, 0))) AS price_post,
      SUM(IF(p.month BETWEEN DATE_ADD(e.exit_month, INTERVAL 1 MONTH) AND DATE_ADD(e.exit_month, INTERVAL win MONTH), p.doses, 0)) AS doses_post
    FROM exits e LEFT JOIN price p USING (molecule_id)
    GROUP BY e.event_type, e.molecule_id, e.exit_month, e.competitors_lost
  ),
  evv AS (
    SELECT *,
      100 * (SAFE_DIVIDE(price_post, price_pre) - 1) AS list_price_chg_pct,
      CASE WHEN price_pre IS NULL OR price_post IS NULL THEN 'inconclusive'
           WHEN 100 * (SAFE_DIVIDE(price_post, price_pre) - 1) >= min_rise THEN 'supported'
           WHEN ABS(100 * (SAFE_DIVIDE(price_post, price_pre) - 1)) <= stable_band THEN 'contradicted'
           ELSE 'inconclusive' END AS exit_verdict,
      (price_post - price_pre) * doses_post AS relief_usd
    FROM ev
  ),
  s AS (
    SELECT COUNTIF(event_type = 'competitor_exit') AS n_exits,
           COUNTIF(event_type = 'shortage') AS n_shortages,
           COUNTIF(exit_verdict = 'supported') AS n_supported,
           COUNTIF(exit_verdict = 'inconclusive') AS n_inconclusive,
           IFNULL(SUM(IF(exit_verdict = 'supported', relief_usd, 0)), 0) AS effect_usd,
           ARRAY_AGG(STRUCT(event_type, molecule_id, exit_month AS event_month, competitors_lost, price_pre, price_post, list_price_chg_pct, exit_verdict AS verdict)
                     IGNORE NULLS ORDER BY molecule_id, exit_month) AS events
    FROM evv
  ),
  v AS (
    SELECT s.*,
      CASE WHEN n_supported > 0 THEN 'supported'
           WHEN n_inconclusive > 0 THEN 'inconclusive'
           ELSE 'contradicted' END AS verdict
    FROM s
  )
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, period_label, p_comparison,
         'H12', CAST(NULL AS STRING), 'M14',
         'supply',
         IFNULL(CONCAT(p_scope_type, ': ', p_scope_id), 'portfolio'),
         v.effect_usd, 'USD gross sales',
         100 * SAFE_DIVIDE(v.effect_usd, base.ns_cmp_usd),
         SAFE_DIVIDE(v.effect_usd, base.ns_cur_usd - base.ns_cmp_usd),
         v.verdict, engine_scn1.grade(v.verdict, max_grade),
         h.default_nature, h.expected_duration,
         IF(v.n_exits + v.n_shortages = 0, 'No competitor exit or drug shortage in scope', NULL),
         TO_JSON(STRUCT(win AS window_months, min_rise AS min_list_price_rise_pct, stable_band AS stable_band_pct,
                        v.n_exits, v.n_shortages, v.n_supported, v.n_inconclusive, v.events)),
         call_text, CURRENT_TIMESTAMP()
  FROM v
  LEFT JOIN meta_scn1.meta_hypothesis h
    ON h.hypothesis_id = 'H12' AND h.status = 'active';
END;

-- Registry: H12 becomes testable (exits and shortages); M14 goes live.
UPDATE meta_scn1.meta_hypothesis
SET data_available = TRUE,
    required_tables = ['gold_market_monthly', 'gold_shortage_monthly', 'gold_fct_margin'],
    params = JSON '{"min_list_price_rise_pct": 3, "stable_band_pct": 1, "window_months": 3}',
    support_rule = 'Competitor count falls or the molecule goes on the shortage list, and list price per dose rises at least 3% in the 3 months after',
    contradict_rule = 'No competitor exit or shortage in scope, or list price within plus or minus 1% after the event',
    default_nature = 'Transient',
    expected_duration = 'Until competitors return or supply recovers'
WHERE hypothesis_id = 'H12';

UPDATE meta_scn1.meta_method
SET runtime = 'bigquery_sql', endpoint = 'engine_scn1.proc_m14_exit',
    input_tables = ['gold_market_monthly', 'gold_shortage_monthly', 'gold_fct_margin', 'gold_dim_molecule'],
    output_table = 'gold_driver_findings', max_confidence = 'B',
    min_data_rule = 'competitor counts, shortage list and list price around the event',
    status = 'live', supported_scopes = ['portfolio', 'molecule', 'segment']
WHERE method_id = 'M14';

-- After deploy: authorize proc_m14_exit on gold_scn1 (16 -> 17 routines).
-- Rollback: DROP PROCEDURE engine_scn1.proc_m14_exit; then restore the H12 and M14 rows
--           (H12: data_available FALSE, required_tables [], params {}, rules 'Not testable...';
--            M14: runtime 'none', endpoint NULL, input_tables [], output_table NULL, max_confidence 'D', status 'planned', supported_scopes []).
