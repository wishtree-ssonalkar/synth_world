-- =====================================================================
-- Scenario 1 — registry rows requested by AI engineering, 3 Dec 2026
-- Applies their items 1, 2 and 4. Item 3 (molecule_customer scope) was
-- declined: the eight-argument call contract carries one p_scope_id, so
-- a molecule x customer cell has nowhere to put the second id. That is a
-- contract decision, not a registry row.
--
-- meta_scn1 DML only. No DDL. No procedure is created or replaced.
-- Run as prachee.shukla@wishtreetech.com (OWNER on meta_scn1).
-- =====================================================================


-- ---------------------------------------------------------------------
-- ITEM 1 — meta_selection_rule.params
--
-- The planner reads R2-R5 from params instead of from its own code.
-- Three rows, not four: R3 already carries {"min_controls":1} and is
-- left untouched.
--
-- Zero risk to the engine: no routine in engine_scn1 references
-- meta_selection_rule at all (verified 3 Dec 2026 against
-- INFORMATION_SCHEMA.ROUTINES). These rows are read only by the agent.
--
-- Key vocabulary introduced here, recorded so it does not drift:
--   families            ARRAY<STRING> of meta_hypothesis.family
--   scope_types         ARRAY<STRING> of the scope vocabulary
--   families_to_methods OBJECT family -> ARRAY<STRING> of method_id
-- Existing keys, for reference: min_controls (R3),
-- max_residual_share and max_rounds (R6).
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_selection_rule
SET params = JSON '{"families":["Exclusivity loss","Competition","Gross-to-net","Contracts"]}'
WHERE rule_id = 'R2';

UPDATE meta_scn1.meta_selection_rule
SET params = JSON '{"scope_types":["customer","channel"]}'
WHERE rule_id = 'R4';

UPDATE meta_scn1.meta_selection_rule
SET params = JSON '{"families_to_methods":{"Launches":["M8"],"Absorption":["M9"],"FX":["M9"]}}'
WHERE rule_id = 'R5';


-- ---------------------------------------------------------------------
-- ITEM 2 — mix children in meta_driver_tree
--
-- Nine rows: three components x three metrics, each under the existing
-- `mix` node, inheriting its sign (+1) and method (M2). Levels mirror
-- where `mix` already sits: level 1 under net_sales, level 2 under
-- gm_pct and gross_profit.
--
-- H1 and H2 are deliberately NOT re-pointed at mix_molecule. R6 already
-- credits a hypothesis that lists a parent when a child is contributed
-- ("or lists a child of it in meta_driver_tree"), so `mix` on H1/H2
-- continues to explain all three. Narrowing them would leave mix_pack
-- and mix_customer with no owning hypothesis and a permanent residual.
--
-- Condition on M2: write the three child rows INSTEAD OF the `mix` row,
-- never alongside it. R6's residual divides by the sum of |contribution|
-- across all components, so a parent plus its children double-counts.
-- ---------------------------------------------------------------------

INSERT INTO meta_scn1.meta_driver_tree
  (metric_id, component_id, component_name, parent_component_id, level, sign, method_id)
VALUES
  ('net_sales',    'mix_molecule', 'Mix by medicine',  'mix', 2, 1, 'M2'),
  ('net_sales',    'mix_pack',     'Mix by pack size', 'mix', 2, 1, 'M2'),
  ('net_sales',    'mix_customer', 'Mix by customer',  'mix', 2, 1, 'M2'),
  ('gm_pct',       'mix_molecule', 'Mix by medicine',  'mix', 3, 1, 'M2'),
  ('gm_pct',       'mix_pack',     'Mix by pack size', 'mix', 3, 1, 'M2'),
  ('gm_pct',       'mix_customer', 'Mix by customer',  'mix', 3, 1, 'M2'),
  ('gross_profit', 'mix_molecule', 'Mix by medicine',  'mix', 3, 1, 'M2'),
  ('gross_profit', 'mix_pack',     'Mix by pack size', 'mix', 3, 1, 'M2'),
  ('gross_profit', 'mix_customer', 'Mix by customer',  'mix', 3, 1, 'M2');


-- ---------------------------------------------------------------------
-- ITEM 4 — M2 callable as local_override
--
-- Two writes, because the status flip alone would contradict R9: R9's
-- condition says a hypothesis with no `live` method is recorded as
-- not_tested / grade D. A third status value has to appear in that
-- sentence or the registry says M2 is not callable.
--
-- The endpoint keeps its placeholder. AI engineering has not sent the
-- real methods-service URL yet; it is a one-line UPDATE when they do.
--
-- KNOWN DRIFT, deliberately left: engine_scn1.proc_record_not_tested
-- builds its live_methods guard with `WHERE m.status = 'live'` and so
-- will stop counting M2. The guard only RAISEs to block a wrongly
-- recorded grade D, so this loosens it rather than tightening it, and
-- no hypothesis is affected today: every hypothesis listing M2 also
-- lists a live method (H1 M2,M5 / H7 M9,M2 / H8 M2,M4). It must be
-- patched to IN ('live','local_override') before any hypothesis becomes
-- M2-only. That is a CREATE OR REPLACE PROCEDURE and is out of scope
-- for this registry-only migration.
-- ---------------------------------------------------------------------

UPDATE meta_scn1.meta_method
SET status = 'local_override'
WHERE method_id = 'M2';

UPDATE meta_scn1.meta_selection_rule
SET condition = 'No method in the hypothesis method_ids has status live or local_override in meta_method (amended 3 Dec 2026: a local_override method is callable on the AI methods service, not in BigQuery)'
WHERE rule_id = 'R9';
