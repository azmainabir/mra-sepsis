-- 16_hospitals.sql : hospital-level table with recording group and inclusion flags
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.hospitals` AS
WITH med AS (
  SELECT DISTINCT m.patientunitstayid
  FROM `physionet-data.eicu_crd.medication` m JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c USING (patientunitstayid)
),
ab AS (SELECT DISTINCT patientunitstayid FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.abx_events`),
s AS (
  SELECT c.hospitalid,
         COUNT(*) AS cohort_stays,
         AVG(IF(m.patientunitstayid IS NULL, 0, 1)) AS frac_medication,
         AVG(IF(a.patientunitstayid IS NULL, 0, 1)) AS frac_abx_any,
         AVG(IF(c.hospitaldischargestatus = 'Expired', 1, 0)) AS frac_hosp_death
  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c
  LEFT JOIN med m USING (patientunitstayid)
  LEFT JOIN ab  a USING (patientunitstayid)
  GROUP BY c.hospitalid
)
SELECT s.*, h.numbedscategory, h.teachingstatus, h.region,
       IF(s.frac_medication >= 0.5, 'medication', 'treatment_only') AS abx_source_group,
       TRUE                       AS include_audit,
       s.frac_abx_any >= 0.10     AS include_model
FROM s LEFT JOIN `physionet-data.eicu_crd.hospital` h USING (hospitalid);
