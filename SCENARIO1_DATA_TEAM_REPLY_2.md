# Reply from data engineering: M2, rule R6 and the demo items

**From:** Data engineering
**To:** AI engineering (Scenario 1 AI layer)
**Date:** 2 Dec 2026
**Re:** your letter of 2 Dec 2026 on the M2 build and rule R6

Thank you, and congratulations on M2. We have read your component table against what is in `gold_driver_findings`, and the bridge reconciles: run `run-20261202-89af39` gives mix −3.655, list price −2.528, GTN −0.624, one-offs −0.309, volume +0.007, FX +0.469, unit cost +0.685, residual 0.0. FX matches M9's `fx_gap_pp` of 0.480.

**What is deployed.** Items 2, 4, 7 and 15, step 1 of item 3, and the `in_scope` half of item 5 are **live in `agentic-sales-515705` and tested**, as of today. Everything else is dated below. We checked every item against the project before answering, and that check changed three of our answers — see items 1b, 3 and 15. We would rather send you a correct reply than a tidy one.

**Owners and dates:**
- **Live today:** items 2, 4, 7, 15, item 3 step 1, `in_scope` for item 5, `meta_question.embedding_text` (item 16), and `evidence.pp_basis` in all seven procedures (item 1).
- **Fri 4 Dec 2026:** item 1c and the per-procedure review behind item 5. (Item 1's `pp_basis` went in today, ahead of date.)
- **Fri 11 Dec 2026:** items 1b, 3 step 2, 10, 12 and integrity check (k) for stale vectors. Grants follow account creation.
- **Business, urgent:** H1's price threshold. Item 3 explains why it is now a demo blocker rather than a known gap.
- We have added **item 14**, which affects your scoring harness. Please read it before you build the harness.
- We have also added **item 16**, which draws the ownership line on embeddings and clears the one piece that was blocking your question matcher.

---

## A. Needed for the demo

### 1. M2 output format; setting M2 live

**The row format is accepted as specified.** One `measured` row per component plus a `residual` row, `hypothesis_id` and `parent_finding_id` NULL, `share_of_change` as effect ÷ total change. It matches `gold_driver_findings` and needs no schema change. The eight rows we read today are exactly this shape.

**1a. `contribution_pp` as exact GM points for margin questions: yes, that is what we expect.** This was always the intent — the handoff and the test-scenario doc both say exact margin points come only from M2. Rule 7 describes what our *SQL procedures* produce; it was never meant to constrain M2.

**One addition we would like.** M2's `contribution_pp` and the procedures' `contribution_pp` are on different bases, and both land in the same `drivers[]` array in your API response. Nothing today stops a future change from adding them together. Please carry the basis on the row:

| Source | `evidence.pp_basis` |
|---|---|
| M2 | `exact_gm_points` |
| M1, M3, M4, M5, M7, M8, M9 | `pct_of_comparison_net_sales` |

**Status: our half is live.** All seven procedures now write `'pct_of_comparison_net_sales' AS pp_basis` as the first key of every `evidence` struct -- 13 structs across `proc_m1_reconcile` (2), `proc_m3_gtn` (3), `proc_m4_pareto` (1), `proc_m5_entry_event` (1), `proc_m7_contract` (2), `proc_m8_cohort` (1) and `proc_m9_cost_fx` (3). A probe run across M3, M4 and M9 wrote 24 findings and all 24 carry the field, with every pre-existing evidence key intact.

We redeployed with `CREATE OR REPLACE`, not drop-and-create, and confirmed afterwards that gold's access list still holds all 13 authorized routines and all 17 access entries -- replacing a routine in place keeps its authorization. That was the one thing worth checking, given item 15.

**Your half is still open:** M2 needs to write `exact_gm_points`. Until it does, the asymmetry is the live state, and nothing stops the two bases being added together.

**A correction to our own D3 answer, which you should know about before you freeze the component names.** On 1 Dec we told you M2's component names must match the **level-1** `meta_driver_tree.component_id` values, and we listed `volume, list_price, gtn, mix, unit_cost, one_off_provisions, fx`. That is not what is in the table. Level 1 for `gm_pct` and `gross_profit` is:

| level | components |
|---|---|
| 1 | `net_sales`, `unit_cost`, `one_off_provisions`, `fx_on_cost` |
| 2 (under `net_sales`) | `volume`, `list_price`, `gtn`, `mix`, `fx` |

So your seven components straddle two levels, and the tree's level-1 `fx_on_cost` is not the same thing as your `fx`. **Your names are right and the tree is right; our D3 wording was wrong.** No change is needed from you. We will correct the rule to say "a component id that exists in `meta_driver_tree` for the metric", which is what the integrity check actually enforces.

**1b. Cost FX inside `unit_cost`: accepted — and `fx_on_cost` already exists, which changes our answer.**

We were going to offer to add an `fx_on_cost` row. It is already there: level 1 for both `gm_pct` and `gross_profit`, `method_id = M9`, and **H7 already lists `fx, fx_on_cost` in `explains_components`**. So the registry has been promising a cost-FX number since 30 Nov that nothing has ever produced.

To be clear about why your figure is nonetheless right: A5 renamed the constant-currency metric `cc_gm_pct_revenue_only`, so M9's `fx_gap_pp` measures **revenue FX only**, and so does your M2 `fx`. The two agreeing at 0.469 against 0.480 is like-for-like.

The real position is therefore worse than either of us wrote: **cost FX is claimed by a hypothesis, has a component id, and is measured nowhere.** That is our gap, not yours.

- **Accepted for the demo:** cost FX stays inside `unit_cost`, and no answer describes a cost figure as currency-adjusted.
- **By 11 Dec:** either M9 emits `fx_on_cost`, or we remove it from H7 and from the tree. We will not leave a component id that nothing fills — that is exactly the kind of thing R6 then counts as unexplained forever.

**1c. Setting M2 `live`: yes, on a real endpoint — and this is now more urgent than you put it.**

`meta_method` has M2 as `planned` with endpoint `https://<cloud-run-url>/m2-bridge`, a literal placeholder. Meanwhile `gold_driver_findings` already holds **174 rows with `method_id = 'M2'`**, plus five `run-20261202-…-r2` second rounds from today.

That means the governed table contains findings from a method the registry says does not exist and cannot be called. Everything an auditor would use to trace those numbers — `meta_method.endpoint`, `status`, `evidence_query` — points nowhere. It is working today only because the runs are yours and recent.

We are not asking you to stop; the rounds are useful and the numbers are right. We are asking for one of these by **4 Dec**:

- send us the Cloud Run URL and we set `status = 'live'` with the real endpoint the same day (depends on the Cloud Run API, item 13); or
- we add M2 as `status = 'local_override'` with the endpoint naming your service and build, so the registry at least describes what produced the rows.

What we will not do is set `live` against a placeholder.

### 2. Residual rule: your correction is right, and it is the cause of item 3

Agreed. A component is **explained** when a `supported` hypothesis lists it in `explains_components` (or lists a child of it in `meta_driver_tree`) **and the hypothesis's effect points the same way as the component**. Same direction as the *component*, not as the overall change. The FX case settles it: FX helped margin while margin fell, and H7 says exactly that.

**Status: live.** R6's `condition` now carries the direction test, and §2.8 of the registries doc matches it. The old text had no direction test at all, so this is an addition, not a rewording.

Please note what this means, because it is the key to item 3: **the direction test is not a tidy-up, it changes which components count as explained.** Read on.

### 3. `mix`: your conclusion is right, but the cause is not the one in your letter

We checked before answering, and the registry does not say what either of us thought.

**`mix` is already claimed — by H5.** `meta_hypothesis` has H5 as `unit_cost, launch_cost_premium, mix`. So "no hypothesis lists `mix` today" is not literally true.

**Your 48% is still correct, and here is why.** H5 is supported but its effect this year is positive, while `mix` is −3.655. Under the direction rule in item 2 — which you have already implemented — H5 stops explaining `mix`, and `mix` falls out as unexplained. **Adopting item 2 is what orphaned it.** The two items are one problem.

**And adding `mix` to H1 will not fix it.** We checked every H1 finding in the table: **H1 is `inconclusive`, grade C, in all 40 of them.** H2 is `supported`, grade B, in 217. Only supported hypotheses explain components, so:

- adding `mix` to **H1** changes nothing at all while H1 stays inconclusive;
- adding `mix` to **H2** does absorb the whole −3.655 — but H2 is the new-entrant hypothesis, so it would be claiming Molecule L's mix effect, which belongs to H1.

That is not a decomposition, it is a label that happens to make R6 stop firing. We are not willing to ship it on its own and call item 3 closed.

**What we propose instead:**

1. **`mix` added to H1 and H2** — live today. Harmless, correct in principle, and the right wiring for when H1 can be supported. On its own it changes nothing for H1, which is the point of step 3.
2. **Split `mix` in `meta_driver_tree`** (11 Dec), so the claim is specific rather than total:

| metric_id | component_id | parent_component_id | level | method_id |
|---|---|---|---|---|
| gm_pct | mix_molecule | mix | 3 | M2 |
| gm_pct | mix_pack | mix | 3 | M2 |
| gm_pct | mix_customer | mix | 3 | M2 |

   H1 and H2 then claim `mix_molecule`; **`mix_pack` stays with check C1**, which is already its right home. This matters: `mix` contains pack mix, and pack-size movement is C1's job, not a hypothesis's. If a hypothesis claims the whole of `mix`, the engine takes credit for an effect a check is meant to isolate. This step needs M2 to report mix at level 3, which is work on your side.
3. **Escalate H1's price threshold to the business as a demo blocker, not a known gap.** H1 is inconclusive only because price per dose fell 8.7% against a 10% threshold nobody has agreed. While that stands, the single largest driver in the scenario can never explain anything, and the unexplained share can never be honest. This is now item 13's most urgent line.

**On R6's own 10% threshold:** once mix is wired up we should re-validate it. But it is a threshold, so it goes to the business with the others. We are not going to tune it to make a run look tidy, for the same reason we did not tune H7's threshold to make TC08 pass.

### 4. R6 cell selection: your workaround is accepted; we will not tag M4 rows

Your three-step behaviour — biggest M4 loss cell, narrow the question to its molecule or customer, run as `run-…-r2` — is acceptable and we would like it kept. We can see the five `-r2` runs from today and they look right.

We are declining the alternative deliberately. M4 ranks cells by gross-profit loss; *which component a cell's loss sits in* is a decomposition question, and decomposition is M2's job. Putting a `component_id` on M4 rows would mean M4 asserting an answer it has no method for.

The honest long-term fix is **to run M2 at cell level in round 2**, so round 2 produces its own component split rather than inheriting a label. Post-demo, for both of us.

**Status: live.** R6's `action` previously read "Start a new round on the biggest unexplained molecule x customer cells from M4", which implied a link M4 cannot make. It now reads: start a new round on the largest M4 loss cells, and report which components remain unexplained alongside it.

### 5. Molecule × customer scope: we will add it. It is cheaper than it looks

Stopping is honest behaviour, and keep it as the fallback. But we would rather you did not have to stop on the most interesting drill-down in the scenario, which is Molecule L at Wholesaler Alpha.

`in_scope` is one scalar UDF, and we have confirmed every procedure and `tvf_base` calls it with both `row_molecule_id` and `row_customer_id` already. One extra branch, no signature change, and every procedure inherits it:

```sql
WHEN scope_type = 'molecule_customer' THEN IFNULL(
       row_molecule_id = SPLIT(scope_id, '|')[OFFSET(0)]
   AND row_customer_id = SPLIT(scope_id, '|')[OFFSET(1)], FALSE)
```

The cost is not the code, it is the review. Three procedures aggregate across the axis the pair pins:

- **M7** analyses across customers, so a pinned pair leaves it one customer;
- **M5** works at molecule level, so the customer half only filters the fact;
- **C2**'s stocking flag is customer-level, which the F2 caveat already states.

None is wrong with a pinned pair, but some become trivial, and a trivial result must not read as a confident one.

**Status: half live.** The branch above is deployed and tested. `engine_scn1.tvf_base` run at `molecule_customer` = `MOL-001|CUS-W1` returns FY ₹283.82 Cr against PY ₹417.66 Cr — Molecule L at Wholesaler Alpha, the cell your R6 keeps stopping on. Portfolio, molecule, customer, segment and channel are unchanged, a malformed pair raises `scope_id for molecule_customer must be MOLECULE|CUSTOMER`, and an unknown type still raises as before.

**Still to come, by 4 Dec:** `meta_method.supported_scopes` exists and is populated with the five scope types each method is *reviewed* for. `molecule_customer` is deliberately absent from every row until the per-procedure review is done. Note what that means in the meantime: **`in_scope` accepts the pair, and nothing yet stops a procedure being called with it.** The guard that raises on an unsupported scope is the 4 Dec piece. Until then, treat pair-scoped procedure calls as unreviewed.

`tvf_entities` keeps `scope_type` as it is; the pair is constructed by your agent, not resolved from a name.

### 6. Updated docs: sent with this reply

`SCENARIO1_GOLD_LAYER.md` and `SCENARIO1_API_TEST_SCENARIOS.md`, both at their 1 Dec state, including TC08's corrected FX verdict. Apologies — these should have gone with the 1 Dec reply.

One more correction while we are at it: the handoff's §2 dataset table still says `meta_scn1` and `engine_scn1` are "To create". They have existed since 30 Nov. Fixed in the copy we are sending.

### 7. H5 rule: to be added as R10

Agreed, and we have written it so it cannot be read as a way to hide an inconvenient finding:

> **R10.** A hypothesis whose verdict is `supported` but whose measured effect points the opposite way from the change under analysis is reported as an **offset**, not a driver. Its verdict and grade are unchanged and its finding row is written as normal. It does **not** count as explaining a component under R6.

The last sentence is the one that matters, and it is the same principle as item 2. Treat R10 and the R6 direction test as one rule in two places: if one changes, change both. H5 is the case that produced both, and item 3 is what the pair costs us.

**Status: live.** `meta_selection_rule` now holds R1–R10, with R10 on trigger `verdict_direction`.

---

## B. For later

### 8. Audit label: agreed

`app=scn1-ai-methods` will be excluded from the "agent read gold" check; `app=scn1-ai-agent` stays in scope. The methods service reading `gold_fct_margin` is the design, so flagging it would train everyone to ignore the alert.

We will run the check once both labels are in use and report the result separately. If it shows anything other than zero agent reads we will treat it as an incident, not a note.

### 9. Accounts: both gaps are real

- **Agent (`ai-agent-scn1`):** you are right, handoff §5 omits `dataEditor` on `meta_scn1.meta_feedback`, which A1 included. We will correct §5. The app writes analyst feedback there, and nothing else in `meta_scn1` is writable by the agent.
- **Methods (`ai-methods-scn1`):** all four accepted, including `execute` on `engine_scn1.in_scope`. We agree with your reason: M2's scope rules must *be* the procedures' scope rules, not a copy. This is now the fifth thing depending on `in_scope`, which is the argument for item 5 being one branch in one function.
- **Scoring:** agreed, and it must be a **third** account. Neither the agent nor the methods account may hold read on `eval_scn1`, in any environment, ever. That is the one rule here with no exceptions.

Please see item 15 before these accounts are created. There is a routine they will need that is not yet reachable without gold access.

### 10. Volume in packs or doses: doses, and we would ask you to treat this as a rule rather than a preference

We appreciate the figures, but we are going to push back on the framing. The difference is small today; the exposure is not.

**BR-12** says always compare price per dose, never per pack, precisely so that pack-size mix stays out of price. **Check C1** exists to catch pack mix when it moves.

M2 counting volume in packs while pricing per dose reintroduces the exact leak those three were built to close: a pack-size change appears as a volume or mix movement with no offsetting price effect, and no check fires, because C1 watches price and not M2. On seed 42 it is worth about 0.7 points. On a world with a larger pack switch it is not.

So: **doses**, per BR-12. This also makes `mix_pack` in item 3 mean what it says.

### 11. Ownership of M11, M13, M14

| Method | Owner | Note |
|---|---|---|
| M11 service | Data engineering | `bigquery_sql`. The registry row exists and points at `engine_scn1.proc_m11_service`, but **the routine does not exist yet**. H9 stays `no_live_method` until it ships |
| M13 forecast | Data engineering | `bigquery_ml`. 36 months is a short history, so it stays `max_confidence = C` and is presented as indicative |
| M14 shortage / competitor exit | **Unowned, deliberately** | No data exists. It stays `planned` with `data_available = FALSE` so R8 records it as `no_data`, grade D. No owner until there is a feed to build against |

### 12. Clean-up: still outstanding

Confirmed still present as of today: `fb-63a3e650ef` in `meta_feedback`, and `run-20261201-m2probe` and `run-20261201-valprobe` in `gold_driver_findings`, 6 rows each. We will delete all three by **11 Dec** and touch nothing else.

Separately: `gold_driver_findings` now holds **139 distinct runs** accumulated since 30 Nov, with no retention rule. Before the demo we should agree one — our suggestion is that anything not prefixed `run-` is deleted after 7 days, and `dev-` runs after 30. Your view welcome.

### 13. Platform and business: re-raised today

| Item | With | Note |
|---|---|---|
| Cloud Run API | Platform | Blocks M2 and M12 deployment, and therefore item 1c |
| Vertex region and roles | Platform | `gemini-3.5-flash` working in `asia-south1` is useful news; passed on |
| Registry CSV export | Us | Due today, 2 Dec |
| **H1's 10% price step** | Business | **Now a demo blocker, not a known gap.** See item 3: while H1 cannot be supported, the largest driver in the scenario explains nothing and the unexplained share cannot be made honest |
| H6's both-measures rule, the 20% margin floor, `action_tag`, R6's 10% | Business | Unchanged position: these are business decisions, and H6 never being supported is correct behaviour under the current rule |

---

## C. Three items we are adding

### 14. M2's split and the answer key's split are not comparable line by line

Please read this before you build the scoring harness, because as the rubric
stands it will mark correct M2 output as wrong.

There are **two different Shapley decompositions** in this project. M2
attributes over *P&L components* (volume, list price, mix, GTN, unit cost,
one-offs, FX). The answer key attributes over *planted driver toggles*,
re-running the world with the same random draws. Both are exact, they answer
different questions, and they will not reconcile driver by driver — a
component can even carry the opposite sign to the drivers inside it.

We are not restating the key's figures here; they are the graded answer.

Section 5 of the test-scenario doc says: *rank the top three drivers and size
each within ±20% — needs M2*. That cannot be satisfied by M2 output directly.
Two ways out:

- **(a)** size drivers from the **hypothesis findings** (M3, M5, M7, M8, M9),
  and use M2 only for the total change, the component split and the
  unexplained share; or
- **(b)** build an explicit component → driver translation in the harness, and
  accept it is an approximation with its own error.

We prefer **(a)**. Either way §5 needs rewriting, and we will do it once you
have chosen. Which also raises who should own the harness at all — see our
covering note.

### 15. `tvf_entities` is not authorized on `gold_scn1`. This one is ours

Our 1 Dec reply said `tvf_base`, `tvf_findings` and `tvf_entities` were all on gold's access list, and that `tvf_entities` "is authorized on gold, so your agent account needs no gold access for it". We checked today. The access list holds the ten procedures, `tvf_base` and `tvf_findings` — **twelve routines. `tvf_entities` is not among them.**

The cause is plain from the timestamps: the twelve were deployed at 17:10 on 1 Dec and authorized; `tvf_entities` was created at 17:20, after the authorization step had run, and nobody re-ran it. This is precisely the failure the handoff warns about — "a dropped and recreated routine, or a new one, needs adding" — and it got us the first time it could.

It is invisible today because every run so far has been under an account with project-level access to gold. **The moment `ai-agent-scn1` exists with no gold grant, F4 name resolution fails**, and every question that needs a name — TC04, TC05, TC17 — fails with it.

- **Fixed today.** Gold's access list now carries **13 routines**: the ten procedures, `tvf_base`, `tvf_findings` and `tvf_entities`. The four role entries are untouched, and we kept a copy of the list as it was before the change.
- **And the process is fixed too:** the authorization check has moved out of the deploy runbook and into integrity check (j), which runs with the other nine, comparing `engine_scn1.INFORMATION_SCHEMA.ROUTINES` against gold's access list and returning a row for anything missing. A runbook step that can be skipped once is not a control.


### 16. Embeddings: who owns what, and the one piece that was blocking you

Decision D2 added four columns to `meta_scn1.meta_question` on 1 Dec: `embedding_text`, `embedding`, `embedding_model`, `embedded_at`. All four were empty on all 17 rows, so question matching could not start at all. Rather than leave that sitting between us, here is the line we are drawing.

**Yours.** The model and region -- this fixes the vector dimension, so it has to be your call, declared to us. The embedding call itself. And the matcher: similarity threshold, top-k, tie-breaks, and what happens when nothing clears the bar. We are not going to set your threshold; if we did, we would own match quality for ever.

**Ours.**

- **`embedding_text` -- done today.** It is registry content, assembled from two columns we already own, and it needed no model and no connection. Each row is now its `question_text` followed by every `example_phrasing`, pipe-separated: 17 of 17 populated, each beginning with its own question text, every one of the 42 phrasings present, 65-194 characters. So Q01 now embeds as `Why did net sales change? | why are sales down | why did revenue drop | sales decline last quarter` instead of formal language no analyst types.
- **The write grant.** The agent holds `dataViewer` on `meta_scn1`, so nothing in the project can write the vector columns today. The pipeline account needs `dataEditor`, and we will scope it to `meta_question` alone -- the same narrow pattern as the `meta_feedback` grant, not dataset-wide. It follows account creation, with the other grants in item 9.
- **Integrity check (k).** Stale vectors: `embedding_model` matches the configured model, and `embedding_text` has not changed since `embedded_at`. Without it, editing a question's wording silently leaves a vector that matches the old phrasing. `meta_question.version` exists for exactly this, so a text change bumps the version and forces a re-embed. By **11 Dec**.

**One ordering point worth knowing.** We filled `embedding_text` *before* anything was embedded, deliberately. Filled afterwards, it would have made every row instantly stale by our own check (k). Nothing was embedded, so the window was open. From here on the order is fixed: text first, then vectors, and a text change re-embeds.

**Two things you should know are not in place.**

- **There is no BigQuery connection in the project.** We checked. If you want the in-warehouse route -- `ML.GENERATE_EMBEDDING` against a remote model -- a `CLOUD_RESOURCE` connection has to be created and its service agent granted Vertex access first. Vertex AI itself is already enabled. We read that as platform work and will raise it, but tell us if you would rather own it.
- **The Cloud Run API is still not enabled**, which blocks the Python-pipeline route. Same ticket as item 9.

**And a note on scale, since it affects how much machinery this deserves.** This is 17 rows with one vector each. No vector index, no `VECTOR_SEARCH`, no scheduled pipeline: at that size a cosine in the app over the cached registry copy beats a BigQuery round trip, and the registries are already meant to be cached in Memorystore. The whole job is one statement, re-run whenever a question row changes.

**One tuning knob we have left alone.** Q15, Q16 and Q17 are template questions, so their `question_text` carries literal placeholders -- `What was <metric> in <period>?`. That text is now in the embedding. We think the concrete phrasings carry the real signal and the template does no harm, but if it hurts your matching, say so: dropping the template for those three rows is a one-line change on our side. That is a matcher-quality call, so it is yours.


---

## Summary

| # | Item | Decision | Owner | Target |
|---|---|---|---|---|
| 1 | M2 row format | Accepted as specified. **`pp_basis` live in all 7 procedures** (13 structs, verified on 24 probe rows); M2's `exact_gm_points` is yours. **Our D3 "level-1" wording was wrong**; your names are right | AI + data | **Our half done** |
| 1b | Cost FX in `unit_cost` | Accepted for the demo. **`fx_on_cost` already exists and H7 already claims it** — measured nowhere. Fill it or remove it | Data | 11 Dec |
| 1c | M2 `live` | Real endpoint, or `local_override` naming your build. **174 M2 rows are already in gold** under a placeholder | AI + data | 4 Dec |
| 2 | Residual direction rule | **Accepted and live** in R6's condition | Data | **Done** |
| 3 | `mix` | Your 48% is right; the cause is the direction rule, not a missing entry — **H5 claims `mix` today**. **H1 is inconclusive in all 40 findings**, so wiring H1 alone changes nothing. Step 1 **live**; step 2 11 Dec; step 3 is the business's | Data + AI + business | **Step 1 done** |
| 4 | R6 cell selection | Workaround accepted; M4 rows will **not** carry a component. Wording corrected | Data | **Done** |
| 5 | Molecule × customer scope | **Accepted.** `in_scope` branch and `supported_scopes` column **live and tested**; the per-procedure guard is still to come | Data | **Half done**, rest 4 Dec |
| 6 | Updated gold and test docs | Sent with this reply; handoff §2 status corrected too | Data | **With this reply** |
| 7 | H5 rule | R10 as drafted, **live** in `meta_selection_rule` | Data | **Done** |
| 8 | Methods audit label | Agreed; check to run once both labels are live | Data | 11 Dec |
| 9 | Account grants | Both gaps accepted; scoring must be a third account. **See item 15 first** | Platform + data | on creation |
| 10 | Volume unit in M2 | **Doses**, per BR-12 / C1 — a rule, not a preference | AI | 11 Dec |
| 11 | M11, M13, M14 owners | M11 and M13 data engineering; M14 deliberately unowned. **`proc_m11_service` does not exist yet** | Data | — |
| 12 | Clean-up | All three rows still present; will delete. Plus: 139 runs, no retention rule | Data | 11 Dec |
| 13 | Platform and business | **H1's threshold is now a demo blocker**, not a known gap | Platform + business | urgent |
| 14 | **New:** M2 vs answer-key basis | Two decompositions, not comparable; we prefer option (a) | AI + data | your view |
| 15 | **New, ours:** `tvf_entities` not authorized on gold | Our 1 Dec claim was wrong. **Fixed**, and the check has moved into the integrity suite as (j) | Data | **Done** |
| 16 | **New:** embeddings ownership | `embedding_text` **populated, 17/17** -- the piece that was blocking you. Model, call and matcher are yours. No BigQuery connection exists; Cloud Run still not enabled | Data + AI + platform | **Text done**, check (k) 11 Dec |

All figures in this reply come from the synthetic seed-42 world and from `agentic-sales-515705` as it stands on 2 Dec 2026. They are not real company data.
