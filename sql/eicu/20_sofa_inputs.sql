-- 20_sofa_inputs.sql : hourly SOFA input values per cohort stay, long format (stay, hr, var, val)
-- hr = FLOOR(offset / 60), kept for 0 <= hr < 336 (14 days) and within the ICU stay.
-- var: pao2 (min), fio2 (max, %), plt (min), bili (max), crea (max), map (min), gcs (min),
--      urine (sum, mL), vaso (max SOFA cardiovascular points from vasopressors), vent (1 if ventilated)
-- max_gb=30
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.sofa_inputs` AS
WITH c AS (
  SELECT patientunitstayid, unitdischargeoffset FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort`
),
lab AS (
  SELECT l.patientunitstayid, DIV(l.labresultoffset, 60) AS hr,
         CASE l.labname WHEN 'paO2' THEN 'pao2' WHEN 'FiO2' THEN 'fio2'
              WHEN 'platelets x 1000' THEN 'plt' WHEN 'total bilirubin' THEN 'bili'
              WHEN 'creatinine' THEN 'crea' END AS var,
         IF(l.labname = 'FiO2' AND l.labresult <= 1, l.labresult * 100, l.labresult) AS val
  FROM `physionet-data.eicu_crd.lab` l JOIN c USING (patientunitstayid)
  WHERE l.labname IN ('paO2', 'FiO2', 'platelets x 1000', 'total bilirubin', 'creatinine')
    AND l.labresultoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
    AND l.labresult IS NOT NULL
),
lab_ok AS (
  SELECT * FROM lab
  WHERE (var = 'pao2' AND val BETWEEN 20 AND 700) OR (var = 'fio2' AND val BETWEEN 21 AND 100)
     OR (var = 'plt' AND val BETWEEN 1 AND 2000) OR (var = 'bili' AND val BETWEEN 0.1 AND 80)
     OR (var = 'crea' AND val BETWEEN 0.1 AND 25)
),
resp_fio2 AS (
  SELECT r.patientunitstayid, DIV(r.respchartoffset, 60) AS hr, 'fio2' AS var,
         SAFE_CAST(REGEXP_EXTRACT(r.respchartvalue, r'[0-9.]+') AS FLOAT64) AS v0
  FROM `physionet-data.eicu_crd.respiratorycharting` r JOIN c USING (patientunitstayid)
  WHERE LOWER(r.respchartvaluelabel) LIKE '%fio2%'
    AND r.respchartoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
),
resp_ok AS (
  SELECT patientunitstayid, hr, var, IF(v0 <= 1, v0 * 100, v0) AS val FROM resp_fio2
  WHERE v0 IS NOT NULL AND IF(v0 <= 1, v0 * 100, v0) BETWEEN 21 AND 100
),
map_v AS (
  SELECT v.patientunitstayid, DIV(v.observationoffset, 60) AS hr, 'map' AS var, v.systemicmean AS val
  FROM `physionet-data.eicu_crd.vitalperiodic` v JOIN c USING (patientunitstayid)
  WHERE v.systemicmean BETWEEN 20 AND 200
    AND v.observationoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
  UNION ALL
  SELECT a.patientunitstayid, DIV(a.observationoffset, 60), 'map', a.noninvasivemean
  FROM `physionet-data.eicu_crd.vitalaperiodic` a JOIN c USING (patientunitstayid)
  WHERE a.noninvasivemean BETWEEN 20 AND 200
    AND a.observationoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
),
gcs AS (
  SELECT n.patientunitstayid, DIV(n.nursingchartoffset, 60) AS hr, 'gcs' AS var,
         SAFE_CAST(n.nursingchartvalue AS FLOAT64) AS val
  FROM `physionet-data.eicu_crd.nursecharting` n JOIN c USING (patientunitstayid)
  WHERE n.nursingchartcelltypevalname = 'GCS Total'
    AND n.nursingchartoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
),
urine AS (
  SELECT i.patientunitstayid, DIV(i.intakeoutputoffset, 60) AS hr, 'urine' AS var, i.cellvaluenumeric AS val
  FROM `physionet-data.eicu_crd.intakeoutput` i JOIN c USING (patientunitstayid)
  WHERE LOWER(i.cellpath) LIKE '%output%' AND LOWER(i.celllabel) LIKE '%urin%'
    AND i.cellvaluenumeric BETWEEN 0 AND 5000
    AND i.intakeoutputoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
),
vaso_raw AS (
  SELECT d.patientunitstayid, DIV(d.infusionoffset, 60) AS hr, LOWER(d.drugname) AS dn,
         SAFE_CAST(d.drugrate AS FLOAT64) AS rate,
         COALESCE(NULLIF(d.patientweight, 0), NULLIF(p.admissionweight, 0)) AS wt
  FROM `physionet-data.eicu_crd.infusiondrug` d JOIN c USING (patientunitstayid)
  JOIN `physionet-data.eicu_crd.patient` p USING (patientunitstayid)
  WHERE REGEXP_CONTAINS(LOWER(d.drugname), r'norepinephrine|levophed|epinephrine|dopamine|dobutamine|vasopressin|phenylephrine|neosynephrine')
    AND d.infusionoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
),
vaso AS (
  SELECT patientunitstayid, hr, 'vaso' AS var,
    CASE
      WHEN REGEXP_CONTAINS(dn, r'dopamine') THEN
        CASE WHEN dose_kg > 15 THEN 4 WHEN dose_kg > 5 THEN 3 ELSE 2 END
      WHEN REGEXP_CONTAINS(dn, r'dobutamine') THEN 2
      WHEN REGEXP_CONTAINS(dn, r'norepinephrine|levophed|epinephrine') THEN
        CASE WHEN dose_kg > 0.1 THEN 4 ELSE 3 END
      ELSE 3 END AS val
  FROM (
    SELECT *, CASE WHEN dn LIKE '%mcg/kg/min%' THEN rate
                   WHEN dn LIKE '%mcg/min%' AND wt BETWEEN 30 AND 300 THEN rate / wt END AS dose_kg
    FROM vaso_raw WHERE rate > 0
  )
),
vent AS (
  SELECT t.patientunitstayid, DIV(t.treatmentoffset, 60) AS hr, 'vent' AS var, 1.0 AS val
  FROM `physionet-data.eicu_crd.treatment` t JOIN c USING (patientunitstayid)
  WHERE LOWER(t.treatmentstring) LIKE '%mechanical ventilation%'
    AND t.treatmentoffset BETWEEN 0 AND LEAST(c.unitdischargeoffset, 336 * 60 - 1)
  UNION ALL
  SELECT a.patientunitstayid, 0, 'vent', 1.0
  FROM `physionet-data.eicu_crd.apacheapsvar` a JOIN c USING (patientunitstayid)
  WHERE a.vent = 1 OR a.intubated = 1
),
allv AS (
  SELECT * FROM lab_ok UNION ALL SELECT * FROM resp_ok UNION ALL SELECT * FROM map_v
  UNION ALL SELECT * FROM gcs WHERE val BETWEEN 3 AND 15
  UNION ALL SELECT * FROM urine UNION ALL SELECT * FROM vaso UNION ALL SELECT * FROM vent
)
SELECT patientunitstayid, hr, var,
       CASE WHEN var IN ('pao2', 'plt', 'map', 'gcs') THEN MIN(val)
            WHEN var = 'urine' THEN SUM(val)
            ELSE MAX(val) END AS val
FROM allv
GROUP BY patientunitstayid, hr, var;
