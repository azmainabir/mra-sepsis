# Measurement-Rate Alignment (MRA) for cross-hospital early sepsis prediction

Code for the paper **"Label-Free Measurement-Rate Alignment for Cross-Hospital Early Sepsis Prediction: Development in Two Hospitals and External Validation in 105 Hospitals"** (Abir, Chowdhury, Chhoton, Mahmud).

Hospitals measure laboratory tests and vital signs at different rates, and prediction models learn these habits. MRA reduces this mismatch without any outcome labels from the new hospital:

1. **Training-time thinning augmentation.** The model is trained on the training hospital plus two copies in which each measurement event of variable *v* is kept with probability *q* ~ U(0.1, 1).
2. **Deployment-time rate alignment.** In the new hospital, each event of variable *v* is kept with probability *k<sub>v</sub>* = min(1, *r<sub>v</sub><sup>s</sup>* / *r<sub>v</sub><sup>t</sup>*), where *r* is the number of measurement events per patient-hour in the training (*s*) and new (*t*) hospital. Features are rebuilt and predictions are averaged over several thinning draws. Patient-keyed (hash) thinning makes every score reproducible.

## Repository layout

| Path | Content |
|---|---|
| `src/mra_lib.py` | Hourly features (265: 33 variables × 8 + shock index), measurement rates, random and hash thinning, keep probabilities, official utility, aggregate-only evaluation helpers |
| `src/load_challenge.py` | Loads a PhysioNet/CinC Challenge 2019 training set (patients septic in the first hour are excluded) |
| `src/train.py` | Trains the baseline, MRA (augmented) and values-only LightGBM models and chooses alarm thresholds on out-of-fold utility |
| `src/evaluate.py` | External evaluation in the other Challenge hospital: baseline, augmentation only, rate alignment only and MRA, with paired bootstrap CIs |
| `models/` | The models used in the paper (`A_*`, `B_*`) and `source_meta.json` (variables, per-variable rates, thresholds) |
| `sql/eicu/` | BigQuery SQL for the eICU cohort, antibiotic events, hospitals, hourly SOFA, suspected infection and labels |
| `notebooks/eicu/` | External validation in 105 eICU hospitals (run in order 01 → 06); `first_label/` holds the first analysis with the admission-baseline label (Supplementary Table S18) |

## Data

* **PhysioNet/CinC Challenge 2019** (open access): https://physionet.org/content/challenge-2019/ — download `training_setA` and `training_setB`.
* **eICU Collaborative Research Database v2.0** (credentialed access): https://physionet.org/content/eicu-crd/2.0/ — requires PhysioNet credentialing and the data use agreement. The notebooks query `physionet-data.eicu_crd` in Google BigQuery. Replace `YOUR-GCP-PROJECT-ID` with your own Google Cloud project.

No patient-level data are included in this repository. The eICU notebooks write only hospital-level aggregates. Do not share patient-level eICU data or predictions.

## Setup

```bash
pip install -r requirements.txt
# official Challenge evaluator (used for the utility score)
curl -o src/evaluate_sepsis_score.py https://raw.githubusercontent.com/physionetchallenges/evaluation-2019/master/evaluate_sepsis_score.py
```

## Reproduce the development results

```bash
# pretrained models used in the paper
python src/evaluate.py --source A --target data/training_setB --models models
python src/evaluate.py --source B --target data/training_setA --models models

# or retrain from scratch
python src/train.py --data data/training_setA --name A --out models_retrained
python src/train.py --data data/training_setB --name B --out models_retrained
```

With the shipped models and ten thinning draws, external AUROC is 0.782 (baseline) and 0.807 (MRA) for A→B, and 0.726 and 0.753 for B→A; utility is 0.212 and 0.252, and 0.210 and 0.233 (paper, Table 5). Retraining reproduces the baseline model exactly (A→B AUROC 0.782). The augmented model depends on the random thinning draws, so a retrained MRA model gives similar but not identical results (A→B AUROC about 0.80 with three draws); use the shipped models to reproduce the reported numbers exactly.

## eICU external validation

Run the SQL in `sql/eicu` in numeric order, then the notebooks in `notebooks/eicu` in numeric order (Kaggle or any Python environment with BigQuery access). Add the files in `models/`, `src/mra_lib.py` and `evaluate_sepsis_score.py` as an input (on Kaggle: a private dataset named `mra-models`).

## Citation

If you use this code, please cite the paper (citation will be added on publication).

## License

MIT (see `LICENSE`). The models in `models/` were trained on open-access PhysioNet/CinC Challenge 2019 data.
