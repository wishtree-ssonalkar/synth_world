-- =====================================================================
-- Scenario 1 — TC06 fix: link H4 (contract resets) to Q08, 9 Dec 2026
--
-- DRAFT — NOT APPLIED. Needs approval from Prachee / analytics lead
-- (question-to-cause links are an analytics decision).
--
-- Why: the API test doc expects TC06 ("Why did the new-entrant molecules
-- decline?", Q08, segment: New entrant) to test H4 with proc_m7_contract.
-- The agent only tests causes linked to the question, and H4 was never
-- linked to Q08 (meta_hypothesis_question, unchanged since 30 Nov), so
-- run-20261207-5457b3 correctly skipped H4/M7. AI engineering confirmed.
-- Business reason: the chargeback rise from the W1/W2 contract resets
-- sits on the same six new-entrant molecules.
--
-- meta_scn1 DML only. One row. No DDL. No procedure is changed.
-- M7 already supports the segment scope (meta_method.supported_scopes).
-- Run as prachee.shukla@wishtreetech.com (OWNER on meta_scn1).
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. Pre-check: must return 0 rows (link not present yet)
-- ---------------------------------------------------------------------
SELECT hypothesis_id, question_id, role
FROM meta_scn1.meta_hypothesis_question
WHERE hypothesis_id = 'H4' AND question_id = 'Q08';


-- ---------------------------------------------------------------------
-- 2. Change (idempotent: inserts only if the link is missing).
--    role = 'primary' to match every other existing link.
-- ---------------------------------------------------------------------
INSERT INTO meta_scn1.meta_hypothesis_question (hypothesis_id, question_id, role)
SELECT 'H4', 'Q08', 'primary'
FROM (SELECT 1)
WHERE NOT EXISTS (
  SELECT 1 FROM meta_scn1.meta_hypothesis_question
  WHERE hypothesis_id = 'H4' AND question_id = 'Q08'
);


-- ---------------------------------------------------------------------
-- 3. Post-check: Q08 should now list H1, H12, H2, H4, H5, H6
--    and the table should have 65 rows (was 64).
-- ---------------------------------------------------------------------
SELECT question_id, STRING_AGG(hypothesis_id, ',' ORDER BY hypothesis_id) AS linked
FROM meta_scn1.meta_hypothesis_question
WHERE question_id = 'Q08'
GROUP BY question_id;

SELECT COUNT(*) AS row_count FROM meta_scn1.meta_hypothesis_question;


-- ---------------------------------------------------------------------
-- Rollback (only if needed)
-- ---------------------------------------------------------------------
-- DELETE FROM meta_scn1.meta_hypothesis_question
-- WHERE hypothesis_id = 'H4' AND question_id = 'Q08';
