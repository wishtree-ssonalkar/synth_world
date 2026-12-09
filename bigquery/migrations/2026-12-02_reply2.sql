-- Scenario 1 migration: reply-2 items, applied 2 Dec 2026 to agentic-sales-515705
-- Items 2, 3 (step 1), 4, 5 (in_scope + column), 7 and 15.
-- Item 15 (authorizing engine_scn1.tvf_entities on gold_scn1) is NOT SQL. It was applied with:
--   bq show --format=prettyjson gold_scn1 > ds.json
--   # append {"routine":{"projectId":"agentic-sales-515705","datasetId":"engine_scn1","routineId":"tvf_entities"}} to .access
--   bq update --source=ds.json gold_scn1
-- evidence.pp_basis in the 7 procedures was applied later the same day: see 2026-12-02_pp_basis/.
-- Still outstanding: fx_on_cost, mix children,
-- the supported_scopes guard inside each procedure, and the item-12 row deletes.

-- Batch 1: additive only (2 Dec 2026)
ALTER TABLE meta_scn1.meta_method
  ADD COLUMN IF NOT EXISTS supported_scopes ARRAY<STRING>;

INSERT INTO meta_scn1.meta_selection_rule
  (rule_id, rule_order, trigger, condition, action, method_ids, params, status)
SELECT
  'R10', 10, 'verdict_direction',
  'A supported hypothesis whose measured effect points the opposite way from the change under analysis',
  'Report it as an offset, not a driver: verdict and grade unchanged, finding row written as normal, and it does not count as explaining a component under R6',
  ARRAY<STRING>[], JSON '{}', 'active'
FROM UNNEST([1]) AS one
WHERE NOT EXISTS (SELECT 1 FROM meta_scn1.meta_selection_rule WHERE rule_id = 'R10');

-- Batch 2: registry content (2 Dec 2026)

-- Item 2 + item 4: R6 gains the direction test; the action no longer promises a component link
UPDATE meta_scn1.meta_selection_rule
SET condition = 'Unexplained share above max_residual_share: sum of |M2 contribution| of the components that no supported hypothesis explains, divided by sum of |M2 contribution| of all components. A component is explained when a supported hypothesis lists it in explains_components (or lists a child of it in meta_driver_tree) AND the hypothesis effect points the same way as the component (A2, corrected 2 Dec 2026)',
    action    = 'Start a new round on the largest M4 loss cells, and report which components remain unexplained alongside it'
WHERE rule_id = 'R6';

-- Item 3 step 1: H1 and H2 may explain mix
UPDATE meta_scn1.meta_hypothesis
SET explains_components = ARRAY_CONCAT(explains_components, ['mix'])
WHERE hypothesis_id IN ('H1', 'H2')
  AND NOT ('mix' IN UNNEST(explains_components));

-- Item 5: record the scope types each method is reviewed for.
-- molecule_customer is deliberately absent until the per-procedure review is done.
UPDATE meta_scn1.meta_method
SET supported_scopes = ['portfolio', 'molecule', 'customer', 'segment', 'channel']
WHERE method_id != 'M14';

-- Batch 3: in_scope gains molecule_customer (item 5, 2 Dec 2026)
CREATE OR REPLACE FUNCTION engine_scn1.in_scope(
  scope_type STRING, scope_id STRING,
  row_molecule_id STRING, row_customer_id STRING, row_segment STRING, row_channel STRING)
RETURNS BOOL
OPTIONS (description = 'TRUE when a row is inside the requested scope. NULL or portfolio = everything; an unknown scope type is an error, never the whole portfolio. molecule_customer pins both axes and takes scope_id as MOLECULE|CUSTOMER.')
AS (
  CASE
    WHEN scope_type IS NULL OR scope_type = 'portfolio' THEN TRUE
    WHEN scope_type = 'molecule' THEN IFNULL(row_molecule_id = scope_id, FALSE)
    WHEN scope_type = 'customer' THEN IFNULL(row_customer_id = scope_id, FALSE)
    WHEN scope_type = 'segment'  THEN IFNULL(row_segment     = scope_id, FALSE)
    WHEN scope_type = 'channel'  THEN IFNULL(row_channel     = scope_id, FALSE)
    WHEN scope_type = 'molecule_customer' THEN
      IF(ARRAY_LENGTH(SPLIT(scope_id, '|')) != 2,
         ERROR(CONCAT('scope_id for molecule_customer must be MOLECULE|CUSTOMER, got: ', IFNULL(scope_id, 'NULL'))),
         IFNULL(row_molecule_id = SPLIT(scope_id, '|')[OFFSET(0)]
            AND row_customer_id = SPLIT(scope_id, '|')[OFFSET(1)], FALSE))
    ELSE ERROR(CONCAT('Unsupported scope_type: ', scope_type, ' (use portfolio, molecule, customer, segment, channel or molecule_customer)'))
  END
);
