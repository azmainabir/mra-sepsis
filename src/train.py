"""Train the baseline and MRA models on one PhysioNet/CinC Challenge 2019 hospital.

Usage:
    python src/train.py --data data/training_setA --name A --out models_retrained

Writes <name>_base.txt, <name>_aug.txt, <name>_values.txt (LightGBM models) and <name>_meta.json
(variables, per-variable measurement rates and the alarm thresholds chosen on out-of-fold predictions).
"""
import argparse, json, os
import numpy as np
import lightgbm as lgb
from sklearn.model_selection import GroupKFold

import mra_lib as M
from load_challenge import load_hospital

VARIABLES = ["HR", "O2Sat", "Temp", "SBP", "MAP", "DBP", "Resp", "BaseExcess", "HCO3", "FiO2", "pH", "PaCO2",
             "SaO2", "AST", "BUN", "Alkalinephos", "Calcium", "Chloride", "Creatinine", "Bilirubin_direct",
             "Glucose", "Lactate", "Magnesium", "Phosphate", "Potassium", "Bilirubin_total", "TroponinI", "Hct",
             "Hgb", "PTT", "WBC", "Fibrinogen", "Platelets"]          # EtCO2 removed (never measured in hospital A)
N_COPIES, Q_LOW, Q_HIGH = 2, 0.1, 1.0                               # thinning augmentation


PARAMS = dict(objective="binary", learning_rate=0.05, num_leaves=31, verbose=-1, num_threads=-1)


def dataset(X, y, seed=42):
    """Binned LightGBM dataset; after this call the caller can free X."""
    ds = lgb.Dataset(X, label=y, params=dict(PARAMS, seed=seed), free_raw_data=True)
    ds.construct()
    return ds


def fit(X, y, seed=42):
    return train_ds(dataset(X, y, seed), y, seed)


def train_ds(ds, y, seed=42):
    params = dict(PARAMS, seed=seed, scale_pos_weight=(len(y) - y.sum()) / y.sum())
    return lgb.train(params, ds, num_boost_round=100)


def augmented(raw, start, pos, y, seed):
    """Original data plus N_COPIES thinned copies; keep probability q ~ U(0.1, 1) per variable and copy."""
    rng = np.random.default_rng(seed)
    n = len(pos)
    X = np.empty(((N_COPIES + 1) * n, 8 * len(VARIABLES) + 1), dtype=np.float32)   # filled in place (memory)
    M.build_features(raw, VARIABLES, start, pos, out=X[:n])
    for c in range(N_COPIES):
        q = {v: float(rng.uniform(Q_LOW, Q_HIGH)) for v in VARIABLES}
        M.build_features(M.thin(raw, VARIABLES, q, seed + 1000 + c), VARIABLES, start, pos, out=X[(c + 1) * n:(c + 2) * n])
    return X, np.tile(y, N_COPIES + 1)


def subset(raw, start, pos, rows):
    """Rows of whole patients, with start indices re-based to the subset."""
    r = {v: raw[v][rows] for v in VARIABLES}
    p = pos[rows]
    return r, np.arange(len(rows)) - p, p


def oof_threshold(df, raw, start, pos, kind, n_splits=5, n_grid=20, seed=42):
    """Alarm threshold = quantile (0.70 to 0.995, 20 values) of out-of-fold scores that maximises the utility."""
    y = df["SepsisLabel"].to_numpy()
    oof = np.zeros(len(y))
    nvv = 5 * len(VARIABLES) + 1
    for tr, va in GroupKFold(n_splits=n_splits).split(np.zeros(len(y)), y, df["PatientID"].to_numpy()):
        rt, st, pt = subset(raw, start, pos, tr)
        rv, sv, pv = subset(raw, start, pos, va)
        Xv = M.build_features(rv, VARIABLES, sv, pv)
        if kind == "aug":
            Xt, yt = augmented(rt, st, pt, y[tr], seed)
        else:
            Xt, yt = M.build_features(rt, VARIABLES, st, pt), y[tr]
        if kind == "values":
            Xt, Xv = np.ascontiguousarray(Xt[:, :nvv]), Xv[:, :nvv]
        ds = dataset(Xt, yt, seed); del Xt
        oof[va] = train_ds(ds, yt, seed).predict(Xv)
        del ds, Xv
    scorer = M.UtilityScorer(df)
    grid = np.quantile(oof, np.linspace(0.70, 0.995, n_grid))
    util = [scorer.score((oof >= t).astype(int)) for t in grid]
    return float(grid[int(np.argmax(util))]), oof


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True); ap.add_argument("--name", required=True)
    ap.add_argument("--out", default="models_retrained"); ap.add_argument("--seed", type=int, default=42)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    df, raw, start, pos = load_hospital(a.data, VARIABLES)
    y = df["SepsisLabel"].to_numpy()
    nvv = 5 * len(VARIABLES) + 1
    X = M.build_features(raw, VARIABLES, start, pos)
    fit(X, y, a.seed).save_model(f"{a.out}/{a.name}_base.txt")
    fit(X[:, :nvv], y, a.seed).save_model(f"{a.out}/{a.name}_values.txt")
    del X
    Xa, ya = augmented(raw, start, pos, y, a.seed)
    ds = dataset(Xa, ya, a.seed); del Xa
    train_ds(ds, ya, a.seed).save_model(f"{a.out}/{a.name}_aug.txt")
    del ds
    thr = {k: oof_threshold(df, raw, start, pos, k, seed=a.seed)[0] for k in ("base", "aug", "values")}
    meta = dict(variables=VARIABLES, rates=M.rates(raw, VARIABLES), threshold=thr,
                n_patients=int(df["PatientID"].nunique()), n_hours=int(len(df)))
    json.dump(meta, open(f"{a.out}/{a.name}_meta.json", "w"), indent=1)
    print(a.name, "thresholds", thr)


if __name__ == "__main__":
    main()
