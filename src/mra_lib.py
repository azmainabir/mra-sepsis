"""mra_lib.py: Measurement-Rate Alignment (MRA) core functions.

Hourly feature construction (values and observation features, 6-hour look-back), measurement rates,
random and patient-keyed (hash) thinning, label-free keep probabilities k_v = min(1, r_source / r_target),
the official PhysioNet/CinC 2019 utility (via evaluate_sepsis_score.py) and aggregate-only evaluation
helpers used for the external validation in eICU."""
import numpy as np
import evaluate_sepsis_score as official_eval

LOOKBACK = 6

def feature_names(variables):
    vals = [f"{v}_{s}" for v in variables for s in ("last", "mean", "min", "max", "slope")] + ["ShockIndex"]
    obs = [f"{v}_{s}" for v in variables for s in ("measured_now", "count_window", "hours_since")]
    return vals, obs



def build_features(raw, variables, start, pos, out=None):
    """Feature matrix [values | observation] (float32) from raw events."""
    n = len(pos)
    ar = np.arange(n)
    nvv = 5 * len(variables) + 1
    if out is None:
        out = np.empty((n, nvv + 3 * len(variables)), dtype=np.float32)
    vals = out[:, :nvv]; obs = out[:, nvv:]                # views: written in place
    last_of = {}
    for i, v in enumerate(variables):
        r = raw[v]
        meas = ~np.isnan(r)
        idx = np.maximum.accumulate(np.where(meas, ar, -1))
        seen = idx >= start                                   # measured at least once in THIS patient
        last = np.where(seen, r[np.maximum(idx, 0)], np.nan).astype(np.float32)
        last_of[v] = last
        s = np.zeros(n, dtype=np.float64); c = np.zeros(n, dtype=np.float64)
        mn = np.full(n, np.inf, dtype=np.float32); mx = np.full(n, -np.inf, dtype=np.float32)
        cnt = np.zeros(n, dtype=np.float32)
        lag5 = None
        for k in range(LOOKBACK):
            ok = pos >= k
            src = np.maximum(ar - k, 0)
            lv = np.where(ok, last[src], np.nan)
            good = ~np.isnan(lv)
            s += np.where(good, lv, 0.0); c += good
            mn = np.where(good, np.minimum(mn, lv), mn); mx = np.where(good, np.maximum(mx, lv), mx)
            cnt += np.where(ok, meas[src], False)
            if k == LOOKBACK - 1:
                lag5 = lv
        has = c > 0
        slope = (last - lag5) / LOOKBACK
        vals[:, 5 * i + 0] = last
        vals[:, 5 * i + 1] = np.where(has, s / np.maximum(c, 1), np.nan)
        vals[:, 5 * i + 2] = np.where(has, mn, np.nan)
        vals[:, 5 * i + 3] = np.where(has, mx, np.nan)
        vals[:, 5 * i + 4] = np.where(np.isnan(slope), 0.0, slope)
        obs[:, 3 * i + 0] = meas
        obs[:, 3 * i + 1] = cnt
        obs[:, 3 * i + 2] = np.where(seen, ar - idx, 999.0)
    hr, sbp = last_of["HR"], last_of["SBP"]
    with np.errstate(divide="ignore", invalid="ignore"):
        vals[:, -1] = np.where((sbp > 0) & ~np.isnan(sbp) & ~np.isnan(hr), hr / sbp, np.nan)
    return out



def rates(raw, variables):
    """Measurement events per patient-hour for each variable (an aggregate, label-free statistic)."""
    return {v: float((~np.isnan(raw[v])).mean()) for v in variables}



def thin(raw, variables, keep_prob, seed):
    """Randomly drop measurement events: each event of variable v is kept with probability keep_prob[v]."""
    rng = np.random.default_rng(seed)
    out = {}
    for v in variables:
        q = keep_prob.get(v, 1.0)
        r = raw[v]
        if q >= 1.0:
            out[v] = r
        else:
            r2 = r.copy()
            drop = (~np.isnan(r)) & (rng.random(len(r)) >= q)
            r2[drop] = np.nan
            out[v] = r2
    return out



def keep_probs(rate_from, rate_to, variables):
    """Keep probability so that the thinned rate of 'from' equals the rate of 'to' (never above 1)."""
    return {v: min(1.0, rate_to[v] / rate_from[v]) if rate_from[v] > 0 else 1.0 for v in variables}




class UtilityScorer:
    """
    Exact evaluator using the official PhysioNet 2019 evaluate_sepsis_score functions.
    Pre-caches patient row indices, optimal utility, and inaction utility.
    """
    def __init__(self, df):
        pids = df["PatientID"].values
        _, first_indices = np.unique(pids, return_index=True)
        starts = np.sort(first_indices)
        ends = np.append(starts[1:], len(pids))
        
        self.patient_groups = list(zip(starts, ends))
        self.labels = df["SepsisLabel"].values.astype(int)
        self.n_patients = len(self.patient_groups)
        
        self.best_arr = np.zeros(self.n_patients, dtype=np.float64)
        self.inaction_arr = np.zeros(self.n_patients, dtype=np.float64)
        
        for i, (st, en) in enumerate(self.patient_groups):
            y_patient = self.labels[st:en]
            num_rows = len(y_patient)
            
            sepsis_idx = np.where(y_patient == 1)[0]
            best_pred = np.zeros(num_rows, dtype=int)
            
            if len(sepsis_idx) > 0:
                # SepsisLabel becomes 1 six hours prior to clinical onset
                t_sepsis = int(sepsis_idx[0]) + 6
                # Optimal window: [t_sepsis - 12, t_sepsis + 3] (inclusive)
                opt_start = max(0, t_sepsis - 12)
                opt_end = min(num_rows, t_sepsis + 4)  # +4 because Python slice excludes upper bound
                best_pred[opt_start:opt_end] = 1
                
            inaction_pred = np.zeros(num_rows, dtype=int)
            
            self.best_arr[i] = official_eval.compute_prediction_utility(y_patient, best_pred, check_errors=False)
            self.inaction_arr[i] = official_eval.compute_prediction_utility(y_patient, inaction_pred, check_errors=False)
            
        self.total_best = np.sum(self.best_arr)
        self.total_inaction = np.sum(self.inaction_arr)
        self.denom = self.total_best - self.total_inaction

    def per_patient(self, predictions):
        preds = np.asarray(predictions, dtype=int)
        obs_list = np.empty(self.n_patients, dtype=np.float64)
        for i, (st, en) in enumerate(self.patient_groups):
            obs_list[i] = official_eval.compute_prediction_utility(self.labels[st:en], preds[st:en], check_errors=False)
        return obs_list

    def score(self, predictions):
        obs_scores = self.per_patient(predictions)
        if self.denom == 0.0:
            return 0.0
        return (np.sum(obs_scores) - self.total_inaction) / self.denom




def predict_all(raw, variables, start, pos, rates_source, models, n_draws=10, seed0=100):
    """Predictions of one source model pair on one target data set.
    models: dict with LightGBM boosters 'base' and 'aug'.
    Returns dict of hourly risk arrays:
      Baseline        = base model, unthinned target data
      Aug only        = aug model, unthinned
      Rate only       = base model, thinned target data (mean of n_draws)
      MRA             = aug model, thinned target data (mean of n_draws)  <- main method
    Thinning keep probability per variable: k_v = min(1, r_source / r_target) (label-free)."""
    X = build_features(raw, variables, start, pos)
    out = {"Baseline": models["base"].predict(X), "Aug only": models["aug"].predict(X)}
    del X
    rt = rates(raw, variables)
    k = keep_probs(rt, rates_source, variables)
    mra = np.zeros(len(pos)); rate_only = np.zeros(len(pos))
    for d in range(n_draws):
        Xd = build_features(thin(raw, variables, k, seed0 + d), variables, start, pos)
        mra += models["aug"].predict(Xd); rate_only += models["base"].predict(Xd)
        del Xd
    out["MRA"] = mra / n_draws; out["Rate only"] = rate_only / n_draws
    return out, rt, k


# ---------------------------------------------------------------------------------------------
# External evaluation helpers (aggregate-only outputs)
# ---------------------------------------------------------------------------------------------
METHODS = ["Baseline", "Aug only", "Rate only", "MRA"]
THRESHOLD_OF = {"Baseline": "base", "Rate only": "base", "Aug only": "aug", "MRA": "aug"}
# fixed score bins on the logit scale: pooled AUROC / AUPRC can be rebuilt from hospital histograms
BIN_EDGES = np.r_[-np.inf, np.linspace(-14, 8, 8001), np.inf]


def _logit(p):
    p = np.clip(p, 1e-12, 1 - 1e-12)
    return np.log(p / (1 - p))


def histograms(p, y):
    b = np.searchsorted(BIN_EDGES, _logit(p), side="right") - 1
    nb = len(BIN_EDGES) - 1
    pos = np.bincount(b[y == 1], minlength=nb).astype(np.int64)
    neg = np.bincount(b[y == 0], minlength=nb).astype(np.int64)
    return pos, neg


def auc_from_hist(pos, neg):
    P, N = pos.sum(), neg.sum()
    if P == 0 or N == 0:
        return np.nan
    neg_below = np.cumsum(neg) - neg
    return float((pos * (neg_below + 0.5 * neg)).sum() / (P * N))


def ap_from_hist(pos, neg):
    tp = np.cumsum(pos[::-1]); fp = np.cumsum(neg[::-1])
    P = pos.sum()
    if P == 0:
        return np.nan
    prec = tp / np.maximum(tp + fp, 1); rec = tp / P
    return float(np.sum(np.diff(np.r_[0, rec]) * prec))


def hospital_aggregates(stay_ids, y, raw, variables, start, pos, meta, models_by_source, n_draws=10):
    """All aggregate results for one target hospital (no patient-level output).
    models_by_source: {'A': {'base': booster, 'aug': booster}, 'B': {...}}"""
    from sklearn.metrics import roc_auc_score, average_precision_score
    import pandas as pd
    sc = UtilityScorer(pd.DataFrame({"PatientID": stay_ids, "SepsisLabel": y}))
    res = {"rows": [], "hist": {}, "util": {}}
    for s, models in models_by_source.items():
        P, rt, k = predict_all(raw, variables, start, pos, meta[s]["rates"], models, n_draws=n_draws)
        for m in METHODS:
            p = P[m]; th = meta[s]["threshold"][THRESHOLD_OF[m]]
            alarm = (p >= th).astype(int)
            obs = sc.per_patient(alarm)
            res["util"][(s, m)] = np.array([obs.sum(), sc.total_best, sc.total_inaction])
            res["hist"][(s, m)] = histograms(p, y)
            both = 0 < y.sum() < len(y)
            res["rows"].append(dict(source=s, method=m,
                                    AUROC=roc_auc_score(y, p) if both else np.nan,
                                    AUPRC=average_precision_score(y, p) if both else np.nan,
                                    Utility=(obs.sum() - sc.total_inaction) / sc.denom if sc.denom else np.nan,
                                    Alarm_rate=float(alarm.mean())))
        res["k_" + s] = k
        res["rates"] = rt
    return res


# ---------------------------------------------------------------------------------------------
# Step 5: robustness analyses (patient-keyed hash thinning, rates from a small sample of stays,
# missingness-blind comparator, hours before the first antibiotic)
# ---------------------------------------------------------------------------------------------
def hash_u(stay, pos, vi, d):
    """Deterministic uniform(0,1) per (stay, hour, variable, draw): keyed on the stay id, so the same record always gets the same draw."""
    h = (stay.astype(np.uint64) * np.uint64(1000003) + pos.astype(np.uint64) * np.uint64(9176)
         + np.uint64(vi * 7919 + d * 104729 + 17))
    h = (h * np.uint64(2654435761)) & np.uint64(0xFFFFFFFF)
    h ^= h >> np.uint64(15); h = (h * np.uint64(2246822519)) & np.uint64(0xFFFFFFFF); h ^= h >> np.uint64(13)
    return h.astype(np.float64) / 2.0 ** 32


def thin_hash(raw, variables, keep_prob, stay, pos, d):
    out = {}
    for vi, v in enumerate(variables):
        q = keep_prob.get(v, 1.0); r = raw[v]
        if q >= 1.0:
            out[v] = r; continue
        r2 = r.copy(); r2[(~np.isnan(r)) & (hash_u(stay, pos, vi, d) >= q)] = np.nan; out[v] = r2
    return out


def rates_rows(raw, variables, rows):
    return {v: float((~np.isnan(raw[v][rows])).mean()) for v in variables}


def _metrics(p, y, th, stay=None, with_utility=True):
    from sklearn.metrics import roc_auc_score, average_precision_score
    import pandas as pd
    both = 0 < y.sum() < len(y)
    alarm = (p >= th).astype(int)
    row = dict(AUROC=roc_auc_score(y, p) if both else np.nan,
               AUPRC=average_precision_score(y, p) if both else np.nan,
               Alarm_rate=float(alarm.mean()), hours=int(len(y)), positive_hours=int(y.sum()))
    util = None
    if with_utility:
        sc = UtilityScorer(pd.DataFrame({"PatientID": stay, "SepsisLabel": y}))
        obs = sc.per_patient(alarm)
        util = np.array([obs.sum(), sc.total_best, sc.total_inaction])
        row["Utility"] = (obs.sum() - sc.total_inaction) / sc.denom if sc.denom else np.nan
    else:
        row["Utility"] = np.nan
    return row, util


def hospital_robustness(stay, y, raw, variables, start, pos, first_abx_hr, meta, models_by_source,
                        n_draws=10, n_draws_sample=5, sample_sizes=(50, 200), seed=0):
    """Aggregate-only results for one hospital.
    Variants (per source model):
      Baseline, MRA (random thinning, as in step 4), MRA hash (patient-keyed thinning), Values only (missingness-blind)
      on all hours ('all') and on hours before the first antibiotic ('preabx');
      Baseline and MRA with rates estimated from N random stays ('sampleN'), evaluated on the other stays."""
    res = {"rows": [], "hist": {}, "util": {}}
    nvv = 5 * len(variables) + 1
    pre = np.isnan(first_abx_hr) | (pos < first_abx_hr)
    ustay = np.unique(stay)
    rng = np.random.default_rng(seed)
    order = rng.permutation(ustay)
    for s, models in models_by_source.items():
        th = meta[s]["threshold"]; rs = meta[s]["rates"]
        X = build_features(raw, variables, start, pos)
        P = {"Baseline": models["base"].predict(X), "Values only": models["values"].predict(X[:, :nvv])}
        del X
        k = keep_probs(rates(raw, variables), rs, variables)
        mr = np.zeros(len(y)); mh = np.zeros(len(y))
        for d in range(n_draws):
            mr += models["aug"].predict(build_features(thin(raw, variables, k, 100 + d), variables, start, pos))
            mh += models["aug"].predict(build_features(thin_hash(raw, variables, k, stay, pos, d), variables, start, pos))
        P["MRA"] = mr / n_draws; P["MRA hash"] = mh / n_draws
        TH = {"Baseline": th["base"], "Values only": th["values"], "MRA": th["aug"], "MRA hash": th["aug"]}
        for m, p in P.items():
            for sub, mask, wu in (("all", np.ones(len(y), bool), True), ("preabx", pre, False)):
                if mask.sum() == 0:
                    continue
                row, util = _metrics(p[mask], y[mask], TH[m], stay[mask], with_utility=wu)
                res["rows"].append(dict(source=s, method=m, subset=sub, **row))
                res["hist"][(s, m, sub)] = histograms(p[mask], y[mask])
                if util is not None:
                    res["util"][(s, m, sub)] = util
        for N in sample_sizes:
            if len(ustay) < N + 50:
                continue
            samp = np.isin(stay, order[:N]); ev = ~samp
            kN = keep_probs(rates_rows(raw, variables, samp), rs, variables)
            pm = np.zeros(len(y))
            for d in range(n_draws_sample):
                pm += models["aug"].predict(build_features(thin(raw, variables, kN, 200 + d), variables, start, pos))
            pm /= n_draws_sample
            for m, p, t in (("Baseline", P["Baseline"], th["base"]), ("MRA", pm, th["aug"])):
                row, util = _metrics(p[ev], y[ev], t, stay[ev])
                sub = f"sample{N}"
                res["rows"].append(dict(source=s, method=m, subset=sub, **row))
                res["hist"][(s, m, sub)] = histograms(p[ev], y[ev]); res["util"][(s, m, sub)] = util
    return res
