-- 25_sofa_hourly.sql : hourly SOFA per cohort stay (each component = worst value in the last 24 h)
-- Missing component = 0 points. FiO2 carried forward up to 6 h, otherwise 21%.
-- Respiration 3-4 points only when ventilated in the last 24 h (treatment or APACHE day-1 flag).
-- Urine-output points only from hour 23 on (24-h sum).
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.sofa_hourly` AS
WITH grid AS (
  SELECT patientunitstayid, hr
  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort`,
       UNNEST(GENERATE_ARRAY(0, LEAST(DIV(unitdischargeoffset, 60), 335))) AS hr
),
piv AS (
  SELECT g.patientunitstayid, g.hr,
    MIN(IF(i.var = 'pao2',  i.val, NULL)) AS pao2,
    MAX(IF(i.var = 'fio2',  i.val, NULL)) AS fio2,
    MIN(IF(i.var = 'plt',   i.val, NULL)) AS plt,
    MAX(IF(i.var = 'bili',  i.val, NULL)) AS bili,
    MAX(IF(i.var = 'crea',  i.val, NULL)) AS crea,
    MIN(IF(i.var = 'map',   i.val, NULL)) AS mbp,
    MIN(IF(i.var = 'gcs',   i.val, NULL)) AS gcs,
    SUM(IF(i.var = 'urine', i.val, NULL)) AS urine,
    MAX(IF(i.var = 'vaso',  i.val, NULL)) AS vaso,
    MAX(IF(i.var = 'vent',  i.val, NULL)) AS vent
  FROM grid g
  LEFT JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.sofa_inputs` i USING (patientunitstayid, hr)
  GROUP BY g.patientunitstayid, g.hr
),
ff AS (
  SELECT *,
    LAST_VALUE(fio2 IGNORE NULLS) OVER (PARTITION BY patientunitstayid ORDER BY hr
                                        RANGE BETWEEN 6 PRECEDING AND CURRENT ROW) AS fio2_ff,
    MAX(vent) OVER (PARTITION BY patientunitstayid ORDER BY hr
                    RANGE BETWEEN 23 PRECEDING AND CURRENT ROW) AS vent24,
    SUM(urine) OVER (PARTITION BY patientunitstayid ORDER BY hr
                     RANGE BETWEEN 23 PRECEDING AND CURRENT ROW) AS urine24,
    COUNT(urine) OVER (PARTITION BY patientunitstayid ORDER BY hr
                       RANGE BETWEEN 23 PRECEDING AND CURRENT ROW) AS urine_n24
  FROM piv
),
h AS (
  SELECT patientunitstayid, hr,
    CASE
      WHEN pao2 IS NULL THEN NULL
      WHEN pao2 / (COALESCE(fio2_ff, 21) / 100) < 100 AND vent24 = 1 THEN 4
      WHEN pao2 / (COALESCE(fio2_ff, 21) / 100) < 200 AND vent24 = 1 THEN 3
      WHEN pao2 / (COALESCE(fio2_ff, 21) / 100) < 300 THEN 2
      WHEN pao2 / (COALESCE(fio2_ff, 21) / 100) < 400 THEN 1 ELSE 0 END AS resp_h,
    CASE WHEN plt IS NULL THEN NULL WHEN plt < 20 THEN 4 WHEN plt < 50 THEN 3
         WHEN plt < 100 THEN 2 WHEN plt < 150 THEN 1 ELSE 0 END AS coag_h,
    CASE WHEN bili IS NULL THEN NULL WHEN bili >= 12 THEN 4 WHEN bili >= 6 THEN 3
         WHEN bili >= 2 THEN 2 WHEN bili >= 1.2 THEN 1 ELSE 0 END AS liver_h,
    CASE WHEN vaso IS NULL AND mbp IS NULL THEN NULL
         ELSE GREATEST(COALESCE(vaso, 0), IF(mbp < 70, 1, 0)) END AS cardio_h,
    CASE WHEN gcs IS NULL THEN NULL WHEN gcs < 6 THEN 4 WHEN gcs < 10 THEN 3
         WHEN gcs < 13 THEN 2 WHEN gcs < 15 THEN 1 ELSE 0 END AS cns_h,
    CASE WHEN crea IS NULL AND NOT (hr >= 23 AND urine_n24 > 0) THEN NULL
         ELSE GREATEST(
           CASE WHEN crea IS NULL THEN 0 WHEN crea >= 5 THEN 4 WHEN crea >= 3.5 THEN 3
                WHEN crea >= 2 THEN 2 WHEN crea >= 1.2 THEN 1 ELSE 0 END,
           CASE WHEN hr >= 23 AND urine_n24 > 0 AND urine24 < 200 THEN 4
                WHEN hr >= 23 AND urine_n24 > 0 AND urine24 < 500 THEN 3 ELSE 0 END) END AS renal_h
  FROM ff
),
w AS (
  SELECT patientunitstayid, hr,
    MAX(resp_h)   OVER win AS resp,   MAX(coag_h)  OVER win AS coag,
    MAX(liver_h)  OVER win AS liver,  MAX(cardio_h) OVER win AS cardio,
    MAX(cns_h)    OVER win AS cns,    MAX(renal_h) OVER win AS renal
  FROM h
  WINDOW win AS (PARTITION BY patientunitstayid ORDER BY hr RANGE BETWEEN 23 PRECEDING AND CURRENT ROW)
)
SELECT patientunitstayid, hr,
       resp, coag, liver, cardio, cns, renal,
       COALESCE(resp, 0) + COALESCE(coag, 0) + COALESCE(liver, 0)
     + COALESCE(cardio, 0) + COALESCE(cns, 0) + COALESCE(renal, 0) AS sofa
FROM w;
