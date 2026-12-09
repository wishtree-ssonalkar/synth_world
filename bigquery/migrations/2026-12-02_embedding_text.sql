-- Scenario 1 migration: meta_question.embedding_text, applied 2 Dec 2026 to agentic-sales-515705
--
-- Decision D2 (1 Dec) added four columns to meta_scn1.meta_question:
--   embedding_text, embedding, embedding_model, embedded_at
-- All four were NULL/empty on all 17 rows. This migration fills ONE of them.
--
-- Division of labour, for the record:
--   Data engineering owns embedding_text (registry content, built from columns we
--   already own), the write grant for the pipeline account, and integrity check (k).
--   AI engineering owns the model choice and region, the embedding call, and the
--   matcher (threshold, top-k, tie-breaks, no-match fallback).
--
-- This statement deliberately does NOT touch embedding, embedding_model or
-- embedded_at. Leaving them NULL is what lets check (k) tell "never embedded"
-- apart from "embedded, then the text drifted".
--
-- Ordering note: embedding_text had to be filled BEFORE anything was embedded.
-- Filling it afterwards would have made every row instantly stale by our own check.
-- Nothing was embedded on 2 Dec, so the window was open.
--
-- Deterministic and safe to re-run: identical input gives identical text, and no
-- vector column is written, so a re-run cannot invalidate a vector.

UPDATE meta_scn1.meta_question q
SET embedding_text = (
  SELECT ARRAY_TO_STRING(ARRAY_AGG(s.txt ORDER BY s.pos), ' | ')
  FROM (
    SELECT MIN(off) AS pos, MIN(TRIM(t)) AS txt
    FROM UNNEST(ARRAY_CONCAT([q.question_text], IFNULL(q.example_phrasings, []))) AS t
         WITH OFFSET off
    WHERE t IS NOT NULL AND TRIM(t) != ''
    GROUP BY LOWER(TRIM(t))
  ) s
)
WHERE TRUE;
-- Number of affected rows: 17

-- Verification run after the write; all four assertions passed:
--   17/17  embedding_text populated and non-blank
--   17/17  begin with their own question_text (primary signal is never buried)
--   17/17  contain every one of their example_phrasings
--    0/17  have embedding, embedding_model or embedded_at set (pipeline untouched)
--   length 65-194 chars; 59 parts total = 17 question texts + all 42 phrasings,
--   so the case-insensitive dedupe removed nothing.
