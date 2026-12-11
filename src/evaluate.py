"""External evaluation of the baseline and MRA models in the other Challenge hospital.

Usage (pretrained models shipped in models/):
    python src/evaluate.py --source A --target data/training_setB --models models
    python src/evaluate.py --source B --target data/training_setA --models models

Reports AUROC, AUPRC, normalised utility and alarm rate for the baseline, augmentation only, rate alignment
only and MRA (thinning to the source hospital's per-variable rates, averaged over --draws thinning draws),
with paired patient-level bootstrap 95% CIs of the difference from the baseline.
"""
import argparse, json
import numpy as np
import lightgbm as lgb
from sklearn.metrics import roc_auc_score, average_precision_score

import mra_lib as M
from load_challenge import load_hospital


def paired_bootstrap(scorer, p0, l0, p1, l1, n_boot=1000, seed=42):
    """95% CI of (model 1 - model 0) for AUROC and utility, resampling patients."""
    rng = np.random.default_rng(seed)
    o0, o1 = scorer.per_patient(l0), scorer.per_patient(l1)
    g, y, n = scorer.patient_groups, scorer.labels, scorer.n_patients
    def util(o, pick):
        b, i = scorer.best_arr[pick].sum(), scorer.inaction_arr[pick].sum()
        return (o[pick].sum() - i) / (b - i)
    da, du = [], []
    for _ in range(n_boot):
        pick = rng.integers(0, n, n)
        rows = np.concatenate([np.arange(g[i][0], g[i][1]) for i in pick])
        if y[rows].min() == y[rows].max():
            continue
        da.append(roc_auc_score(y[rows], p1[rows]) - roc_auc_score(y[rows], p0[rows]))
        du.append(util(o1, pick) - util(o0, pick))
    return np.percentile(da, [2.5, 97.5]), np.percentile(du, [2.5, 97.5])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", required=True, help="training hospital name (A or B)")
    ap.add_argument("--target", required=True, help="folder with the other hospital's .psv files")
    ap.add_argument("--models", default="models")
    ap.add_argument("--meta", default=None, help="defaults to <models>/source_meta.json")
    ap.add_argument("--draws", type=int, default=10)
    ap.add_argument("--boot", type=int, default=1000)
    a = ap.parse_args()
    meta = json.load(open(a.meta or f"{a.models}/source_meta.json"))
    meta = meta.get(a.source, meta)
    V = meta["variables"]
    df, raw, start, pos = load_hospital(a.target, V)
    y = df["SepsisLabel"].to_numpy()
    models = {k: lgb.Booster(model_file=f"{a.models}/{a.source}_{k}.txt") for k in ("base", "aug")}
    P, _, _ = M.predict_all(raw, V, start, pos, meta["rates"], models, n_draws=a.draws)
    sc = M.UtilityScorer(df)
    th = {m: meta["threshold"][M.THRESHOLD_OF[m]] for m in M.METHODS}
    lab = {m: (P[m] >= th[m]).astype(int) for m in M.METHODS}
    print(f"{a.source} -> target: {df['PatientID'].nunique()} patients, {len(df)} hours")
    for m in M.METHODS:
        line = (f"{m:10s} AUROC {roc_auc_score(y, P[m]):.3f}  AUPRC {average_precision_score(y, P[m]):.3f}  "
                f"utility {sc.score(lab[m]):.3f}  alarm rate {lab[m].mean():.1%}")
        if m != "Baseline" and a.boot > 0:
            ca, cu = paired_bootstrap(sc, P["Baseline"], lab["Baseline"], P[m], lab[m], a.boot)
            line += f"  dAUROC 95% CI {ca[0]:+.3f} to {ca[1]:+.3f}  dUtility 95% CI {cu[0]:+.3f} to {cu[1]:+.3f}"
        print(line, flush=True)


if __name__ == "__main__":
    main()
