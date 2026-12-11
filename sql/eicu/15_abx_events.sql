-- 15_abx_events.sql : systemic antibiotic evidence per cohort stay, from medication and treatment
-- Window: from 24 h before ICU admission to ICU discharge. infusiondrug omitted (negligible, Phase 1b).
CREATE OR REPLACE TABLE `YOUR-GCP-PROJECT-ID.sepsis_eicu.abx_events` AS
WITH med AS (
  SELECT m.patientunitstayid, m.drugstartoffset AS offset_min, 'medication' AS source,
         LOWER(TRIM(m.drugname)) AS item
  FROM `physionet-data.eicu_crd.medication` m
  JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c USING (patientunitstayid)
  WHERE REGEXP_CONTAINS(m.drugname, r"(?i)(penicillin|amoxicillin|augmentin|ampicillin|unasyn|piperacillin|zosyn|tazobactam|ticarcillin|timentin|nafcillin|oxacillin|dicloxacillin|cefazolin|ancef|cephalexin|keflex|cefuroxime|cefoxitin|cefotetan|ceftriaxone|rocephin|cefotaxime|ceftazidime|fortaz|cefepime|maxipime|ceftaroline|teflaro|cefdinir|cefpodoxime|ceftolozane|zerbaxa|avycaz|meropenem|merrem|imipenem|primaxin|ertapenem|invanz|doripenem|aztreonam|azactam|vancomycin|vancocin|linezolid|zyvox|daptomycin|cubicin|tigecycline|tygacil|telavancin|dalbavancin|gentamicin|tobramycin|amikacin|streptomycin|ciprofloxacin|cipro|levofloxacin|levaquin|moxifloxacin|avelox|azithromycin|zithromax|erythromycin|clarithromycin|biaxin|doxycycline|minocycline|tetracycline|clindamycin|cleocin|metronidazole|flagyl|sulfamethoxazole|trimethoprim|bactrim|septra|nitrofurantoin|macrobid|rifampin|rifaximin|colistin|polymyxin|fosfomycin|chloramphenicol|fidaxomicin)")
    AND NOT REGEXP_CONTAINS(IFNULL(m.drugname, ''),   r"(?i)(ophth|otic|topical|cream|ointment|oint|gel|eye|ear|drop|irrig|inhal|neb|vaginal|lotion)")
    AND NOT REGEXP_CONTAINS(IFNULL(m.routeadmin, ''), r"(?i)(ophth|otic|topical|cream|ointment|oint|gel|eye|ear|drop|irrig|inhal|neb|vaginal|lotion)")
    AND IFNULL(m.drugordercancelled, 'No') != 'Yes'
    AND m.drugstartoffset BETWEEN -1440 AND c.unitdischargeoffset
),
trt AS (
  SELECT t.patientunitstayid, t.treatmentoffset AS offset_min, 'treatment' AS source,
         LOWER(t.treatmentstring) AS item
  FROM `physionet-data.eicu_crd.treatment` t
  JOIN `YOUR-GCP-PROJECT-ID.sepsis_eicu.cohort` c USING (patientunitstayid)
  WHERE LOWER(t.treatmentstring) LIKE '%antibacterials%'
    AND LOWER(t.treatmentstring) NOT LIKE '%prophyla%'
    AND t.treatmentoffset BETWEEN -1440 AND c.unitdischargeoffset
)
SELECT * FROM med
UNION ALL
SELECT * FROM trt;
