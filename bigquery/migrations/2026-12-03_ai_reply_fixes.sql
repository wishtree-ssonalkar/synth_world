-- =====================================================================
-- Scenario 1 -- the four fixes AI engineering asked for, 3 Dec 2026
-- Run as prachee.shukla@wishtreetech.com.
--
-- Registry DML only in this file. The fourth change replaces
-- engine_scn1.proc_metric_value and lives in
-- 2026-12-03_supported_scopes_guard/proc_metric_value.sql (redeployed).
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. R6 -- parent credit
--
-- The live text credited a hypothesis that "lists it ... or lists a child
-- of it". M2 contributes mix_molecule, mix_pack and mix_customer, while H1
-- and H2 list `mix` -- the PARENT. The clause credits a child, not a
-- parent, so neither hypothesis explained any of the three and the margin
-- runs showed 48% unexplained.
--
-- Data engineering read this clause backwards on 3 Dec and advised leaving
-- H1/H2 on `mix` for exactly the reason the text does not support. AI
-- engineering caught it. Rewording is better than re-pointing H1/H2 at
-- mix_molecule, because one `mix` claim then covers all three children and
-- mix_pack / mix_customer keep an owning hypothesis.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_selection_rule
SET condition = 'Unexplained share above max_residual_share: sum of |M2 contribution| of the components that no supported hypothesis explains, divided by sum of |M2 contribution| of all components. A component is explained when a supported hypothesis lists it in explains_components (or lists a parent of it, or a child of it, in meta_driver_tree) AND the hypothesis effect points the same way as the component (A2, corrected 2 Dec 2026; parent credit added 3 Dec 2026)'
WHERE rule_id = 'R6';


-- ---------------------------------------------------------------------
-- 2. R3 -- the families list that was skipped
--
-- AI engineering asked for families AND min_controls on R3. min_controls
-- was already live, which was mistaken for the whole row being done, so
-- the families half was never added and R3 stayed on their code fallback.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_selection_rule
SET params = JSON '{"families":["Competition","Exclusivity loss"],"min_controls":1}'
WHERE rule_id = 'R3';


-- ---------------------------------------------------------------------
-- 3. supported_scopes -- stop overstating M5, M8 and M9
--
-- Every method claimed all five scope types. The guard deployed earlier
-- today can only refuse what the registry does not claim, so it never
-- fired for these three and they returned empty or portfolio-wide results
-- instead. Visible in TC05: M9's portfolio-wide under-absorption (H6) was
-- offered as a cause of one molecule's decline.
--
-- The honest sets come from each procedure's own in_scope arguments:
--   proc_m5_entry_event  in_scope(.., molecule_id, NULL, molecule_segment, NULL)
--   proc_m8_cohort       in_scope(.., m.molecule_id, NULL, m.molecule_segment, NULL)
-- A NULL customer axis makes `customer` and `channel` unsatisfiable, so
-- both methods honestly support portfolio, molecule and segment only.
--
--   proc_m9_cost_fx      reads gold_plant_monthly with NO scope filter at
--                        all (GROUP BY line_id, no in_scope) and labels its
--                        own findings scope = 'portfolio' / 'line: SITE/LINE'
--                        whatever was requested -- 92 H6 and 92 H7 rows at
--                        'portfolio' today. So: portfolio only.
--
-- NOTE for the planner: this makes the guard a backstop, not the path.
-- Filter on supported_scopes before calling, and route a scope no method
-- supports through R9 / proc_record_not_tested for a graded D. A call that
-- reaches the guard fails the job instead.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_method
SET supported_scopes = ['portfolio','molecule','segment']
WHERE method_id IN ('M5','M8');

UPDATE meta_scn1.meta_method
SET supported_scopes = ['portfolio']
WHERE method_id = 'M9';
