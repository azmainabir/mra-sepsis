-- 40_labels.sql : Sepsis-3 labels per cohort stay, several SI rules x two onset definitions,
-- plus diagnosis-based labels.
-- Window: SI hour - 48 h to SI hour + 24 h (clipped to the SOFA grid).
-- Onset A: first hour in the window where SOFA - SOFA at the first window hour >= 2 (increase from baseline)
-- Onset B: first hour in the window where SOFA >= 2 (baseline assumed 0, Sepsis-3 default)
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.labels` AS
WITH si_long AS (
  SELECT patientunitstayid, 'r2c' AS rule, DIV(t_si_abx, 60) AS si_hr FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` WHERE si_r2c
  UNION ALL
  SELECT patientunitstayid, 'r3',  DIV(t_si_abx, 60)  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` WHERE si_r3
  UNION ALL
  SELECT patientunitstayid, 'r1',  DIV(t_si_abx, 60)  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` WHERE si_r1
  UNION ALL
  SELECT patientunitstayid, 'cult', DIV(t_si_cult, 60) FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` WHERE si_cult
),
win AS (
  SELECT s.patientunitstayid, s.rule, s.si_hr, g.hr, g.sofa,
         FIRST_VALUE(g.sofa) OVER (PARTITION BY s.patientunitstayid, s.rule ORDER BY g.hr) AS base
  FROM si_long s
  JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.sofa_hourly` g
    ON g.patientunitstayid = s.patientunitstayid AND g.hr BETWEEN s.si_hr - 48 AND s.si_hr + 24
),
on_ AS (
  SELECT patientunitstayid, rule, ANY_VALUE(si_hr) AS si_hr,
         MIN(IF(sofa - base >= 2, hr, NULL)) AS onset_a,
         MIN(IF(sofa >= 2, hr, NULL))        AS onset_b
  FROM win GROUP BY patientunitstayid, rule
),
piv AS (
  SELECT patientunitstayid,
    MAX(IF(rule = 'r2c',  si_hr, NULL))   AS si_hr_r2c,
    MAX(IF(rule = 'r2c',  onset_a, NULL)) AS onset_r2c_a,
    MAX(IF(rule = 'r2c',  onset_b, NULL)) AS onset_r2c_b,
    MAX(IF(rule = 'r3',   onset_a, NULL)) AS onset_r3_a,
    MAX(IF(rule = 'r1',   onset_a, NULL)) AS onset_r1_a,
    MAX(IF(rule = 'cult', si_hr, NULL))   AS si_hr_cult,
    MAX(IF(rule = 'cult', onset_a, NULL)) AS onset_cult_a
  FROM on_ GROUP BY patientunitstayid
),
dx AS (
  SELECT d.patientunitstayid,
         MIN(IF(REGEXP_CONTAINS(LOWER(d.diagnosisstring), r'sepsis|septic'), d.diagnosisoffset, NULL)) AS t_dx_sepsis,
         MIN(IF(STARTS_WITH(LOWER(d.diagnosisstring), 'infectious diseases')
                OR REGEXP_CONTAINS(LOWER(d.diagnosisstring), r'sepsis|septic|pneumonia|cellulitis|urinary tract infection|bacteremia'),
                d.diagnosisoffset, NULL)) AS t_dx_infection
  FROM `physionet-data.eicu_crd.diagnosis` d JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c USING (patientunitstayid)
  GROUP BY d.patientunitstayid
),
mx AS (
  SELECT patientunitstayid, MAX(sofa) AS max_sofa, MAX(hr) AS last_hr FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.sofa_hourly` GROUP BY patientunitstayid
)
SELECT c.patientunitstayid, c.hospitalid, h.abx_source_group, h.include_model,
       c.hospitaldischargestatus = 'Expired' AS died_hosp,
       s.si_r1, s.si_r2c, s.si_r3, s.si_cult, s.any_culture,
       p.si_hr_r2c, p.si_hr_cult,
       p.onset_r2c_a IS NOT NULL AS sepsis_r2c_a, p.onset_r2c_a,
       p.onset_r2c_b IS NOT NULL AS sepsis_r2c_b, p.onset_r2c_b,
       p.onset_r3_a  IS NOT NULL AS sepsis_r3_a,  p.onset_r3_a,
       p.onset_r1_a  IS NOT NULL AS sepsis_r1_a,  p.onset_r1_a,
       p.onset_cult_a IS NOT NULL AS sepsis_cult_a, p.onset_cult_a,
       LEAST(p.onset_r2c_a, GREATEST(p.si_hr_r2c, 0)) AS onset_r2c_a_earlier,
       dx.t_dx_sepsis IS NOT NULL    AS dx_sepsis,    DIV(dx.t_dx_sepsis, 60)    AS dx_sepsis_hr,
       dx.t_dx_infection IS NOT NULL AS dx_infection,
       REGEXP_CONTAINS(LOWER(IFNULL(pt.apacheadmissiondx, '')), r'sepsis') AS apache_sepsis,
       mx.max_sofa, mx.last_hr
FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c
JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.hospitals` h USING (hospitalid)
JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` s USING (patientunitstayid)
JOIN `physionet-data.eicu_crd.patient` pt USING (patientunitstayid)
LEFT JOIN piv p USING (patientunitstayid)
LEFT JOIN dx USING (patientunitstayid)
LEFT JOIN mx USING (patientunitstayid);
