# Scenario 1 - ANSWER KEY (internal to data engineering)

**Do not send this file, or any part of it, to AI engineering, to the agent,
or to anyone building the engine or its scoring harness.** It is the graded
answer, not reference material.

Assembled 3 Dec 2026 by moving the passages below out of the shared
documents, verbatim. Each block records where it came from, so the move is
auditable and reversible.

The authoritative key remains `out_seed42/answer_key/answer_key.json` and
`eval_scn1`. This file exists because the same facts had been written into
markdown that was already circulated.

---

## 1. Planted drivers, red herrings and data-quality traps

*Moved from `README.md` lines 30-61.* The driver-to-method column is the
most sensitive thing in the project: it hands over the mapping the engine is
supposed to discover.

## Planted drivers (FY vs PY gross-margin decline)

| ID | Driver | Target share | Seed 42 actual | Mechanism | Method expected to find it |
|---|---|---|---|---|---|
| D1a | Molecule L volume-share loss | 35% | 35.6% | Units fall after entry in Oct-25 | M2, M5 |
| D1b | Molecule L price on retained volume | 15% | 15.1% | Price decays after entry | M2, M5 |
| D2 | Price erosion in 6 ENTRY molecules | 25% | 25.5% | Price is ∝ 1/(1 + k·entrants), with entry 1–2 months before erosion and a small share loss | M4, M5, M6 |
| D3 | Gross-to-net at 2 wholesalers | 10% | 10.1% | The chargeback rate rises on the 6 ENTRY molecules at contract resets (W1 Dec-25, W2 Feb-26). List price is unchanged. | M3, M7 |
| D4 | Launch dilution | 8% | 8.0% | Launch unit cost is elevated at first and decays with age | M8 |
| D5 | Under-absorption | 7% | 6.9% | Fixed cost on Molecule L's shared line is spread over less load | M9 |
| D6 | One-off provision in run-rate | 5% | 5.0% | Inventory write-down in Mar-26, flagged `is_non_recurring = 'Y'` | M1 |
| D7 | FX tailwind (offset) | −5% | −5.0% | A weaker INR lifts INR revenue more than INR cost | M9 |
| | **Total decline** | | **5.96 pp** (64.84% → 58.88%) | Residual −0.08 pp (−1.4%) | |

**How the answer key is computed.** Every driver, and two of the red herrings, is a toggle. The generator re-runs the world for all 2ⁿ on/off combinations using *the same random draws*. It then attributes the GM change by **exact Shapley value**, which is order-independent and matches method M2. The residual is the decline left when every driver is off, which is noise and nothing else. Intensities are calibrated iteratively until each Shapley share is within 1% of its target.

## Red herrings (should attract under 5% attribution)

| ID | Trap | True contribution |
|---|---|---|
| RH1 | Pack-mix shift from 90-count to 30-count on one molecule. Price per pack "falls" about 40%, but price per tablet and margin are unchanged (Simpson's paradox). | about 0.2% |
| RH2 | Wholesaler Gamma destocks for 2 months, then restocks. | about 0% |
| RH3 | A competitor launch in `MOL-X99`, a molecule not in the portfolio. | 0 |
| RH4 | A Jan–Mar seasonal peak that appears in every year. | 0 |

## Data-quality traps (in `delivered/` only; `clean/` has none)

1. **Missing deductions:** Wholesale chargebacks, rebates and admin fees are NULL for Jan- and Feb-26, and net sales are overstated, so the sales detail no longer reconciles to the P&L.
2. **Duplicate rows:** about 0.3% of `fact_sales_monthly` rows are exact duplicates.
3. **Product-code change:** one ENTRY SKU switches to a new code partway through the period, with no mapping supplied.
4. **Restated cost centre:** `CC-1100` becomes `CC-1150` from Jun-25.


---

## 2. Benchmark shares and the H9 instruction

*Moved from `README.md` lines 79-81 and 86-87.*

- **Null worlds** (`--null`): no drivers are planted, so the engine should report "no reliable driver" in at least about 95% of seeds. On seed 42 the GM moves −0.07 pp.
- **Planted worlds over many seeds**: with `--intensities` fixed, shares vary naturally with launch timing and noise. Across seeds 0–9, D4 ranged from 1% to 13% and the others stayed within about ±2 pp. Leave out `--intensities` to calibrate every seed to exact targets.
- `bench/benchmark_summary.csv` holds the true shares for each seed, so false-discovery rate, power, sizing error and calibration can be scored.

- Some intensities are large because they compensate for these simplifications. For example, the launch cost penalty starts at about 3.4× and fades over about 7 months. You can tune them in `DEFAULT_INTENSITY` and `TARGET_SHARE`.
- Service levels carry no planted signal, so H9 should be rejected.

---

## 3. RH1 / TC11 spelled out

*Moved from `SCENARIO1_DATA_TEAM_REPLY_2.md` line 189.*

**BR-12** says always compare price per dose, never per pack, precisely so that pack-size mix stays out of price. **Check C1** exists to catch pack mix when it moves. **RH1** plants a pack-size switch that drops price per pack about 40% while price per tablet and margin are unchanged, and **TC11** tests that the engine does not fall for it.

---

## 4. The two Shapley decompositions, with planted shares

*Moved from `SCENARIO1_DATA_TEAM_REPLY_2.md` section 14, lines 223-239.*
States D4 at 8% and D5 at 7% and the cost-headwind total.

### 14. M2's split and the answer key's split are not comparable line by line

Please read this before you build the scoring harness, because as the rubric stands it will mark correct M2 output as wrong.

There are **two different Shapley decompositions** in this project:

- the **answer key** attributes over *planted driver toggles* (D1a, D1b, D2 … D7), re-running the world with the same random draws;
- **M2** attributes over *P&L components* (volume, list price, mix, GTN, unit cost, one-offs, FX).

Both are exact. They answer different questions and will not reconcile driver by driver. The clearest evidence is in the run we read today: **M2 reports `unit_cost` at +0.685, a tailwind, while the answer key plants D4 launch dilution (8%) and D5 under-absorption (7%) as roughly 0.9 points of cost headwind.** That is a sign flip and both numbers are right. The answer key holds everything else fixed per toggle; M2 measures the realised unit-cost change, which also carries scale, line loading and cost FX.

Section 5 of the test-scenario doc says: *rank the top three drivers and size each within ±20% — needs M2*. That cannot be satisfied by M2 output directly. Two ways out:

- **(a)** size drivers from the **hypothesis findings** (M3, M5, M7, M8, M9), and use M2 only for the total change, the component split and the unexplained share; or
- **(b)** build an explicit component → driver translation in the harness, and accept it is an approximation with its own error.

We prefer **(a)**. Either way §5 needs rewriting, and we will do it once you have chosen.

---

## 5. Test-case truth blocks and the scoring rubric

*Copied from `SCENARIO1_API_TEST_SCENARIOS.md` - TC01 lines 164-177, TC10
line 374, TC11 line 396, and section 5 lines 501-510. That document needs a
decision of its own before anything is removed from it; see the note at the
end of this file.*

### TC01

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

### TC10

**Truth:** red herring RH2 (CUS-W3 destocking Apr–Jul 2026, effect about 0).

### TC11

**Truth:** red herring RH1 (MOL-009, SKU-0016/0017, about 0.01 pp).

### Scoring rubric

## 5. Scoring against the answer key

Use the rubric in `answer_key.json` (for the harness only):
1. Rank the top three drivers correctly (Molecule L, new entrants, GTN/contracts), and size each within ±20%. Needs M2.
2. Attribute less than 5% of the decline to any red herring (pack mix, stocking timing, out-of-portfolio launch, seasonality).
3. Surface FX masking and the gross-to-net finding.
4. Raise a data-quality flag for every trap (missing deductions, duplicates, pack-code change, cost-centre change).
5. Confidence grades calibrated: A claims should be right more often than C claims.
6. Reconcile to 100% with a stated residual (true residual −0.08 pp).


---

## What moving these passages does and does not achieve

**Does:** stops the answer key spreading further, and makes the boundary
explicit so the next person does not paste it back.

**Does not:** un-send it. AI engineering already holds the earlier copies of
`README.md`, `SCENARIO1_API_TEST_SCENARIOS.md` and
`SCENARIO1_DATA_TEAM_REPLY_2.md`. Redacting the files here does not restore
a blind evaluation for anyone who has read them. The only remedies that do
are regenerating the world on a different seed, or accepting that this is
co-development rather than blind evaluation and scoring it as such.

**Structural point, not an accident.** Section 14 above opens *"Please read
this before you build the scoring harness"* - addressed to AI engineering.
The project as it stands asks the team building the engine to also build the
harness that grades it. While that holds, they need the key, and these
passages are a symptom rather than the disease.
