-- =====================================================================
-- Scenario 1 -- the four changes from AI engineering's second reply
-- 3 Dec 2026. Run as prachee.shukla@wishtreetech.com.
--
--   1. engine_scn1.tvf_periods()          new, authorized on gold separately
--   2. 30 molecule aliases
--   3. Q07 gains a phrasing, embedding_text regenerated
--   4. M2 endpoint names the local methods service
--
-- Their fifth ask -- proc_record_not_tested gaining a scope_not_supported
-- reason and counting local_override -- is NOT here. It needs a sixth
-- parameter, and BigQuery has no default parameters and no routine
-- overloading, so every existing 5-arg call breaks the moment it deploys.
-- That one waits for a coordinated cutover window.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. tvf_periods()
--
-- Closes the oldest gap in the reference: the agent had no reachable
-- period source. The calendar lives in gold, which the agent cannot read,
-- tvf_entities() returns 87 entities and zero periods, and tvf_base takes
-- dates as input. AI engineering has been reading periods from their own
-- config/s1.yaml, transcribed by hand from the scenario brief.
--
-- Columns are exactly the shape they asked for.
--
-- ONE CORRECTION TO THEIR SPEC, worth stating because it reads as a
-- contradiction otherwise. Both of these are true and they are different
-- things:
--   * the analysis windows PRE / PY / FY are OCTOBER-SEPTEMBER 12-month
--     windows -- PRE 2023-10..2024-09, PY 2024-10..2025-09,
--     FY 2025-10..2026-09. Each one therefore spans two fiscal years.
--   * the FISCAL year starts in APRIL (FY27 Q1 = 2026-04..2026-06).
-- So the analysis windows are not fiscal years. Anyone computing "last
-- quarter" must use fiscal_year_start_month, not the window boundaries.
--
-- Everything is derived from the data rather than hardcoded, so the rows
-- stay correct as coverage grows.
-- ---------------------------------------------------------------------

CREATE OR REPLACE TABLE FUNCTION engine_scn1.tvf_periods()
OPTIONS(
  description = "The periods the engine can be asked about, derived live from gold_fct_margin. One row per analysis window (PRE, PY, FY), each an October-September 12-month window. data_from / data_to repeat on every row and give the coverage of the fact table, where data_to is the latest complete month. fiscal_year_start_month is 4 (April) and is NOT the window boundary -- an analysis window spans two fiscal years. Compute a fiscal quarter from fiscal_year_start_month, never from start_month."
)
AS (
  WITH coverage AS (
    SELECT MIN(month) AS data_from, MAX(month) AS data_to
    FROM gold_scn1.gold_fct_margin
  ),
  fiscal AS (
    SELECT EXTRACT(MONTH FROM MIN(month)) AS fiscal_year_start_month
    FROM gold_scn1.gold_fct_margin
    WHERE fiscal_quarter = 1
  ),
  windows AS (
    SELECT analysis_period AS period_id,
           MIN(month)      AS start_month,
           MAX(month)      AS end_month
    FROM gold_scn1.gold_fct_margin
    WHERE analysis_period IS NOT NULL
    GROUP BY analysis_period
  )
  SELECT w.period_id,
         w.start_month,
         w.end_month,
         c.data_from,
         c.data_to,
         f.fiscal_year_start_month
  FROM windows w
  CROSS JOIN coverage c
  CROSS JOIN fiscal f
);


-- ---------------------------------------------------------------------
-- 2. Molecule aliases
--
-- meta_entity_alias held 8 rows, all customer, so "Molecule L" did not
-- resolve to MOL-001 and the agent needed a clarifying turn. Display
-- names come from gold_dim_molecule: MOL-001 is "Molecule L", the other
-- 29 are "Synthamol-NN".
--
-- Guarded against re-running: the NOT EXISTS makes this idempotent.
-- ---------------------------------------------------------------------

INSERT INTO meta_scn1.meta_entity_alias
  (entity_type, entity_id, alias, note, added_by, added_at)
SELECT 'molecule',
       d.molecule_id,
       d.molecule_name,
       'Display name from gold_dim_molecule, added for question matching',
       'prachee.shukla@wishtreetech.com',
       CURRENT_TIMESTAMP()
FROM gold_scn1.gold_dim_molecule d
WHERE d.molecule_name IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM meta_scn1.meta_entity_alias a
    WHERE a.entity_type = 'molecule' AND a.entity_id = d.molecule_id
  );


-- ---------------------------------------------------------------------
-- 3. Q07 gains "are we losing share at this customer"
--
-- "Are we losing share at Wholesaler Gamma?" was reading as market_share,
-- which allowed_dimensions cannot split by customer, so the agent asked a
-- clarifying question every time. Q07 is "Why did this customer change?",
-- metric_id net_sales, scopes customer and channel -- the right landing
-- place.
--
-- HONEST LIMIT, to be stated in the answer: this is a net-sales driver
-- analysis, not a share number. "Their share of our sales" is computable;
-- "our share of their purchases" is NOT -- gold_customer_monthly holds our
-- units at a customer and no market total. A real share-of-wallet metric
-- needs a denominator we do not have.
--
-- The second statement regenerates embedding_text, because adding a
-- phrasing without it leaves the row stale by integrity check (k). No
-- vectors exist yet, so nothing needs re-embedding -- this is the right
-- moment to change a phrasing.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_question
SET example_phrasings = ARRAY_CONCAT(
      IFNULL(example_phrasings, []),
      ['are we losing share at this customer'])
WHERE question_id = 'Q07'
  AND NOT 'are we losing share at this customer' IN UNNEST(IFNULL(example_phrasings, []));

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
WHERE question_id = 'Q07';


-- ---------------------------------------------------------------------
-- 4. M2's endpoint names the local methods service
--
-- Replaces the placeholder https://<cloud-run-url>/m2-bridge with the
-- label AI engineering asked for. This DOCUMENTS the arrangement; it does
-- not fix it. M2 still has no service account: the only accounts that have
-- ever inserted into gold_driver_findings are two human ones (1,481 and 85
-- jobs), so its 386 rows went in under a developer's personal credentials.
-- Escalated to Platform separately.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_method
SET endpoint = 'local:sie-methods/m2-bridge (sie 0.1.0, AI engineering)'
WHERE method_id = 'M2';


-- ---------------------------------------------------------------------
-- AFTERWARDS -- not SQL, and not optional
--
-- tvf_periods() reads gold_scn1.gold_fct_margin, so it must be added to
-- gold's access list or the agent cannot call it and this whole change is
-- decorative. Done the same day with `bq update --source`:
--
--   before  17 access entries / 13 authorized routines
--   after   18 access entries / 14 authorized routines
--
-- check_gold_access.py was updated in the same commit: EXPECTED now holds
-- 14 names including tvf_periods, and it passes.
--
-- RESULTS
--   tvf_periods   3 rows, derived live:
--       PRE  2023-10-01..2024-09-01
--       PY   2024-10-01..2025-09-01
--       FY   2025-10-01..2026-09-01
--       data_from 2023-10-01 · data_to 2026-09-01 · fiscal start month 4
--   aliases       60 rows inserted, one per molecule. NOTE: there are 60
--                 molecules, not 30 -- an earlier count was read off a
--                 truncated listing. 60 distinct ids, 60 distinct names,
--                 no duplicates. meta_entity_alias now holds 68 rows.
--   Q07           phrasings 2 -> 3, embedding_text regenerated as
--                 "Why did this customer change? | why is this wholesaler
--                  down | what happened with this customer | are we losing
--                  share at this customer"
--   M2            endpoint set, status still local_override
-- ---------------------------------------------------------------------
