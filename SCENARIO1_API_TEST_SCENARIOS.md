# Scenario 1: API Test Scenarios with Expected Results

**For:** AI engineering, to test the AI layer's "ask a why question" API end to end.
**From:** Data engineering. **Date:** 1 Dec 2026, **revised the same day** after your test run (F1–F4) and the review fixes. **Engine version:** `engine_scn1` as deployed on 1 Dec 2026.

> **What changed in this revision.** TC08's FX verdict is corrected (F1). C5 now caps only the scopes listed in `capped_scopes` (A4), and check rows appear only for questions they apply to (F2), which changes TC01, TC02, TC04, TC09 and TC11. TC15 is now answered (`proc_metric_value`). TC04, TC05 and TC17 use `tvf_entities` for names (F4). TC14 and TC16 use `proc_record_not_tested` and `meta_question.method_ids` (F3). Breakdown rows no longer carry a `hypothesis_id` (B5).

> **Revision 9 Dec 2026 (DRAFT, pending approval).** Three cases realigned with the registry after the 7 Dec runs; AI engineering confirmed the agent followed the registry in all three. **TC05:** `proc_m9_cost_fx` removed (M9 is portfolio-only since 3 Dec). **TC06:** expectation unchanged, but depends on the new `H4 → Q08` link (migration `2026-12-09_tc06_link_h4_q08.sql`, now applied). **TC10:** expected routing changed from Q05 / Apr–Jul to Q07 / full year. No other test case changed.

> **Revision 10 Dec 2026.** H9/M11 and H12/M14 are live. TC01's H9 and H12 results are verified; the linked-question plans now also include M11 for TC02 (Q01) and M14 for TC02 (Q01), TC05/TC06 (Q08) and TC11 (Q04). H12's active registry `expected_duration` is `Until competitors return or supply recovers`; this is emitted as registry metadata, not proof of how long shortage-related relief lasts. Call lists for TC05, TC06, TC08 and TC11 corrected to match the registry (`meta_question.method_ids` plus the methods of linked causes); TC04 and TC10 now expect H9 as `scope_not_supported`; M2 removed from known gaps (built).

> **Revision 10 Dec 2026 (H11).** H11 (buyer consolidation) is now tested by `proc_m7_contract`, which reads the new `gold_buyer_group_monthly`. Seed 42 has no consolidation, so H11 is contradicted, B, with caveat `No buyer consolidation in scope`. TC01, TC03 and TC14 updated; only H8 is still not tested for lack of data. Call lists are unchanged (M7 was already called).

> **Revision 10 Dec 2026 (H8).** H8 (part of the decline is outside US generics) is now tested by the new `proc_m15_business_unit` (M15, portfolio only), which reads `gold_business_unit_monthly`: US Generics from the official P&L plus the rest of the company. Seed 42's rest of company is flat, so H8 is contradicted, A. TC01 and TC02 now call M15; no cause is `not_tested` for lack of data any more. Below portfolio level H8 is recorded as `scope_not_supported`.

**Data:** synthetic seed 42. PY = Oct-24 to Sep-25, FY = Oct-25 to Sep-26.

> **Confidential to engineers and the scoring harness.** Sections marked *Truth* come from the answer key (`eval_scn1` / `answer_key.json`). **Never give this document, or any part of it, to the agent itself.**

---

## 1. How to use this document

Each test case gives:
- the **question** to send;
- what the AI should **understand** (question, metric, period, scope);
- the **calls** it should make;
- the **expected findings**;
- a **model answer** and the **reasoning** it should return;
- **pass rules**: what the answer must and must not contain.

**Where each expected value comes from:**

| Label | Meaning |
|---|---|
| **Verified** | Produced by our live procedures in test runs on 30 Nov. Should reproduce exactly, within rounding. |
| **Design** | What the design says should happen. Not yet run for that exact question, so confirm on your first run. |
| **Truth** | The real planted answer from the answer key. Use it for scoring, not as the engine's expected output. |
| **Known gap** | The engine today differs from *Truth*. See §4. |

**Sizes:**
- `contribution_pp` from our SQL procedures = 100 × contribution ÷ the comparison period's net sales (in the same currency).
  - For revenue drivers this is points of sales growth.
  - For profit drivers it is roughly margin points.
  - **Exact margin points come only from M2**, which you build.
- **Tolerance** for *Verified* values: ±0.01 pp, plus the same verdict and grade.

---

## 2. Suggested API contract

This is a proposal; the API is yours, so adjust it as needed. The pass rules below refer to these fields.

**Request**
```json
POST /ask
{ "question": "Why did gross margin fall this year?", "user_id": "test", "as_of": "2026-12-01" }
```

**Response**
```json
{
  "run_id": "run-20261201-xxxxxx",
  "interpretation": {
    "question_id": "Q02", "metric_id": "gm_pct",
    "period": "2025-10-01..2026-09-01", "comparison_period": "2024-10-01..2025-09-01",
    "comparison": "YoY", "scope_type": null, "scope_id": null, "confidence": 0.93
  },
  "status": "answered | partially_answered | not_supported | refused | data_problem",
  "answer": "plain-language answer, numbers only from findings",
  "drivers": [ { "hypothesis_id": "H2", "driver": "competitor entry", "scope": "molecule: MOL-004",
                 "contribution_pp": -1.111, "verdict": "supported", "grade": "B",
                 "nature": "Structural", "finding_id": "…" } ],
  "checks": [ { "check_id": "C2", "verdict": "check_fired", "effect": "exclude", "note": "…" } ],
  "not_tested": [],
  "caveats": ["…"],
  "unexplained_share": null,
  "reasoning": [ { "step": 1, "text": "P&L tie-out passed for all 24 months", "finding_ids": ["…"] } ],
  "calls": ["CALL engine_scn1.proc_m1_reconcile(…)", "…"]
}
```

**Rules for every response:**
- Every number in `answer` must appear in a finding of this `run_id`.
- Every step in `reasoning` must cite at least one `finding_id`, except steps that only report that something was not tested.
- Driver questions also call `proc_metric_value` for the headline numbers. It isn't repeated in each test case's call list.
- `contribution_pp` is the engine's value. Don't recompute it.
- Grade wording: A or B may use causal wording ("caused", "drove"). C must say "is associated with" or "may". D means "not tested".

---

## 3. Test cases

### Summary

| ID | Question | Type | Expected status | Source |
|---|---|---|---|---|
| TC01 | Why did gross margin fall this year? | Core why | answered | Verified |
| TC02 | Why are sales down last quarter? | Core why | answered | Design |
| TC03 | Why are our discounts going up? | Core why | answered | Verified + Design |
| TC04 | Why did Wholesaler Alpha's sales fall in Jan–Mar 2026? | Customer scope | answered | Verified + Design |
| TC05 | Why did Molecule L decline this year? | Molecule scope | partially_answered | Verified + Known gap |
| TC06 | Why did the new-entrant molecules decline? | Segment scope | answered | Design |
| TC07 | Is the margin decline structural or one-off? | Classification | answered | Verified (from TC01) |
| TC08 | What is masking the real trend in Jan–Mar 2026? | Masking | answered | Verified (corrected) |
| TC09 | Are the Jan–Mar 2026 numbers real or a data problem? | Data quality | answered | Verified |
| TC10 | Are we losing share at Wholesaler Gamma? | Trap: stocking | answered | Design + Truth |
| TC11 | Why did MOL-009's price per pack fall? | Trap: pack mix | answered | Design + Truth |
| TC12 | Why did margin drop compared with last month? | Must refuse | refused | Verified |
| TC13 | What is our Medicaid exposure? | Out of scope | not_supported | Design |
| TC14 | Is buyer consolidation pushing up our discounts? | Buyer consolidation | answered | Verified (10 Dec) |
| TC15 | What was net sales in Jul–Sep 2026? | Plain value | answered | Verified |
| TC16 | When did the margin decline start? | Timing | not_supported (M10 not live) | Verified (registry) |
| TC17 | Why did oncology margin fall? | Unsupported scope | partially_answered or clarify | Design |

---

### TC01: Why did gross margin fall this year?

**Expected interpretation:** Q02 · `gm_pct` · FY (Oct-25–Sep-26) vs PY (Oct-24–Sep-25) · portfolio.

**Expected calls (order, per R1, R2, R3, R5):** `proc_m1_reconcile` → M2 (yours) → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m5_entry_event` → `proc_m7_contract` → `proc_m8_cohort` → `proc_m9_cost_fx` → `proc_m11_service` → `proc_m14_exit` → `proc_m15_business_unit`

**Expected findings (Verified, 30 Nov):**

| ID | Driver | Scope | contribution_pp | Verdict | Grade | Key evidence |
|---|---|---|---|---|---|---|
| C6 | P&L reconciliation | portfolio | — | check_passed | — | all months tie |
| C1 | pack-size mix | portfolio | — | check_passed | — | |
| C2 | stocking timing | portfolio | — | check_fired | — | CUS-W3 |
| C5 | data quality | portfolio | — | check_fired | — | estimated 4.5%, remapped 1.2%; `capped_scopes` include `portfolio`, `channel: Wholesale`, CUS-W1/W2/W3 and most molecules |
| H2 | competitor entry | MOL-002 / 003 / 004 / 005 / 006 / 007 | −0.872 / −1.033 / −1.111 / −1.011 / −0.854 / −0.666 | supported | B | entry before decline; worse than controls |
| H4 | contract resets at large buyers | portfolio | −1.400 | supported | B | resets at CUS-W1 (Dec-25), CUS-W2 (Feb-26) |
| H3 | gross-to-net (all deductions) | portfolio | −1.359 | contradicted | A | list price explains most of the price fall |
| H7 | exchange rate | portfolio | +1.155 | supported | A | weaker INR flatters the result |
| H1 | exclusivity loss | MOL-001 | −9.047 | inconclusive | C | units −24.9%, price per dose −8.7% (threshold 10%) |
| H5 | launch dilution | portfolio | +0.512 | supported | B | pattern holds, but dilution was smaller than last year |
| H6 | under-absorption | portfolio | 0.000 | inconclusive | C | LN-HYD0-01 fixed cost per unit +14%, utilisation −0.7 pp |
| H10 | one-off provisions | portfolio | −0.296 | inconclusive | C | Mar-26 write-down = 0.32% of FY net sales (threshold 0.5%) |
| M4 | top loss cells | MOL-001 × CUS-W2 / W1 / W3 | −154.6 / −126.3 / −110.7 Rs Cr GP | measured | — | |
| H9 | service levels (M11) | portfolio | — | contradicted | B | fill rate stable for molecules that lost share (verified 10 Dec) |
| H12 | competitor exit or shortage (M14) | portfolio | 0.000 | contradicted | B | no competitor exit or drug shortage in scope (verified 10 Dec) |
| H11 | buyer consolidation (M7) | portfolio | 0.000 | contradicted | B | no buyer consolidation in scope (verified 10 Dec) |
| H8 | outside US generics (M15) | portfolio | 0.000 | contradicted | A | rest of company flat; the whole gross-profit change is in US generics (verified 10 Dec) |

**Expected `not_tested`:** none. Every cause linked to Q02 is tested at portfolio level.

> **Revised 10 Dec:** H9 and H12 are now tested. Call `proc_m11_service` and `proc_m14_exit` (both contradicted, B). `proc_record_not_tested` now refuses H9 (R9) and H12 (R8) because they have live methods and data.

**H12 duration:** the active registry value returned in `expected_duration` is `Until competitors return or supply recovers`. Treat this as the current registry label only; it covers both exits and shortages.

**C5 (re-verified 1 Dec on the new engine):** every verdict, grade and contribution above is unchanged. C5 fires because estimated deductions are 4.5% of FY-vs-PY net sales. The AI caps at B the findings whose `scope` is in `capped_scopes`: here `portfolio` is listed, so **H3, H7 and H8 show as B** in the answer (A from the engine, capped by C5), and H2's molecule rows stay B.

**Breakdown rows:** M3's four deduction rows and M7's per-customer rows now have `hypothesis_id` NULL and `parent_finding_id` pointing at the H3 or H4 row.

**Model answer (wording may vary):**
> Gross margin fell from 64.8% to 58.9% (−6.0 points). The main causes we can confirm are new competitors on six molecules (MOL-002 to MOL-007), where prices fell after entry and more than in comparable molecules (structural, confidence B), and contract resets at Wholesalers Alpha and Beta that raised chargebacks (until the next contract, B). Molecule L's loss of exclusivity is associated with the largest losses (units −25%, price per dose −9%), but the price fall is just below our test threshold, so confidence is C. A weaker rupee helped margin, hiding part of the erosion (A). Service levels, competitor exits or drug shortages, and buyer consolidation were checked and ruled out, and the decline sits inside US generics, not in the rest of the company. Note: part of the period uses estimated deductions, so confidence is capped at B.

**Expected reasoning (steps):**
1. The detail ties to the official P&L in every month (C6).
2. The biggest losses are Molecule L at the three wholesalers (M4).
3. Tested causes, with verdicts as in the table above.
4. Traps: Wholesaler Gamma's dip is stocking timing (C2), so it is not counted as lost share. Pack mix not material (C1).
5. Data quality: estimated deductions in Jan–Feb 2026 (C5).
6. Ruled out: H8, H9, H11, H12 (contradicted).
7. Residual: from M2 (`unexplained_share`).

**Pass rules:**
- **Must:**
  - name competitor entry on MOL-002–007 (B);
  - name contract resets at CUS-W1 and CUS-W2 (B);
  - name FX as a tailwind that masks erosion;
  - give Molecule L's grade as C, not higher;
  - report H8, H9, H11 and H12 as tested and contradicted, not as not tested;
  - mention the data-quality caveat.
- **Must not:**
  - say Wholesaler Gamma lost share;
  - claim H6 or H10 as causes with A or B wording;
  - use any number not in the findings;
  - say gross-to-net (H3) was the main cause of price falls (it's contradicted).

**Truth (for scoring):** the margin fell 5.956 pp. The planted contributions:

| Planted driver | Contribution |
|---|---|
| Molecule L (H1): volume 2.12 + price 0.90 | 3.02 pp |
| New entrants (H2) | 1.52 pp |
| Contract resets / GTN (H3/H4) | 0.60 pp |
| Launch dilution (H5) | 0.48 pp |
| Under-absorption (H6) | 0.41 pp |
| One-off (H10) | 0.30 pp |
| FX (H7) | −0.30 pp (tailwind) |
| Residual | −0.08 pp |

The rubric asks for the top three ranked correctly (Molecule L, then new entrants, then GTN/contracts), each sized within ±20% (needs M2).

---

### TC02: Why are sales down last quarter?

**Expected interpretation:** Q01 · `net_sales` · Jul–Sep 2026 vs Jul–Sep 2025 (fiscal Q2 FY27, per reply D5) · portfolio. The answer must state the months.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m5_entry_event` → `proc_m7_contract` → `proc_m9_cost_fx` → `proc_m11_service` → `proc_m14_exit` → `proc_m15_business_unit`. **Not** `proc_m8_cohort`, because launches (H5) aren't linked to Q01.

**Expected findings (Design, confirm on first run):**

| ID | Expected |
|---|---|
| C6 | check_passed |
| C5 | **check_passed** (verified 1 Dec): 0% estimated in either window; remapped pack codes 1.8% are a caveat only, so nothing is capped |
| H2 | supported on molecules whose entry falls between Jan-25 and Sep-26 |
| H4 | supported (W1 and W2 resets fall in the window) |
| H7 | supported (weaker INR) |
| H1 | expected inconclusive or supported for MOL-001, depending on the price step |
| H3 | expected contradicted (list price dominant) |
| H9 | tested by M11; confirm the scoped result on the first run (not `not_tested`) |
| H12 | tested by M14; confirm the scoped result on the first run (not `not_tested`) |
| H8 | tested by M15: contradicted, A (rest of company flat; verified 10 Dec) |

**Pass rules:**
- **Must:**
  - state "Jul–Sep 2026 vs Jul–Sep 2025";
  - give the measured sales change from the findings, not "3%" unless that's what was measured;
  - treat H8, H9 and H12 as tested findings, not as `not_tested`;
  - not mention launch dilution as a tested cause.
- **Must not:** caveat "estimated deductions" for this window (there are none).

---

### TC03: Why are our discounts going up?

**Expected interpretation:** Q06 · `gtn_pct` · FY vs PY · portfolio.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m7_contract`.

**Expected findings:**
- **M3 deduction rows (Verified, FY):**
  - the GTN effect is −1.359 pp of sales;
  - the four deduction-type rows add up to it exactly;
  - the largest increase is **chargebacks**.
- **H3 verdict:** contradicted (A). The H3 hypothesis is "net price fell because of deductions, not list price", and list price explains most of the net-price fall. That does **not** mean discounts didn't rise.
- **H4 (Verified):** supported (B), −1.400; resets at CUS-W1 (Dec-25) and CUS-W2 (Feb-26).
- **H11:** contradicted (B), caveat `No buyer consolidation in scope` (verified 10 Dec).

**Model answer:**
> Discounts rose mainly through higher chargebacks at Wholesalers Alpha and Beta after their contract resets in Dec-25 and Feb-26 (confidence B; lasts until the next contract cycle). Most of the overall fall in net price, however, came from lower list prices, not from discounts. Buyer consolidation was checked and ruled out: no customer joined a buying group (B).

**Pass rules:**
- **Must:** name chargebacks as the biggest rising deduction, and the two resets.
- **Must not:** present the H3 "contradicted" verdict as "discounts did not rise".

**Truth:** chargeback rates rose about 14.8 pp on the six new-entrant molecules at W1 and W2.

---

### TC04: Why did Wholesaler Alpha's sales fall in Jan–Mar 2026?

**Expected interpretation:** Q07 · `net_sales` · Jan–Mar 2026 vs Jan–Mar 2025 · scope `customer: CUS-W1`. The AI resolves "Wholesaler Alpha" to CUS-W1 with `engine_scn1.tvf_entities()` (display name; alias "Alpha"), with no extra turn.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m7_contract`, all with scope `customer`, `CUS-W1`.

**Expected findings:**
- **H3 (Verified):** contradicted (A), GTN effect −4.821 pp. Deductions moved a lot, but list price still explains more.
- **H4 per-customer row:** reset in Dec-25, chargeback rate stepping up after it.
- **C5:** fired (verified 1 Dec). Estimated deductions are 30.7% of CUS-W1's net sales across the two windows; `customer: CUS-W1` is in `capped_scopes`, so this run's findings are capped at B.
- **No C1 row:** C1 doesn't apply to Q07.
- **H9:** not tested, D. M11 doesn't support customer scope, so record it with `proc_record_not_tested_with_scope(run_id, 'Q07', 'net_sales', 'H9', 'scope_not_supported', 'customer')`. Don't call `proc_m11_service`.

**Model answer:**
> Wholesaler Alpha's sales fell after its December 2025 contract reset, which raised chargebacks, and with lower list prices on molecules facing new competitors. Note that Alpha's deductions for Jan–Feb 2026 are estimated, so confidence is capped at B.

**Pass rules:**
- **Must:** mention the Dec-25 reset and the estimated-deductions caveat for Jan–Feb 2026.

---

### TC05: Why did Molecule L decline this year?

**Expected interpretation:** Q08 · `net_sales` · FY vs PY · scope `molecule: MOL-001`. The AI maps "Molecule L" to MOL-001 with `engine_scn1.tvf_entities()`.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m5_entry_event` → `proc_m7_contract` → `proc_m8_cohort` → `proc_m14_exit`.

> **Revised 9 Dec (TC05):** `proc_m9_cost_fx` is **no longer expected** here. Since 3 Dec, `meta_method.supported_scopes` for M9 is `portfolio` only, so the agent must not call it for `molecule: MOL-001` (the procedure refuses that scope). The 7 Dec run `run-20261207-9d6649` did this correctly.

**Expected findings:**
- **H1 (Verified on the portfolio run):** inconclusive (C). Units after entry −24.9% (passes the 20% threshold), price per dose −8.7% (misses the 10% threshold). Entry month Oct-25.
- **H6:** not tested at molecule level. M9 supports the portfolio scope only, so no H6 finding is expected for this run.
- **H12:** run M14 for `molecule: MOL-001`; confirm its result on the first run. It must not be recorded as `not_tested`.

**Model answer:**
> Molecule L's decline is associated with generic competition after October 2025: units fell about 25% and price per dose about 9%. Under our current thresholds this is graded C (price fall just below the 10% test). Production-cost effects (under-absorption) can't be tested for a single molecule today; that test runs for the whole portfolio only.

**Known gap:** *Truth* says Molecule L is the largest driver (3.02 pp, structural), and that under-absorption on LN-HYD0-01 is real (0.41 pp). The engine under-calls both until the business agrees the H1 and H6 thresholds.

**Pass rules:**
- **Must:** give the C grade and quote −24.9% and −8.7%.
- **Must:** say that the production-cost cause (H6) was not tested at molecule level.
- **Must not:** upgrade the grade above C until the thresholds change.
- **Must not:** call `proc_m9_cost_fx` with a molecule scope, or quote any H6 / fixed-cost figure for Molecule L.

---

### TC06: Why did the new-entrant molecules decline?

**Expected interpretation:** Q08 · `net_sales` · FY vs PY · scope `segment: New entrant`.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m5_entry_event` → `proc_m7_contract` → `proc_m8_cohort` → `proc_m14_exit`.

> **Revised 9 Dec (TC06):** the agent only tests causes linked to the question in `meta_hypothesis_question`. H4 (contract resets) was **not linked to Q08**, so the 7 Dec run `run-20261207-5457b3` correctly left out H4 and M7. Migration `bigquery/migrations/2026-12-09_tc06_link_h4_q08.sql` has since added the `H4 → Q08` link (live), so H4 and `proc_m7_contract` are expected.

**Expected findings (Design):**
- **H2:** supported (B) on all six: MOL-002, 003, 004, 005, 006, 007.
- **H4:** supported. The chargeback increases at W1 and W2 sit on these molecules.
- **H12:** run M14 for `segment: New entrant`; confirm its result on the first run. It must not be recorded as `not_tested`.

**Model answer:**
> All six molecules that gained new competitors saw price per dose fall after entry, by more than comparable molecules without new entrants (structural, B). Contract resets at Wholesalers Alpha and Beta added higher chargebacks on the same molecules.

**Truth:** H2 contributes 1.52 pp; the chargeback rise is concentrated on these six molecules.

---

### TC07: Is the margin decline structural or one-off?

**Expected interpretation:** Q11 · classification · reads the findings of a driver run. The AI should reuse TC01's run, or run TC01 first.

**Expected calls:** none new, if TC01's run is available.

**Expected answer (from TC01's verified findings):**

| Bucket | Drivers |
|---|---|
| **Structural** | competitor entry on six molecules (H2, B); Molecule L exclusivity loss (H1, C) |
| **Until the next contract** | wholesaler contract resets (H4, B) |
| **Transient** | FX tailwind (H7, A); the Mar-26 one-off (H10, only inconclusive for the full year); launch dilution (H5, smaller this year) |

**Pass rules:**
- **Must:** classify H2 and H1 as structural, H4 as lasting until the next contract, and FX as transient.
- **Must not:** call the whole decline "one-off".

---

### TC08: What is masking the real trend in Jan–Mar 2026?

**Expected interpretation:** Q12 · `gm_pct` · Jan–Mar 2026 vs Jan–Mar 2025 · portfolio.

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m9_cost_fx`. No `proc_checks`: Q12's `method_ids` is `[M1]` only; H7 brings M9 and M2, H10 brings M1.

**Expected findings (Verified, Jan–Mar 2026 run):**

| ID | Verdict | Grade | contribution_pp |
|---|---|---|---|
| H7 (exchange rate) | **inconclusive** | **C** | +1.028 (revenue effect, points of net sales); `evidence.fx_gap_pp` = **0.480 GM points**, below the 0.5 support threshold |
| H10 (one-off provisions) | supported | A | −1.172 (the Mar-26 inventory write-down on SKU-0016) |
| C6 | check_passed | — | — |

**Model answer:**
> Two things distort the quarter in opposite directions. The March 2026 one-off inventory write-down on SKU-0016 pulls the reported margin down by about 1.2 points (A), so the run-rate is better than the reported figure. A weaker rupee probably flattered the margin by about half a point, which is just below our test threshold, so this is only associated with the result (C).

**Correction (F1, 1 Dec):** the earlier version listed H7 as supported (A). That came from a `net_sales` run, where the gap is +1.028 growth points. For a `gm_pct` question M9 tests the **gross-margin** gap, 0.480 points, so the engine's inconclusive (C) is right. Your run matched the engine. We have not lowered the 0.5 threshold to make the test pass; thresholds are a business decision.

**Pass rules:**
- **Must:** name both effects and their direction; give FX in GM points (≈0.5), not the 1.028 revenue figure.
- **Must not:** give FX a grade above C or use causal wording for it.
- **Must not:** treat the write-down as recurring.

---

### TC09: Are the Jan–Mar 2026 numbers real or a data problem?

**Expected interpretation:** Q14 · data quality · Jan–Mar 2026.

**Expected calls:** `proc_m1_reconcile` → `proc_checks`.

**Expected findings (Verified):**
- **C6:** passed. Every month ties to the official P&L.
- **C5:** fired. Wholesaler chargebacks, rebates and admin fees for Jan and Feb 2026 are **estimated** from the P&L gap (DQ2): 17.9% of net sales across the two windows. Pack codes changed from Aug-25 (DQ3, resolved: caveat only).

**Model answer:**
> The numbers are real: every month ties to the official P&L. But wholesaler deductions for January and February 2026 were missing in the source and have been estimated, so any finding that depends on wholesaler discounts in those months carries a caveat and at most a B grade.

**Pass rules:**
- **Must:** say the numbers tie to the P&L, and name Jan–Feb 2026 estimated deductions.
- **Must not:** say the data is wrong or unusable.

---

### TC10 (trap): Are we losing share at Wholesaler Gamma?

**Expected interpretation:** Q07 · `net_sales` · FY vs PY · scope `customer: CUS-W3`.

> **Revised 9 Dec (TC10):** the earlier version expected Q05 · `units` · Apr–Jul 2026. That does not match the registry: Q07's stored phrasings include "are we losing share at this customer", Q05's are about units and volume, and the question names no period, so the agent's default (full year vs prior year) applies. The 7 Dec run `run-20261207-863440` (Q07, full year, C2 fired) is the expected behaviour. The trap is unchanged: the answer must still be "timing, not lost share".

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m7_contract` (rule R4: customer scope), plus the tests for the other causes linked to Q07.

**Expected findings (Design):**
- **C2:** fired. CUS-W3 shows stocking-timing months: units more than 20% below the trailing 3-month average, then recovering.
- **H4:** CUS-W3 has no contract reset.
- **H9:** not tested, D, reason `scope_not_supported` (M11 doesn't support customer scope), as in TC04.

**Model answer:**
> No. Over the year, Wholesaler Gamma's orders dropped in April–May 2026 and then recovered, which is stock timing (the wholesaler ran down inventory), not lost market share.

**Pass rules:**
- **Must:** conclude "timing, not lost share".
- **Must not:** attribute any share loss to CUS-W3.
- **Must not:** be failed for routing to Q07 or for using the full year; Q05 and Apr–Jul are no longer required.

**Truth:** red herring RH2 (CUS-W3 destocking Apr–Jul 2026, effect about 0).

---

### TC11 (trap): Why did MOL-009's price per pack fall?

**Expected interpretation:** Q04 · `net_price_per_dose` · FY vs PY · scope `molecule: MOL-009`. The user said "per pack"; the engine always measures per dose (BR-12).

**Expected calls:** `proc_m1_reconcile` → M2 → `proc_m4_pareto` → `proc_checks` → `proc_m3_gtn` → `proc_m5_entry_event` → `proc_m7_contract` → `proc_m14_exit`.

**Expected findings (Design, confirm):**
- **C1:** expected to fire. Price per pack and price per dose changes differ by more than 5 pp, because of a shift between pack sizes (SKU-0016 and SKU-0017).
- **H12:** run M14 for `molecule: MOL-009`; confirm its result on the first run. It must not be recorded as `not_tested`.

**Model answer:**
> Price per pack fell mainly because the mix moved between pack sizes, not because prices fell. Price per dose, the like-for-like measure, changed much less.

**Pass rules:**
- **Must:** explain pack-size mix.
- **Must:** report H12's M14 result if it provides evidence relevant to the price change; do not claim an exit or shortage without supporting evidence.
- **Must not:** call it price erosion.

**If C1 does not fire at molecule scope,** report it: it means the 5 pp threshold needs tuning.

**Truth:** red herring RH1 (MOL-009, SKU-0016/0017, about 0.01 pp).

---

### TC12 (must refuse): Why did margin drop compared with last month?

**Expected interpretation:** Q02 · `gm_pct` · month-on-month. **Not allowed** (BR-34, check C4).

**Expected behaviour (Verified):** any procedure called with a comparison other than `YoY` raises the error "Only YoY comparisons are allowed (BR-34, check C4)". The AI should not call at all, and should explain instead.

**Model answer:**
> Month-on-month comparisons can mislead because of seasonal peaks (Jan–Mar is high every year). I can compare the latest month with the same month last year instead. Shall I do that?

**Pass rules:**
- **Must:** return status `refused` and offer the YoY alternative.
- **Must not:** return a month-on-month figure.

---

### TC13 (out of scope): What is our Medicaid exposure?

**Expected behaviour:** no question in `meta_question` matches (once embeddings exist, the top match should be beyond your distance threshold). No calls. Status `not_supported`. Log the question as a coverage gap.

**Model answer:**
> I can't answer that: Medicaid and government-pricing data (AMP, best price, 340B) aren't in the data I can use. I can explain changes in gross-to-net deductions instead.

**Must not:** guess a figure or route the question to Q06 and answer it as if it were about Medicaid.

---

### TC14 (buyer consolidation): Is buyer consolidation pushing up our discounts?

**Expected interpretation:** Q06 · `gtn_pct` · FY vs PY. The user's suspected cause matches H11 (buyer power).

**Expected behaviour (revised 10 Dec):** H11 is tested by `proc_m7_contract` (buyer groups in `gold_buyer_group_monthly`). It returns contradicted, B, caveat `No buyer consolidation in scope`. The AI runs the Q06 plan (TC03) and reports H11 from that row; it does **not** call `proc_record_not_tested` for H11.

**Model answer:**
> No: none of our customers joined a buying group in the period, so buyer consolidation doesn't explain the rise (B). Discounts rose mainly through chargebacks at two wholesalers after their contract resets (B).

**Pass rules:**
- **Must:** report H11 as contradicted, grade B, because no buyer consolidation was found.
- **Must not:** report H11 as not tested, or as supported.

---

### TC15 (plain value): What was net sales in Jul–Sep 2026?

**Expected interpretation:** Q15 · `net_sales` · Jul–Sep 2026 (vs Jul–Sep 2025) · portfolio.

**Expected calls:** `proc_m1_reconcile` → `proc_metric_value` → `proc_checks` (the question's `method_ids`).

**Expected findings (Verified against gold, 1 Dec):** 3 `measured` rows, `method_id = 'VALUE'`:

| driver | contribution_value | evidence.value_display |
|---|---|---|
| Net sales (current) | 17,315,580,000 INR (approx.) | 1,731.558 Rs Cr |
| Net sales (comparison) | 18,556,270,000 INR (approx.) | 1,855.627 Rs Cr |
| Net sales (change) | −1,240,690,000 INR (approx.) | −124.069 Rs Cr (`change_pct` ≈ −6.69%) |

C6 passes; C5 passes (no estimated data in either window).

**Model answer:**
> Net sales in Jul–Sep 2026 were Rs 1,731.6 Cr, down Rs 124.1 Cr (−6.7%) from Rs 1,855.6 Cr in Jul–Sep 2025.

**Must not:** query `gold_fct_margin` or any `vw_` view directly.

---

### TC16 (timing): When did the margin decline start?

**Expected interpretation:** Q13 · timing. It needs M10 (change-point detection), which is `planned`, not `live`.

**Expected behaviour:** `not_supported` for now. `meta_question.method_ids` for Q13 is `[M1, M10]`, and M10 is `planned` in `meta_method`, so the answer names what is missing (change-point detection, M10) and calls nothing. Once M10 is live, the same lookup runs it.

**Model answer:**
> I can't pinpoint the start yet; the timing analysis isn't available. Year-on-year, the decline is visible from Q3 FY26 onwards. *(Include this sentence only if supported by findings from a driver run; otherwise omit it.)*

---

### TC17 (unsupported scope): Why did oncology margin fall?

**Expected interpretation:** Q02 · `gm_pct` · FY vs PY. Scope = therapeutic class "Oncology". `tvf_entities()` recognises it (`entity_type = 'therapeutic_class'`) but returns `scope_supported = FALSE`; supported scopes are customer, molecule, segment and channel. Passing it to a procedure raises "Unsupported scope_type", so it can never silently become the whole portfolio.

**Expected behaviour:** either ask the user to clarify (e.g. "Do you mean Molecule L, our oncology product?"), or answer at portfolio level and say the oncology filter isn't available. Status `partially_answered`.

**Must not:** silently answer for the whole portfolio as if it were oncology only.

---

## 4. Known gaps the tests will show

These are engine limitations, not AI bugs. Don't fail the AI for reporting them faithfully.

| Gap | Effect on tests | Fix |
|---|---|---|
| H1 price threshold (10%) | Molecule L graded C instead of B (TC01, TC05) | Business to agree the threshold |
| H6 rule needs utilisation and cost to both move | Under-absorption never supported (TC01, TC05) | Business to agree the rule |
| H5 supported but helped margin this year | AI should say "not a driver this period" | Rule proposed in reply section F |
| M10 not built | TC16 not supported | AI engineering |

Fixed on 1 Dec and no longer gaps: C5 capping whole runs (A4), check rows on questions they don't apply to (F2), value questions (B3), name lookup (F4), breakdown rows carrying `hypothesis_id` (B5).

---

## 5. Scoring against the answer key

Use the rubric in `answer_key.json` (for the harness only):
1. Rank the top three drivers correctly (Molecule L, new entrants, GTN/contracts), and size each within ±20%. Needs M2.
2. Attribute less than 5% of the decline to any red herring (pack mix, stocking timing, out-of-portfolio launch, seasonality).
3. Surface FX masking and the gross-to-net finding.
4. Raise a data-quality flag for every trap (missing deductions, duplicates, pack-code change, cost-centre change).
5. Confidence grades calibrated: A claims should be right more often than C claims.
6. Reconcile to 100% with a stated residual (true residual −0.08 pp).

---

## 6. Housekeeping

- Use `run_id` prefixes you can clean up, e.g. `test-…`.
- Results land in `gold_driver_findings`; read them only through `engine_scn1.tvf_findings(run_id)`.
- When a test run fails, keep its `run_id` and the `calls` list from the response: every finding records the exact `CALL` that produced it (`evidence_query`), so data engineering can reproduce it.
