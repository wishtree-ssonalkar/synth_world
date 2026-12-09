-- =====================================================================
-- Scenario 1 -- remove the four probe runs and the one feedback row
-- 3 Dec 2026. Run as prachee.shukla@wishtreetech.com.
--
-- These are smoke-test artefacts written while verifying migrations, not
-- real analysis runs. Backed up first to this folder:
--   findings_probe_backup.json   59 rows
--   feedback_backup.json          1 row
-- Re-insertable from those files if ever needed.
--
-- Run ids are listed explicitly rather than matched on '%probe%', so the
-- statement is auditable and cannot widen if someone later names a real
-- run with 'probe' in it.
--
-- Expected before : 5624 findings across 180 runs, 59 of them probe rows
-- Expected after  : 5565 findings across 176 runs, 0 probe rows
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. The probe findings
--
--   run-20261201-m2probe        6   M2 governance probe
--   run-20261201-valprobe       6   proc_metric_value probe
--   run-20261202-ppbasisprobe  24   pp_basis evidence-struct verification
--   run-20261203-guardprobe    23   supported_scopes / allowed_dimensions
--                                   guard verification, incl. the nine-case
--                                   refusal matrix
-- ---------------------------------------------------------------------

DELETE FROM gold_scn1.gold_driver_findings
WHERE run_id IN (
  'run-20261201-m2probe',
  'run-20261201-valprobe',
  'run-20261202-ppbasisprobe',
  'run-20261203-guardprobe'
);


-- ---------------------------------------------------------------------
-- 2. The single meta_feedback row
--
-- fb-63a3e650ef carried prior_adjustment -0.2 against H4. Confirmed on
-- 3 Dec that nothing consumes it: no routine in engine_scn1 references
-- meta_feedback or prior_adjustment, and no selection rule mentions
-- feedback or a prior. So removing it changes no verdict or grade.
--
-- meta_feedback is left empty, not dropped -- the agent holds
-- dataEditor on it and writes there.
-- ---------------------------------------------------------------------

DELETE FROM meta_scn1.meta_feedback
WHERE feedback_id = 'fb-63a3e650ef';
