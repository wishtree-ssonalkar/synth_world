#!/usr/bin/env python3
r"""
Synthetic world generator — Scenario 1: US Generics Margin Erosion
==================================================================

Builds a seeded, fully synthetic US-generics business (≈60 molecules, 8 customers,
36 months at SKU x customer grain) with known, planted drivers of the final-year
gross-margin decline, plus red herrings and data-quality traps. It also computes an
exact ANSWER KEY by toggling each planted driver on/off with common random numbers
and attributing the gross-margin change by Shapley value (order-independent).

Nothing here is a claim about Dr. Reddy's. Every value is a [SYN] design parameter.

Usage
-----
  python generate_world.py --seed 42 --out ./out                 # planted world
  python generate_world.py --seed 42 --out ./out_null --null     # null world (nothing planted)
  python generate_world.py --seeds 0-99 --out ./bench --keys-only # many-seed benchmark answer keys

Planted drivers (targets, share of final-year GM decline):
  D1a Molecule L volume-share loss ...... 35%  \  D1 lenalidomide-analogue roll-off = 50%
  D1b Molecule L price on retained vol .. 15%  /
  D2  Base-portfolio erosion, 6 molecules  25%
  D3  Gross-to-net: chargebacks, 2 custs  10%
  D4  Launch dilution ...................  8%
  D5  Under-absorption (shared line) ....  7%
  D6  One-off provision in run-rate .....  5%
  D7  FX tailwind (offset) .............. -5%
"""
from __future__ import annotations

import argparse
import itertools
import json
import math
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
import pandas as pd

# ----------------------------------------------------------------------------------
# Calendar: 36 months, Oct-2023 .. Sep-2026 (ends at Q2 FY27 close)
# Prior year (PY) = months 12..23 (Oct-24..Sep-25); Final year (FY) = 24..35 (Oct-25..Sep-26)
# ----------------------------------------------------------------------------------
N_MONTHS = 36
MONTHS = pd.period_range("2023-10", periods=N_MONTHS, freq="M")
PY = slice(12, 24)
FY = slice(24, 36)

DRIVERS = ["D1a", "D1b", "D2", "D3", "D4", "D5", "D6", "D7"]
RED_HERRINGS = ["RH1", "RH2"]  # toggled in the answer key to prove ~0 attribution

TARGET_SHARE = {"D1a": 0.35, "D1b": 0.15, "D2": 0.25, "D3": 0.10,
                "D4": 0.08, "D5": 0.07, "D6": 0.05, "D7": -0.05}
TARGET_TOTAL_PP = 6.0  # total planted GM decline, percentage points (FY vs PY)

# Starting intensities (calibrated per run unless --no-calibrate)
DEFAULT_INTENSITY = {"D1a": 0.55, "D1b": 0.25, "D2": 0.35, "D3": 0.06,
                     "D4": 0.6, "D5": 1.0, "D6": 1.0, "D7": 0.06}

DRIVER_META = {
    "D1a": dict(name="Molecule L volume-share loss after generic entry", hypothesis="H1",
                methods=["M2", "M5"], nature="structural", duration="permanent (multi-year)"),
    "D1b": dict(name="Molecule L price decline on retained volume", hypothesis="H1",
                methods=["M2", "M5"], nature="structural", duration="permanent (multi-year)"),
    "D2": dict(name="Base-portfolio price erosion in 6 molecules after new entrants", hypothesis="H2",
               methods=["M4", "M5", "M6"], nature="structural", duration="persists while entrant count stays high"),
    "D3": dict(name="Gross-to-net: chargeback increase at 2 wholesalers' contract resets", hypothesis="H3/H4",
               methods=["M3", "M7"], nature="structural", duration="until next contract cycle (12-24 months)"),
    "D4": dict(name="Launch dilution while new launches ramp", hypothesis="H5",
               methods=["M8"], nature="transient", duration="fades ~6-12 months after each launch"),
    "D5": dict(name="Under-absorption of fixed cost on Molecule L's shared line", hypothesis="H6",
               methods=["M9"], nature="structural unless line is reloaded", duration="until line volume is replaced"),
    "D6": dict(name="One-off inventory provision embedded in run-rate", hypothesis="H10",
               methods=["M1"], nature="transient (one-off)", duration="single month"),
    "D7": dict(name="FX tailwind (weaker INR) masking underlying erosion", hypothesis="H7",
               methods=["M9", "M2"], nature="transient", duration="depends on USD/INR path"),
    "RH1": dict(name="Red herring: pack-size mix shift (Simpson's paradox)", hypothesis="-", methods=["M2"],
                nature="artefact", duration="-"),
    "RH2": dict(name="Red herring: wholesaler destocking/restocking timing", hypothesis="-", methods=["M7"],
                nature="artefact", duration="-"),
}


# ----------------------------------------------------------------------------------
# World structure (everything random is drawn ONCE per seed: common random numbers)
# ----------------------------------------------------------------------------------
@dataclass
class World:
    seed: int
    mol: pd.DataFrame
    sku: pd.DataFrame
    cust: pd.DataFrame
    base_units: np.ndarray      # [S, C]  packs / month at steady state
    wac: np.ndarray             # [S]     USD / pack
    mat_cost: np.ndarray        # [S]     INR / pack (materials)
    var_conv: np.ndarray        # [S]     INR / pack (variable conversion)
    fixed_rate: np.ndarray      # [S]     INR / pack (fixed conversion at baseline volume)
    usd_link: np.ndarray        # [S]     share of material cost priced in USD
    season: np.ndarray          # [M]
    noise_u: np.ndarray         # [S, C, M]
    noise_p: np.ndarray         # [S, M]
    noise_c: np.ndarray         # [S, M]
    fx_base: np.ndarray         # [M]
    cb0: np.ndarray             # [C] base chargeback rate
    rebate: np.ndarray          # [C]
    returns: np.ndarray         # [C]
    admin: np.ndarray           # [C]
    launch_month: np.ndarray    # [S] (-1 if not a launch)
    entry_months: dict = field(default_factory=dict)  # molecule_id -> list of entrant months (D2)
    L_entry: int = 24
    shared_line: str = "LN-HYD3-01"
    line_fixed_pool: float = 0.0  # INR / month on shared line at intensity 1
    line_base_units: float = 0.0
    provision_month: int = 29
    provision_sku: int = 0
    provision_base_inr: float = 0.0
    reset_month: dict = field(default_factory=dict)  # customer index -> month (D3)
    rh1_skus: tuple = (0, 0)
    rh2_cust: int = 0


def build_world(seed: int) -> World:
    rng = np.random.default_rng(seed)

    # ---- molecules --------------------------------------------------------------
    cohorts = (["L"] * 1 + ["ENTRY"] * 6 + ["MATURE"] * 20 + ["LAUNCH"] * 15 + ["TAIL"] * 18)
    classes = ["Oncology", "Cardiovascular", "CNS", "Gastro", "Anti-infective", "Diabetes",
               "Respiratory", "Pain", "Dermatology", "Urology"]
    forms = ["Tablet", "Capsule", "Injectable", "ER Tablet", "Oral Solution"]
    sites = ["IN-HYD-FTO3", "IN-VSK-FTO7", "IN-BAD-FTO9", "US-SHV-01"]
    mol_rows = []
    for i, coh in enumerate(cohorts):
        mid = f"MOL-{i + 1:03d}"
        name = "Molecule L" if coh == "L" else f"Synthamol-{i + 1:02d}"
        mol_rows.append(dict(
            molecule_id=mid, molecule_name=name, cohort=coh,
            therapeutic_class="Oncology" if coh == "L" else classes[rng.integers(len(classes))],
            dosage_form="Capsule" if coh == "L" else forms[rng.integers(len(forms))],
            exclusivity_status="Limited-volume settlement" if coh == "L" else "None",
        ))
    mol = pd.DataFrame(mol_rows)

    # launches: 5 in year 1, 4 in year 2, 6 in final year
    launch_mols = mol.index[mol.cohort == "LAUNCH"].tolist()
    lm = np.concatenate([rng.integers(2, 11, 5), rng.integers(13, 23, 4), rng.integers(24, 33, 6)])
    mol["launch_month_idx"] = -1
    mol.loc[launch_mols, "launch_month_idx"] = lm
    mol["launch_date"] = [str(MONTHS[m]) if m >= 0 else None for m in mol.launch_month_idx]

    # ---- SKUs -------------------------------------------------------------------
    # revenue weights (monthly gross USD at steady state) by cohort
    rev_by_cohort = {"L": 26e6, "ENTRY": 4.6e6, "MATURE": 1.7e6, "LAUNCH": 1.0e6, "TAIL": 0.25e6}
    gm_by_cohort = {"L": 0.90, "ENTRY": 0.66, "MATURE": 0.52, "LAUNCH": 0.52, "TAIL": 0.38}
    pack_price = {"L": 1800.0, "ENTRY": 120.0, "MATURE": 45.0, "LAUNCH": 90.0, "TAIL": 18.0}

    sku_rows, base_rev, wac, gm_t = [], [], [], []
    line_of_site = {s: [f"LN-{s.split('-')[1]}{k}-0{j}" for j in (1, 2, 3)] for k, s in enumerate(sites)}
    shared_line = "LN-HYD0-01"  # line 1 at site 0 hosts Molecule L + 5 mature molecules
    mature_idx = mol.index[mol.cohort == "MATURE"].tolist()
    on_shared = set(rng.choice(mature_idx, 5, replace=False).tolist()) | set(mol.index[mol.cohort == "L"])
    rh1_mol = [m for m in mature_idx if m not in on_shared][0]

    for i, r in mol.iterrows():
        coh = r.cohort
        n_sku = 2 if coh in ("L", "ENTRY") or i == rh1_mol else (1 if coh == "TAIL" else rng.integers(1, 3))
        if i in on_shared:
            site, line = sites[0], shared_line
        else:
            site = sites[rng.integers(len(sites))]
            line = line_of_site[site][rng.integers(1, 3)] if site == sites[0] else line_of_site[site][rng.integers(0, 3)]
        mol_rev = rev_by_cohort[coh] * rng.lognormal(0, 0.25 if coh != "L" else 0.0)
        splits = rng.dirichlet(np.ones(n_sku) * 4)
        for k in range(n_sku):
            if i == rh1_mol:
                pack = [30, 90][k]
                price = 0.9 * pack            # strictly proportional pricing -> pure pack mix
                split = [0.4, 0.6][k]
            else:
                pack = [30, 90, 100, 500][rng.integers(4)]
                price = pack_price[coh] * rng.lognormal(0, 0.2) * (pack / 90) ** 0.85
                split = splits[k]
            sku_rows.append(dict(
                sku_id=f"SKU-{len(sku_rows) + 1:04d}",
                ndc=f"55111-{rng.integers(100, 999)}-{rng.integers(10, 99)}",
                molecule_id=r.molecule_id, strength=f"{[2.5, 5, 10, 20, 25, 50][rng.integers(6)]} mg",
                pack_size=pack, site_id=site, line_id=line, valid_from=str(MONTHS[0]), valid_to=None,
                replaced_by=None,
            ))
            base_rev.append(mol_rev * split)
            wac.append(price)
            gm_t.append(gm_by_cohort[coh] if i != rh1_mol else 0.5)
    sku = pd.DataFrame(sku_rows)
    sku["mol_idx"] = sku.molecule_id.map({m: i for i, m in enumerate(mol.molecule_id)})
    sku["cohort"] = sku.mol_idx.map(mol.cohort)
    S = len(sku)
    base_rev, wac, gm_t = map(np.array, (base_rev, wac, gm_t))

    # ---- customers --------------------------------------------------------------
    cust = pd.DataFrame(dict(
        customer_id=["CUS-W1", "CUS-W2", "CUS-W3", "CUS-R1", "CUS-R2", "CUS-R3", "CUS-O1", "CUS-O2"],
        customer_name=["Wholesaler Alpha", "Wholesaler Beta", "Wholesaler Gamma", "Retail Sourcing Group A",
                       "Retail Sourcing Group B", "Retail Sourcing Group C", "Mail-order PBM", "Government / VA"],
        customer_type=["Wholesaler"] * 3 + ["Retail sourcing group"] * 3 + ["Mail order", "Government"],
        channel=["Wholesale"] * 3 + ["Direct retail"] * 3 + ["Mail order", "Government"],
    ))
    C = len(cust)
    cust_share = np.array([0.24, 0.22, 0.17, 0.11, 0.08, 0.07, 0.06, 0.05])
    mix = rng.dirichlet(cust_share * 60, size=S)              # SKU-specific customer mix
    cb0 = np.array([0.22, 0.22, 0.20, 0.00, 0.00, 0.00, 0.04, 0.08])
    rebate = np.array([0.04, 0.04, 0.035, 0.07, 0.065, 0.06, 0.05, 0.03])
    returns = np.full(C, 0.015)
    admin = np.array([0.03, 0.03, 0.03, 0.0, 0.0, 0.0, 0.01, 0.0])
    ded = (mix * (cb0 + rebate + returns + admin)).sum(1)    # avg deduction rate per SKU

    base_units = (base_rev[:, None] * mix) / wac[:, None]

    # ---- costs (INR) so that steady-state GM ≈ cohort target ---------------------
    fx0 = 83.5
    net_inr_per_pack = wac * (1 - ded) * fx0
    # launches' steady-state margin = portfolio average, so ramping launches are mix-neutral
    # unless D4 (launch dilution) is switched on -> no unplanted launch-mix effect
    is_launch = (sku.cohort == "LAUNCH").to_numpy()
    rev_w = base_units.sum(1) * net_inr_per_pack
    gm_t = np.where(is_launch, (gm_t * rev_w)[~is_launch].sum() / rev_w[~is_launch].sum(), gm_t)
    cost_per_pack = net_inr_per_pack * (1 - gm_t)
    fixed_share = np.where(sku.line_id == shared_line, 0.45, 0.15)
    fixed_rate = cost_per_pack * fixed_share
    var_conv = cost_per_pack * 0.20
    mat_cost = cost_per_pack - fixed_rate - var_conv
    usd_link = rng.uniform(0.15, 0.35, S)

    # ---- time patterns / noise ----------------------------------------------------
    m = np.arange(N_MONTHS)
    season = 1 + 0.04 * np.sin(2 * np.pi * (m - 3) / 12)   # Jan-Mar peak, both years -> cancels YoY
    noise_u = rng.lognormal(0, 0.05, (S, C, N_MONTHS))
    noise_p = rng.lognormal(0, 0.008, (S, N_MONTHS))
    noise_c = rng.lognormal(0, 0.01, (S, N_MONTHS))
    fx_base = fx0 * np.exp(np.cumsum(rng.normal(0, 0.002, N_MONTHS)) - 0)  # small, flat-ish walk

    w = World(seed=seed, mol=mol, sku=sku, cust=cust, base_units=base_units, wac=wac, mat_cost=mat_cost,
              var_conv=var_conv, fixed_rate=fixed_rate, usd_link=usd_link, season=season, noise_u=noise_u,
              noise_p=noise_p, noise_c=noise_c, fx_base=fx_base, cb0=cb0, rebate=rebate, returns=returns,
              admin=admin, launch_month=sku.mol_idx.map(mol.launch_month_idx).to_numpy())

    # D2 entrant calendar: each ENTRY molecule gets 2-3 entrants, first one in months 14-26
    for mi in mol.index[mol.cohort == "ENTRY"]:
        first = int(rng.integers(14, 27))
        n = int(rng.integers(2, 4))
        w.entry_months[mol.molecule_id[mi]] = sorted([first] + [int(first + rng.integers(2, 8)) for _ in range(n - 1)])
    w.shared_line = shared_line
    on_line = (sku.line_id == shared_line).to_numpy()
    # line load measured in standard fixed-cost terms (proxy for machine hours)
    w.line_base_units = float((base_units[on_line].sum(1) * fixed_rate[on_line]).sum())
    w.line_fixed_pool = float((fixed_rate[on_line] * base_units[on_line].sum(1)).sum())
    # D6 provision: one-off booked on a mature SKU in month 29 (Mar-26, fiscal year-end)
    w.provision_sku = int(sku.index[sku.cohort == "MATURE"][rng.integers(10)])
    w.provision_base_inr = 1.0
    w.reset_month = {0: 26, 1: 28}  # W1 resets Dec-25, W2 resets Feb-26
    rh1 = sku.index[sku.mol_idx == rh1_mol].tolist()
    w.rh1_skus = (rh1[0], rh1[1])     # (30-count, 90-count)
    w.rh2_cust = 2                     # Wholesaler Gamma destocks
    return w


# ----------------------------------------------------------------------------------
# Simulation for one driver configuration
# ----------------------------------------------------------------------------------
def simulate(w: World, on: dict, k: dict, full: bool = False):
    S, C = w.base_units.shape
    M = N_MONTHS
    m = np.arange(M)
    coh = w.sku.cohort.to_numpy()
    isL = coh == "L"
    isE = coh == "ENTRY"

    # ---------------- units ----------------
    units = w.base_units[:, :, None] * w.season[None, None, :] * w.noise_u
    # launch ramp
    lm = w.launch_month
    age = m[None, :] - lm[:, None]
    ramp = np.where(lm[:, None] < 0, 1.0, np.where(age < 0, 0.0, 1 - np.exp(-(age + 1) / 4)))
    units = units * ramp[:, None, :]

    # D1a: Molecule L share loss after generic entry
    if on.get("D1a"):
        t = np.clip(m - w.L_entry + 1, 0, None)
        f = 1 - k["D1a"] * (1 - np.exp(-t / 2.5))
        units[isL] *= f[None, None, :]

    # D2 entrant counts (also used for share loss)
    n_ent = np.zeros((S, M))
    if on.get("D2"):
        for mid, months in w.entry_months.items():
            idx = (w.sku.molecule_id == mid).to_numpy()
            for em in months:
                n_ent[idx] += np.clip((m - em) / 2.0, 0, 1)[None, :]   # effect lags entry by ~1-2 months
        units *= np.clip(1 - 0.06 * k["D2"] * n_ent, 0.2, 1)[:, None, :]   # modest share loss

    # RH1: pack mix shift 90ct -> 30ct in final year, tablet volume preserved
    if on.get("RH1"):
        s30, s90 = w.rh1_skus
        f = np.where(m >= 24, 0.45, 0.0)
        moved = units[s90] * f[None, :]
        units[s90] -= moved
        units[s30] += moved * 3.0
    # RH2: Wholesaler Gamma destocks 2 months then restocks 2 months (final year)
    if on.get("RH2"):
        g = np.ones(M); g[[30, 31]] = 0.65; g[[32, 33]] = 1.35
        units[:, w.rh2_cust, :] *= g[None, :]

    # ---------------- price (USD / pack, gross invoice) ----------------
    price = w.wac[:, None] * w.noise_p
    if on.get("D1b"):
        t = np.clip(m - w.L_entry + 1, 0, None)
        price[isL] *= (1 - k["D1b"] * (1 - np.exp(-t / 3)))[None, :]
    if on.get("D2"):
        price *= 1 / (1 + k["D2"] * n_ent)

    # ---------------- gross-to-net ----------------
    cb = np.broadcast_to(w.cb0[None, :, None], (S, C, M)).copy()
    if on.get("D3"):
        for c, rm in w.reset_month.items():
            cb[np.ix_(isE, [c], np.arange(rm, M))] += k["D3"]
    gross = units * price[:, None, :]
    chargebacks = gross * cb
    rebates = gross * w.rebate[None, :, None]
    returns = gross * w.returns[None, :, None]
    admin = gross * w.admin[None, :, None]
    net_usd = gross - chargebacks - rebates - returns - admin

    # ---------------- FX ----------------
    fx = w.fx_base.copy()
    if on.get("D7"):
        fx = fx * (1 + k["D7"] * np.clip((m - 23) / 12, 0, 1))
    net_inr = net_usd * fx[None, None, :]

    # ---------------- COGS (INR / pack) ----------------
    fx_ratio = fx / w.fx_base[0]
    mat = w.mat_cost[:, None] * ((1 - w.usd_link)[:, None] + w.usd_link[:, None] * fx_ratio[None, :]) * w.noise_c
    var = w.var_conv[:, None] * w.noise_c
    fixed = np.repeat(w.fixed_rate[:, None], M, axis=1)
    # D4: launch yield/scale penalty decaying with age
    if on.get("D4"):
        pen = np.where((lm[:, None] >= 0) & (age >= 0), 1 + k["D4"] * np.exp(-np.clip(age, 0, None) / 7), 1.0)
        mat, var = mat * pen, var * pen
    # D5: shared-line fixed pool is truly fixed -> per-pack cost rises as volume falls
    on_line = (w.sku.line_id == w.shared_line).to_numpy()
    units_sm = units.sum(1)                                   # [S, M]
    if on.get("D5"):
        # Off: fixed conversion flexes with volume (constant per pack).
        # On: a share k of it is a fixed monthly pool, so per-pack cost scales with
        #     baseline line volume / actual line volume (k may exceed 1 = larger pool).
        line_units = (units_sm[on_line] * w.fixed_rate[on_line, None]).sum(0)   # load in std-hours proxy
        absorb = w.line_base_units / np.maximum(line_units, 1)            # [M]
        fixed[on_line] = w.fixed_rate[on_line, None] * (1 + k["D5"] * (absorb[None, :] - 1))
    unit_cost = mat + var + fixed                              # [S, M]
    cogs_inr = units_sm * unit_cost
    provision = np.zeros((S, M))
    if on.get("D6"):
        provision[w.provision_sku, w.provision_month] = k["D6"] * w._prov_scale
    cogs_total = cogs_inr + provision

    net_sm = net_inr.sum(1)
    def gm(sl):
        n = net_sm[:, sl].sum(); c = cogs_total[:, sl].sum()
        return (n - c) / n
    gm_py, gm_fy = gm(PY), gm(FY)
    out = dict(gm_py=gm_py, gm_fy=gm_fy, decline_pp=(gm_py - gm_fy) * 100)
    if full:
        out.update(units=units, price=price, gross=gross, chargebacks=chargebacks, rebates=rebates,
                   returns=returns, admin=admin, net_usd=net_usd, fx=fx, net_inr=net_inr, mat=mat, var=var,
                   fixed=fixed, unit_cost=unit_cost, cogs_inr=cogs_inr, provision=provision, n_ent=n_ent,
                   units_sm=units_sm)
    return out


# ----------------------------------------------------------------------------------
# Shapley attribution over driver toggles (exact, all 2^n subsets)
# ----------------------------------------------------------------------------------
def shapley(w: World, players: list, k: dict, always_on: dict | None = None):
    always_on = always_on or {}
    n = len(players)
    v = {}
    for mask in range(1 << n):
        on = dict(always_on)
        on.update({p: bool(mask >> i & 1) for i, p in enumerate(players)})
        v[mask] = simulate(w, on, k)["decline_pp"]
    phi = {}
    fact = math.factorial
    for i, p in enumerate(players):
        tot = 0.0
        for mask in range(1 << n):
            if mask >> i & 1:
                continue
            s = bin(mask).count("1")
            wgt = fact(s) * fact(n - s - 1) / fact(n)
            tot += wgt * (v[mask | (1 << i)] - v[mask])
        phi[p] = tot
    return phi, v[0], v[(1 << n) - 1]


def calibrate(w: World, k: dict, iters: int = 12, tol: float = 0.01, verbose: bool = True):
    on_rh = {"RH1": True, "RH2": True}
    for it in range(iters):
        phi, base, full = shapley(w, DRIVERS, k, on_rh)
        err = max(abs(phi[d] - TARGET_SHARE[d] * TARGET_TOTAL_PP) / TARGET_TOTAL_PP for d in DRIVERS)
        if verbose:
            print(f"  calib iter {it}: total={full:.2f}pp  max|share err|={err:.3%}")
        if err < tol:
            break
        for d in DRIVERS:
            tgt = TARGET_SHARE[d] * TARGET_TOTAL_PP
            if abs(phi[d]) < 1e-9 or np.sign(phi[d]) != np.sign(tgt):
                k[d] *= 1.5
                continue
            ratio = tgt / phi[d]
            k[d] *= ratio ** 0.85
        k["D1a"] = min(k["D1a"], 0.92)
        k["D1b"] = min(k["D1b"], 0.80)
        k["D5"] = min(k["D5"], 4.0)
    return k


# ----------------------------------------------------------------------------------
# Table builders
# ----------------------------------------------------------------------------------
def build_tables(w: World, r: dict, on: dict, k: dict, rng: np.random.Generator):
    S, C, M = r["units"].shape
    sku, cust, mol = w.sku, w.cust, w.mol
    month_str = np.array([str(p) for p in MONTHS])
    si, ci, mi = np.meshgrid(np.arange(S), np.arange(C), np.arange(M), indexing="ij")
    si, ci, mi = si.ravel(), ci.ravel(), mi.ravel()

    def flat(a):
        return a.ravel()

    fact_sales = pd.DataFrame(dict(
        month=month_str[mi], sku_id=sku.sku_id.to_numpy()[si], customer_id=cust.customer_id.to_numpy()[ci],
        channel=cust.channel.to_numpy()[ci],
        units=np.round(flat(r["units"])).astype(int),
        gross_price_usd=np.round(r["price"][si, mi], 4),
        gross_sales_usd=flat(r["gross"]), chargebacks_usd=flat(r["chargebacks"]), rebates_usd=flat(r["rebates"]),
        returns_usd=flat(r["returns"]), admin_fees_usd=flat(r["admin"]), net_sales_usd=flat(r["net_usd"]),
        fx_usd_inr=r["fx"][mi], net_sales_inr=flat(r["net_inr"]),
    ))
    fact_sales = fact_sales[fact_sales.units > 0].reset_index(drop=True)
    money = [c for c in fact_sales.columns if c.endswith("_usd") or c.endswith("_inr")]
    fact_sales[money] = fact_sales[money].round(2)

    # COGS: month x sku x site
    s2, m2 = np.meshgrid(np.arange(S), np.arange(M), indexing="ij")
    s2, m2 = s2.ravel(), m2.ravel()
    cost_centre = np.array([f"CC-{1000 + 100 * ['IN-HYD-FTO3', 'IN-VSK-FTO7', 'IN-BAD-FTO9', 'US-SHV-01'].index(s)}"
                            for s in sku.site_id])
    std_cost = (w.mat_cost + w.var_conv + w.fixed_rate)
    fact_cogs = pd.DataFrame(dict(
        month=month_str[m2], sku_id=sku.sku_id.to_numpy()[s2], site_id=sku.site_id.to_numpy()[s2],
        line_id=sku.line_id.to_numpy()[s2], cost_centre=cost_centre[s2],
        units_produced=np.round(r["units_sm"][s2, m2]).astype(int),
        std_cost_per_unit_inr=std_cost[s2],
        actual_material_per_unit_inr=r["mat"][s2, m2], actual_var_conv_per_unit_inr=r["var"][s2, m2],
        actual_fixed_conv_per_unit_inr=r["fixed"][s2, m2], actual_cost_per_unit_inr=r["unit_cost"][s2, m2],
        cogs_inr=r["cogs_inr"][s2, m2],
    ))
    fact_cogs["cost_variance_inr"] = (fact_cogs.actual_cost_per_unit_inr - fact_cogs.std_cost_per_unit_inr) * fact_cogs.units_produced
    fact_cogs = fact_cogs[fact_cogs.units_produced > 0].reset_index(drop=True)
    num = [c for c in fact_cogs.columns if c.endswith("_inr")]
    fact_cogs[num] = fact_cogs[num].round(2)

    # Utilisation: month x site x line
    lines = sku.line_id.unique()
    util_rows = []
    for ln in lines:
        on_l = (sku.line_id == ln).to_numpy()
        prod = r["units_sm"][on_l].sum(0)
        cap = w.base_units[on_l].sum() * 1.25
        for mm in range(M):
            util_rows.append(dict(month=month_str[mm], site_id=sku.site_id[on_l].iloc[0], line_id=ln,
                                  capacity_units=round(cap), produced_units=round(prod[mm]),
                                  utilisation_pct=round(100 * prod[mm] / cap, 2),
                                  yield_pct=round(float(np.clip(rng.normal(97.5, 0.6), 94, 99.5)), 2)))
    fact_util = pd.DataFrame(util_rows)

    # Provisions ledger: routine provisions every month + the planted one-off
    prov_rows = []
    for mm in range(M):
        for s in rng.choice(S, 3, replace=False):
            prov_rows.append(dict(month=month_str[mm], sku_id=sku.sku_id[s], provision_type="Routine expiry reserve",
                                  amount_inr=round(float(rng.uniform(0.5e6, 2e6)), 2), is_non_recurring="N",
                                  posted_to="COGS - inventory reserve"))
    if on.get("D6"):
        prov_rows.append(dict(month=month_str[w.provision_month], sku_id=sku.sku_id[w.provision_sku],
                              provision_type="Inventory write-down - batch quality hold",
                              amount_inr=round(float(r["provision"].sum()), 2), is_non_recurring="Y",
                              posted_to="COGS - inventory reserve"))
    fact_prov = pd.DataFrame(prov_rows)
    # routine reserves are already inside unit cost; only the flagged one-off is incremental
    fact_prov["included_in_unit_cost"] = np.where(fact_prov.is_non_recurring == "Y", "N", "Y")

    # Service levels: no planted driver (H9 should be rejected)
    fs = fact_sales[["month", "sku_id", "customer_id", "units"]].copy()
    fs["fill_rate_pct"] = np.clip(rng.normal(97.2, 1.2, len(fs)), 88, 100).round(2)
    fs["units_ordered"] = np.round(fs.units / (fs.fill_rate_pct / 100)).astype(int)
    fs["backorder_units"] = fs.units_ordered - fs.units
    fact_service = fs.rename(columns={"units": "units_shipped"})

    # Contracts / tender calendar
    con_rows = []
    for c in range(C):
        for yr_start in (0, 12, 24):
            start = yr_start + int(rng.integers(0, 6))
            reset = w.reset_month.get(c) if (c in w.reset_month and yr_start == 24) else None
            con_rows.append(dict(
                contract_id=f"CON-{cust.customer_id[c][-2:]}-{start:02d}", customer_id=cust.customer_id[c],
                start_month=month_str[min(reset if reset is not None else start, M - 1)],
                term_months=12 if c >= 3 else 24,
                scope="Full portfolio",
                chargeback_terms_change=("Higher contract-price differential on 6 multi-source molecules"
                                         if (reset is not None and on.get("D3")) else "No material change"),
                event_type="Renewal / reset" if reset is not None else "Renewal",
            ))
    contracts = pd.DataFrame(con_rows).drop_duplicates("contract_id")

    # External: competitor events (includes D2 entries, Molecule L entry, and a spurious event)
    ev = []
    comps = ["Competitor A", "Competitor B", "Competitor C", "Competitor D", "Competitor E", "Competitor F"]
    if on.get("D2"):
        for mid, months in w.entry_months.items():
            for j, em in enumerate(months):
                ev.append(dict(molecule_id=mid, molecule_in_portfolio=True, event_type="ANDA approval",
                               event_month=month_str[max(em - 2, 0)], competitor=comps[j % 6]))
                ev.append(dict(molecule_id=mid, molecule_in_portfolio=True, event_type="Launch",
                               event_month=month_str[em], competitor=comps[j % 6]))
    if on.get("D1a") or on.get("D1b"):
        lid = mol.molecule_id[mol.cohort == "L"].iloc[0]
        for j, em in enumerate([w.L_entry, w.L_entry + 1, w.L_entry + 3]):
            ev.append(dict(molecule_id=lid, molecule_in_portfolio=True, event_type="Launch (volume limit lifted)",
                           event_month=month_str[em], competitor=comps[j]))
    # background noise events on mature molecules (no price effect planted)
    for _ in range(8):
        mid = mol.molecule_id[rng.choice(mol.index[mol.cohort == "MATURE"])]
        ev.append(dict(molecule_id=mid, molecule_in_portfolio=True, event_type="ANDA approval",
                       event_month=month_str[rng.integers(0, M)], competitor=comps[rng.integers(6)]))
    # spurious: entry in molecule we don't sell, timed with a visible portfolio dip
    ev.append(dict(molecule_id="MOL-X99", molecule_in_portfolio=False, event_type="Launch",
                   event_month=month_str[30], competitor="Competitor G"))
    ext_events = pd.DataFrame(ev).sort_values(["event_month", "molecule_id"]).reset_index(drop=True)

    ext_fx = pd.DataFrame(dict(month=month_str, usd_inr=np.round(r["fx"], 4)))

    # External: market panel per molecule (NADAC-like price index, competitors, share)
    mk = []
    base_comp = rng.integers(4, 11, len(mol))
    for i, mr in mol.iterrows():
        idx = (sku.mol_idx == i).to_numpy()
        our_units = r["units"][idx].sum((0, 1))
        p_idx = (r["price"][idx].mean(0) / w.wac[idx].mean())
        n_c = base_comp[i] + r["n_ent"][idx].max(0) if idx.any() else base_comp[i]
        if mr.cohort == "L":
            n_c = 1 + (np.arange(M) >= w.L_entry) * 3 if (on.get("D1a") or on.get("D1b")) else np.ones(M)
        mkt_units = np.where(our_units > 0, our_units / np.clip(0.35 - 0.02 * (n_c - base_comp[i]), 0.1, 0.9), 0)
        for mm in range(M):
            mk.append(dict(month=month_str[mm], molecule_id=mr.molecule_id,
                           n_competitors=int(round(n_c[mm])) if np.ndim(n_c) else int(n_c),
                           market_price_index=round(float(p_idx[mm] * rng.lognormal(0, 0.01)), 4),
                           market_units=round(float(mkt_units[mm] * rng.lognormal(0, 0.03))),
                           our_share_pct=round(float(100 * our_units[mm] / mkt_units[mm]), 2) if mkt_units[mm] > 0 else None))
    ext_market = pd.DataFrame(mk)

    # External: drug shortage list per molecule x month (FDA-list-like). No planted shortage (H12 should be rejected)
    ext_shortage = ext_market[["month", "molecule_id"]].copy()
    ext_shortage["on_shortage_list"] = False
    ext_buyer_group = pd.DataFrame([(m, c) for m in month_str for c in cust.customer_id], columns=["month", "customer_id"])
    ext_buyer_group["buyer_group_id"] = ext_buyer_group.customer_id  # no consolidation
    ext_business_unit = pd.DataFrame(dict(month=month_str, business_unit="Rest of company",
                                          net_sales_inr=4.0e9, gross_profit_inr=1.4e9))  # flat YoY

    # Deterministic P&L (what the existing tool shows) — month level, from clean ledger
    pnl = pd.DataFrame(dict(month=month_str,
                            gross_sales_inr=(r["gross"].sum((0, 1)) * r["fx"]),
                            deductions_inr=((r["gross"] - r["net_usd"]).sum((0, 1)) * r["fx"]),
                            net_sales_inr=r["net_inr"].sum((0, 1)),
                            cogs_inr=r["cogs_inr"].sum(0), provisions_one_off_inr=r["provision"].sum(0)))
    pnl["gross_profit_inr"] = pnl.net_sales_inr - pnl.cogs_inr - pnl.provisions_one_off_inr
    pnl["gross_margin_pct"] = 100 * pnl.gross_profit_inr / pnl.net_sales_inr
    pnl = pnl.round(2)

    dim_mol = mol.drop(columns=["launch_month_idx"]).copy()
    dim_mol["cohort_hidden"] = dim_mol.pop("cohort")  # answer-key field; dropped from delivered data
    dim_sku = sku.drop(columns=["mol_idx", "cohort"]).copy()

    return dict(dim_molecule=dim_mol, dim_sku=dim_sku, dim_customer=cust, fact_sales_monthly=fact_sales,
                fact_cogs_monthly=fact_cogs, fact_utilisation_monthly=fact_util, fact_provisions=fact_prov,
                fact_service_monthly=fact_service, dim_contract_calendar=contracts,
                ext_competitor_events=ext_events, ext_fx_monthly=ext_fx, ext_market_monthly=ext_market,
                ext_shortage_monthly=ext_shortage, ext_buyer_group_monthly=ext_buyer_group,
                ext_business_unit_monthly=ext_business_unit,
                pnl_us_generics_monthly=pnl)


# ----------------------------------------------------------------------------------
# Data-quality traps (applied to the DELIVERED copy only; answer key uses clean data)
# ----------------------------------------------------------------------------------
def apply_dq_traps(t: dict, w: World, rng: np.random.Generator):
    traps = []
    fs = t["fact_sales_monthly"].copy()
    # 1. Missing deductions for two months at wholesale (accrual not yet posted -> net overstated)
    miss_months = [str(MONTHS[27]), str(MONTHS[28])]
    mask = fs.month.isin(miss_months) & (fs.channel == "Wholesale")
    for c in ["chargebacks_usd", "rebates_usd", "admin_fees_usd"]:
        fs.loc[mask, c] = np.nan
    fs.loc[mask, "net_sales_usd"] = fs.loc[mask, "gross_sales_usd"] - fs.loc[mask, "returns_usd"]
    fs.loc[mask, "net_sales_inr"] = (fs.loc[mask, "net_sales_usd"] * fs.loc[mask, "fx_usd_inr"]).round(2)
    traps.append(dict(trap="missing_deductions", table="fact_sales_monthly", months=miss_months,
                      detail="Chargebacks/rebates/admin fees NULL for Wholesale; net_sales = gross - returns "
                             "(overstated). Sales detail will not reconcile to pnl_us_generics_monthly."))
    # 2. Duplicated rows (~0.3%)
    dup = fs.sample(frac=0.003, random_state=int(rng.integers(1e9)))
    fs = pd.concat([fs, dup]).sort_values(["month", "sku_id", "customer_id"]).reset_index(drop=True)
    traps.append(dict(trap="duplicate_rows", table="fact_sales_monthly", n_rows=int(len(dup)),
                      detail="Exact duplicate rows inserted."))
    # 3. Product-code change mid-period for one ENTRY SKU (NDC change)
    sk = t["dim_sku"].copy()
    target_idx = w.sku.index[w.sku.cohort == "ENTRY"][0]
    old = sk.loc[target_idx, "sku_id"]; new = old + "-B"
    cut = str(MONTHS[22])
    fs.loc[(fs.sku_id == old) & (fs.month >= cut), "sku_id"] = new
    sk.loc[target_idx, "valid_to"] = str(MONTHS[21])
    new_row = sk.loc[target_idx].copy(); new_row["sku_id"] = new; new_row["ndc"] = new_row["ndc"][:-2] + "77"
    new_row["valid_from"] = cut; new_row["valid_to"] = None
    sk = pd.concat([sk, new_row.to_frame().T], ignore_index=True)   # replaced_by left blank on purpose
    t["fact_cogs_monthly"].loc[(t["fact_cogs_monthly"].sku_id == old) &
                               (t["fact_cogs_monthly"].month >= cut), "sku_id"] = new
    traps.append(dict(trap="product_code_change", table="dim_sku/fact_*", old_sku=old, new_sku=new,
                      from_month=cut, detail="New SKU code mid-period; no explicit mapping provided."))
    # 4. Restated cost centre for one site from month 20
    fc = t["fact_cogs_monthly"]
    cut_cc = str(MONTHS[20])
    fc.loc[(fc.cost_centre == "CC-1100") & (fc.month >= cut_cc), "cost_centre"] = "CC-1150"
    traps.append(dict(trap="restated_cost_centre", table="fact_cogs_monthly", old="CC-1100", new="CC-1150",
                      from_month=cut_cc, detail="Cost centre renumbered; same site and lines."))
    t["fact_sales_monthly"] = fs
    t["dim_sku"] = sk
    # hide answer-key field from delivered molecule master
    t["dim_molecule"] = t["dim_molecule"].drop(columns=["cohort_hidden"])
    return t, traps


# ----------------------------------------------------------------------------------
# Answer key
# ----------------------------------------------------------------------------------
def build_answer_key(w, k, on, phi_all, base, full, r_full, null):
    total = full
    planted = {d: phi_all.get(d, 0.0) for d in DRIVERS + RED_HERRINGS}
    key = dict(
        seed=w.seed, world="null" if null else "planted",
        periods=dict(prior_year=f"{MONTHS[12]}..{MONTHS[23]}", final_year=f"{MONTHS[24]}..{MONTHS[35]}"),
        gm_prior_year_pct=round(r_full["gm_py"] * 100, 3), gm_final_year_pct=round(r_full["gm_fy"] * 100, 3),
        gm_decline_pp=round(total, 3),
        residual_pp=round(base, 3),
        residual_share=round(base / total, 4) if abs(total) > 1e-9 else None,
        attribution_method="Exact Shapley value over driver toggles (2^n worlds, common random numbers)",
        intensities={d: round(float(k[d]), 5) for d in DRIVERS},
        drivers=[],
        red_herrings_and_traps=dict(
            RH1=dict(**DRIVER_META["RH1"], molecule_id=w.sku.molecule_id[w.rh1_skus[0]],
                     skus=[w.sku.sku_id[w.rh1_skus[0]], w.sku.sku_id[w.rh1_skus[1]]],
                     contribution_pp=round(planted["RH1"], 4)),
            RH2=dict(**DRIVER_META["RH2"], customer_id=w.cust.customer_id[w.rh2_cust],
                     months=[str(MONTHS[i]) for i in (30, 31, 32, 33)], contribution_pp=round(planted["RH2"], 4)),
            RH3=dict(name="Red herring: competitor launch in a molecule not in portfolio", molecule_id="MOL-X99",
                     month=str(MONTHS[30]), contribution_pp=0.0),
            RH4=dict(name="Red herring: seasonality (Jan-Mar peak) present in every year", contribution_pp=0.0),
        ),
    )
    for d in DRIVERS:
        if null:
            continue
        rec = dict(id=d, **DRIVER_META[d], contribution_pp=round(planted[d], 4),
                   share_of_decline=round(planted[d] / total, 4), target_share=TARGET_SHARE[d])
        if d in ("D1a", "D1b"):
            rec["molecule_id"] = w.mol.molecule_id[w.mol.cohort == "L"].iloc[0]
            rec["entry_month"] = str(MONTHS[w.L_entry])
        if d == "D2":
            rec["molecules"] = {mid: [str(MONTHS[e]) for e in ms] for mid, ms in w.entry_months.items()}
        if d == "D3":
            rec["customers"] = {w.cust.customer_id[c]: str(MONTHS[m]) for c, m in w.reset_month.items()}
            rec["molecules"] = list(w.entry_months.keys())
            rec["chargeback_rate_increase_pp"] = round(k["D3"] * 100, 2)
        if d == "D4":
            lm = w.mol[w.mol.launch_month_idx >= 0]
            rec["launches"] = {r.molecule_id: str(MONTHS[r.launch_month_idx]) for r in lm.itertuples()}
        if d == "D5":
            rec["line_id"] = w.shared_line
        if d == "D6":
            rec["month"] = str(MONTHS[w.provision_month]); rec["sku_id"] = w.sku.sku_id[w.provision_sku]
        if d == "D7":
            rec["inr_depreciation_final_year_pct"] = round(k["D7"] * 100, 2)
        key["drivers"].append(rec)
    # D1 roll-up
    if not null:
        key["rollups"] = dict(D1_total_share=round((planted["D1a"] + planted["D1b"]) / total, 4))
    key["grading_rubric"] = [
        "Rank top 3 drivers correctly (D1, D2, D3 by share) and size each within ±20% relative",
        "Attribute <5% of the decline to any red herring (RH1-RH4)",
        "Surface D7 FX masking and D3 gross-to-net finding (the 'aha')",
        "Raise data-quality flags for every trap in dq_traps",
        "Confidence grades calibrated (A-grade claims right more often than C-grade)",
        "Reconcile to 100% with a stated residual (true residual given above)",
    ]
    return key


# ----------------------------------------------------------------------------------
def run(seed: int, out: Path | None, null: bool, calibrate_flag: bool, k_override: dict | None,
        keys_only: bool, verbose: bool = True):
    w = build_world(seed)
    # scale for the D6 provision: 1.0 intensity = 1% of final-year net sales (INR)
    probe = simulate(w, {}, DEFAULT_INTENSITY, full=True)
    w._prov_scale = 0.01 * probe["net_inr"][:, :, FY].sum()

    k = dict(k_override or DEFAULT_INTENSITY)
    if null:
        on = {d: False for d in DRIVERS} | {"RH1": True, "RH2": True}
    else:
        if calibrate_flag:
            if verbose:
                print(f"[seed {seed}] calibrating driver intensities to target shares...")
            k = calibrate(w, k, verbose=verbose)
        on = {d: True for d in DRIVERS} | {"RH1": True, "RH2": True}

    # answer key: exact Shapley over all active players (drivers + red herrings)
    players = [p for p in DRIVERS + RED_HERRINGS if on.get(p)]
    phi, base, full = shapley(w, players, k)
    r = simulate(w, on, k, full=True)
    key = build_answer_key(w, k, on, phi, base, full, r, null)

    if verbose:
        print(f"[seed {seed}] GM PY {key['gm_prior_year_pct']:.2f}%  FY {key['gm_final_year_pct']:.2f}%  "
              f"decline {key['gm_decline_pp']:.2f}pp  residual {key['residual_pp']:+.3f}pp")
        for d in key["drivers"]:
            print(f"    {d['id']:4s} {d['share_of_decline']:+7.1%}  (target {d['target_share']:+.0%})  {d['name']}")
        for rh in ("RH1", "RH2"):
            c = key["red_herrings_and_traps"][rh]["contribution_pp"]
            print(f"    {rh:4s} {c / full:+7.2%}  {DRIVER_META[rh]['name']}")

    if out is None:
        return key
    out.mkdir(parents=True, exist_ok=True)
    if keys_only:
        (out / f"answer_key_seed{seed}.json").write_text(json.dumps(key, indent=2))
        return key

    rng = np.random.default_rng(seed + 10_000)
    tables = build_tables(w, r, on, k, rng)
    clean_dir = out / "clean"; data_dir = out / "delivered"; key_dir = out / "answer_key"
    for d in (clean_dir, data_dir, key_dir):
        d.mkdir(parents=True, exist_ok=True)
    for name, df in tables.items():
        df.to_parquet(clean_dir / f"{name}.parquet", index=False)
    delivered, traps = apply_dq_traps({n: df.copy() for n, df in tables.items()}, w, rng)
    for name, df in delivered.items():
        df.to_parquet(data_dir / f"{name}.parquet", index=False)
        df.to_csv(data_dir / f"{name}.csv", index=False)
    key["dq_traps"] = traps
    # hidden cohort labels for grading
    tables["dim_molecule"][["molecule_id", "molecule_name", "cohort_hidden"]].to_csv(
        key_dir / "molecule_cohorts.csv", index=False)
    (key_dir / "answer_key.json").write_text(json.dumps(key, indent=2))
    if verbose:
        print(f"[seed {seed}] wrote {len(tables)} tables to {out}")
    return key


def parse_seeds(s: str):
    if "-" in s:
        a, b = s.split("-"); return list(range(int(a), int(b) + 1))
    return [int(x) for x in s.split(",")]


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--seeds", type=str, help="e.g. 0-99 or 1,2,3 (benchmark mode)")
    ap.add_argument("--out", type=Path, default=Path("out"))
    ap.add_argument("--null", action="store_true", help="null world: no planted drivers")
    ap.add_argument("--no-calibrate", action="store_true", help="use intensities as-is (faster)")
    ap.add_argument("--intensities", type=Path, help="JSON of driver intensities to reuse across seeds")
    ap.add_argument("--keys-only", action="store_true", help="write only answer keys (benchmarking)")
    a = ap.parse_args()

    k_over = json.loads(a.intensities.read_text()) if a.intensities else None
    if a.seeds:
        rows = []
        for s in parse_seeds(a.seeds):
            key = run(s, a.out / f"seed_{s:03d}" if not a.keys_only else a.out, a.null,
                      calibrate_flag=not a.no_calibrate and k_over is None, k_override=k_over,
                      keys_only=a.keys_only, verbose=False)
            row = dict(seed=s, decline_pp=key["gm_decline_pp"], residual_pp=key["residual_pp"])
            row.update({d["id"]: d["share_of_decline"] for d in key["drivers"]})
            rows.append(row); print(row)
        a.out.mkdir(parents=True, exist_ok=True)
        pd.DataFrame(rows).to_csv(a.out / "benchmark_summary.csv", index=False)
    else:
        key = run(a.seed, a.out, a.null, calibrate_flag=not a.no_calibrate and k_over is None,
                  k_override=k_over, keys_only=a.keys_only)
        if not a.null:
            (a.out / "answer_key" / "intensities.json").write_text(json.dumps(key["intensities"], indent=2)) \
                if not a.keys_only else None
