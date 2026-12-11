-- 30_suspected_infection.sql : suspected infection (SI) per cohort stay under several rules
-- r1  : any systemic antibiotic record
-- r2c : antibiotic evidence on >= 2 distinct days within 96 h of the first record, OR the ICU stay ends
--       < 48 h after the first record, except single-day cefazolin-only courses (surgical prophylaxis)
-- r3  : >= 2 distinct days within 96 h (strict)
-- cult: Seymour rule (antibiotic then culture <= 24 h, or culture then antibiotic <= 72 h), microlab hospitals only
-- SI time (minutes) = first antibiotic record for r1/r2c/r3, earlier of the pair for cult.
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.suspected_infection` AS
WITH f AS (
  SELECT patientunitstayid, MIN(offset_min) AS first_abx
  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.abx_events` GROUP BY patientunitstayid
),
d AS (
  SELECT e.patientunitstayid, f.first_abx,
    COUNT(DISTINCT IF(e.offset_min <= f.first_abx + 5760, DIV(e.offset_min - f.first_abx, 1440), NULL)) AS n_days,
    LOGICAL_AND(IF(e.offset_min <= f.first_abx + 5760,
                   REGEXP_CONTAINS(e.item, r'cefazolin|ancef'), TRUE)) AS cefazolin_only
  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.abx_events` e JOIN f USING (patientunitstayid)
  GROUP BY e.patientunitstayid, f.first_abx
),
cult AS (
  SELECT m.patientunitstayid, m.culturetakenoffset AS t_cult
  FROM `physionet-data.eicu_crd.microlab` m JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c USING (patientunitstayid)
),
pairs AS (
  SELECT a.patientunitstayid, LEAST(a.offset_min, k.t_cult) AS t_si
  FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.abx_events` a JOIN cult k USING (patientunitstayid)
  WHERE (k.t_cult BETWEEN a.offset_min AND a.offset_min + 1440)
     OR (a.offset_min BETWEEN k.t_cult AND k.t_cult + 4320)
),
cult_si AS (SELECT patientunitstayid, MIN(t_si) AS t_si_cult FROM pairs GROUP BY patientunitstayid),
cult_any AS (SELECT DISTINCT patientunitstayid FROM cult)
SELECT c.patientunitstayid, c.hospitalid,
  d.first_abx IS NOT NULL                                                    AS si_r1,
  COALESCE(d.n_days >= 2
    OR (c.unitdischargeoffset - d.first_abx < 2880 AND NOT d.cefazolin_only), FALSE) AS si_r2c,
  COALESCE(d.n_days >= 2, FALSE)                                             AS si_r3,
  s.t_si_cult IS NOT NULL                                                    AS si_cult,
  ca.patientunitstayid IS NOT NULL                                           AS any_culture,
  d.first_abx                                                                AS t_si_abx,
  s.t_si_cult,
  d.n_days, d.cefazolin_only
FROM `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c
LEFT JOIN d       USING (patientunitstayid)
LEFT JOIN cult_si s  USING (patientunitstayid)
LEFT JOIN cult_any ca USING (patientunitstayid);
