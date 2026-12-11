-- 10_cohort.sql : stay-level inclusion flags and the analysis cohort (eICU-CRD v2.0)
-- Rules: adult (age >= 18, '> 89' -> 90), first ICU unit stay per hospital stay,
-- ICU stay >= 8 h, hospital with >= 500 adult ICU stays (pre-specified in Phase 1).
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort_flags` AS
WITH p AS (
  SELECT patientunitstayid, patienthealthsystemstayid, uniquepid, hospitalid, gender,
         CASE WHEN age = '> 89' THEN 90
              ELSE SAFE_CAST(NULLIF(TRIM(age), '') AS INT64) END AS age_num,
         unitvisitnumber, hospitaladmitoffset, unittype, unitadmitsource,
         unitdischargeoffset, unitdischargestatus,
         hospitaldischargeoffset, hospitaldischargestatus
  FROM `physionet-data.eicu_crd.patient`
),
r AS (
  SELECT *,
         ROW_NUMBER() OVER (PARTITION BY patienthealthsystemstayid
                            ORDER BY unitvisitnumber, hospitaladmitoffset DESC, patientunitstayid) AS unit_rank
  FROM p
),
h AS (
  SELECT hospitalid, COUNTIF(age_num >= 18) AS hosp_adult_stays
  FROM p GROUP BY hospitalid
)
SELECT r.*, h.hosp_adult_stays,
       COALESCE(r.age_num >= 18, FALSE)               AS f_adult,
       r.unit_rank = 1                                AS f_first_unit,
       COALESCE(r.unitdischargeoffset >= 480, FALSE)  AS f_los_ge8h,
       h.hosp_adult_stays >= 500                      AS f_hosp_ge500
FROM r JOIN h USING (hospitalid);

CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` AS
SELECT patientunitstayid, patienthealthsystemstayid, uniquepid, hospitalid, gender, age_num,
       unittype, unitadmitsource, unitdischargeoffset, unitdischargestatus,
       hospitaldischargeoffset, hospitaldischargestatus
FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort_flags`
WHERE f_adult AND f_first_unit AND f_los_ge8h AND f_hosp_ge500;
