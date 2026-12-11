-- Scenario 1: proc_record_not_tested_with_scope, 10 Dec 2026
-- Adds reason 'scope_not_supported' (method doesn't work at the requested level)
-- with a 6th input p_scope_type. proc_record_not_tested (5 inputs) is unchanged.

CREATE OR REPLACE PROCEDURE `agentic-sales-515705`.engine_scn1.proc_record_not_tested_with_scope(
  p_run_id STRING, p_question_id STRING, p_metric_id STRING,
  p_hypothesis_id STRING, p_reason STRING, p_scope_type STRING)
BEGIN
  DECLARE call_text STRING DEFAULT FORMAT(
    'CALL engine_scn1.proc_record_not_tested_with_scope(%T, %T, %T, %T, %T, %T)',
    p_run_id, p_question_id, p_metric_id, p_hypothesis_id, p_reason, p_scope_type);
  DECLARE h STRUCT<family STRING, statement STRING, data_available BOOL,
                   method_ids ARRAY<STRING>, explains_components ARRAY<STRING>>;
  DECLARE callable_methods ARRAY<STRING>;
  DECLARE supporting_methods ARRAY<STRING>;
  DECLARE scope_types ARRAY<STRING> DEFAULT ['portfolio', 'molecule', 'customer', 'segment', 'channel'];

  IF p_run_id IS NULL OR TRIM(p_run_id) = '' THEN
    RAISE USING MESSAGE = 'p_run_id is required';
  END IF;
  IF p_question_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM meta_scn1.meta_question WHERE question_id = p_question_id) THEN
    RAISE USING MESSAGE = FORMAT('Unknown question: %s', p_question_id);
  END IF;
  IF p_scope_type IS NOT NULL AND p_scope_type NOT IN UNNEST(scope_types) THEN
    RAISE USING MESSAGE = FORMAT('Unknown scope type: %s (use %s)', p_scope_type, ARRAY_TO_STRING(scope_types, ', '));
  END IF;

  SET h = (SELECT AS STRUCT family, statement, data_available, method_ids, explains_components
           FROM meta_scn1.meta_hypothesis WHERE hypothesis_id = p_hypothesis_id AND status = 'active');
  IF h.statement IS NULL THEN
    RAISE USING MESSAGE = FORMAT('Unknown or inactive hypothesis: %s', IFNULL(p_hypothesis_id, 'NULL'));
  END IF;

  SET callable_methods = ARRAY(
    SELECT m.method_id FROM UNNEST(h.method_ids) AS id
    JOIN meta_scn1.meta_method m ON m.method_id = id
    WHERE m.status IN ('live', 'local_override') ORDER BY m.method_id);  -- R9: local_override (M2) is callable

  IF p_reason = 'no_data' THEN
    IF IFNULL(h.data_available, TRUE) THEN
      RAISE USING MESSAGE = FORMAT('%s has data_available = TRUE: test it instead (R8 applies only when FALSE)', p_hypothesis_id);
    END IF;

  ELSEIF p_reason = 'no_live_method' THEN
    IF ARRAY_LENGTH(callable_methods) > 0 THEN
      RAISE USING MESSAGE = FORMAT('%s has callable method(s) %s: run them instead (R9)', p_hypothesis_id, ARRAY_TO_STRING(callable_methods, ', '));
    END IF;

  ELSEIF p_reason = 'scope_not_supported' THEN
    IF p_scope_type IS NULL THEN
      RAISE USING MESSAGE = 'p_scope_type is required when p_reason = scope_not_supported';
    END IF;
    IF p_question_id IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM meta_scn1.meta_question
                       WHERE question_id = p_question_id
                         AND p_scope_type IN UNNEST(allowed_scope_types)) THEN
      RAISE USING MESSAGE = FORMAT('Question %s does not allow scope type %s', p_question_id, p_scope_type);
    END IF;
    IF NOT IFNULL(h.data_available, TRUE) THEN
      RAISE USING MESSAGE = FORMAT('%s has data_available = FALSE: record it as no_data (R8) instead', p_hypothesis_id);
    END IF;
    IF ARRAY_LENGTH(callable_methods) = 0 THEN
      RAISE USING MESSAGE = FORMAT('%s has no callable method: record it as no_live_method (R9) instead', p_hypothesis_id);
    END IF;
    SET supporting_methods = ARRAY(
      SELECT m.method_id FROM UNNEST(callable_methods) AS id
      JOIN meta_scn1.meta_method m ON m.method_id = id
      WHERE p_scope_type IN UNNEST(IFNULL(m.supported_scopes, [p_scope_type]))
      ORDER BY m.method_id);
    IF ARRAY_LENGTH(supporting_methods) > 0 THEN
      RAISE USING MESSAGE = FORMAT('%s method(s) %s support scope %s: run them instead',
                                   p_hypothesis_id, ARRAY_TO_STRING(supporting_methods, ', '), p_scope_type);
    END IF;

  ELSE
    RAISE USING MESSAGE = 'p_reason must be no_data (R8), no_live_method (R9) or scope_not_supported';
  END IF;

  DELETE FROM gold_scn1.gold_driver_findings
  WHERE run_id = p_run_id AND hypothesis_id = p_hypothesis_id AND verdict = 'not_tested';

  INSERT INTO gold_scn1.gold_driver_findings (
    finding_id, run_id, question_id, metric_id, period_scope, comparison, hypothesis_id, check_id, method_id,
    driver, scope, contribution_value, contribution_unit, contribution_pp, share_of_change,
    verdict, confidence_grade, structural_or_transient, expected_duration, caveats,
    evidence, evidence_query, created_at)
  SELECT GENERATE_UUID(), p_run_id, p_question_id, p_metric_id, CAST(NULL AS STRING), CAST(NULL AS STRING),
         p_hypothesis_id, CAST(NULL AS STRING), CAST(NULL AS STRING),
         LOWER(h.family), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS STRING), CAST(NULL AS FLOAT64), CAST(NULL AS FLOAT64),
         'not_tested', 'D', CAST(NULL AS STRING), CAST(NULL AS STRING),
         CASE p_reason
           WHEN 'no_data' THEN 'Not enough data to test this (R8): no conclusion either way'
           WHEN 'no_live_method' THEN FORMAT('No live method to test this yet (R9): needs %s', ARRAY_TO_STRING(h.method_ids, ', '))
           ELSE FORMAT('Method %s does not work at %s level (scope not supported): no conclusion either way',
                       ARRAY_TO_STRING(callable_methods, ', '), p_scope_type)
         END,
         TO_JSON(STRUCT(p_reason AS reason, p_scope_type AS scope_type, h.statement, h.data_available,
                        h.method_ids, callable_methods, h.explains_components)),
         call_text, CURRENT_TIMESTAMP();
END;

-- After deploy: authorize this routine on gold_scn1 (14 -> 15 routines).
-- Rollback: DROP PROCEDURE engine_scn1.proc_record_not_tested_with_scope;
