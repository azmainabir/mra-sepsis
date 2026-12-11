"""Load a PhysioNet/CinC Challenge 2019 training set into the arrays used by mra_lib."""
import glob, os
import numpy as np, pandas as pd

def load_hospital(folder, variables):
    frames = []
    for f in sorted(glob.glob(os.path.join(folder, '*.psv'))):
        d = pd.read_csv(f, sep='|')
        if d['SepsisLabel'].iloc[0] == 1:          # already septic in the first hour: excluded
            continue
        d['PatientID'] = os.path.basename(f)[:-4]
        frames.append(d)
    df = pd.concat(frames, ignore_index=True)
    pos = df.groupby('PatientID', sort=False).cumcount().to_numpy()
    start = (np.arange(len(df)) - pos)
    raw = {v: df[v].to_numpy(dtype=np.float64) for v in variables}
    return df[['PatientID', 'SepsisLabel'] + [c for c in ('Unit1', 'Unit2', 'Age', 'Gender') if c in df]], raw, start, pos
