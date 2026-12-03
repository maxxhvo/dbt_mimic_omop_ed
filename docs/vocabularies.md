# Athena vocabularies for the MIMIC-IV → OMOP ETL

Download checked on 2026-12-01 against `data/athena_vocabulary/VOCABULARY.csv`.
All 25 vocabularies below are present. CPT4 was not downloaded (needs a UMLS licence; not needed for this project).

## 1. MIMIC-IV (hospital and ICU modules)

| Used for | Vocabulary | Version in download | MIMIC-IV source |
|---|---|---|---|
| Conditions | SNOMED | 2026-02-01 International; 2026-03-01 US | Standard target for diagnoses |
| Conditions | ICD9CM | v32 master descriptions | `diagnoses_icd` (ICD-9) |
| Conditions | ICD10CM | FY2027 | `diagnoses_icd` (ICD-10) |
| Procedures | ICD9Proc | v32 master descriptions | `procedures_icd` (ICD-9) |
| Procedures | ICD10PCS | 2027 | `procedures_icd` (ICD-10) |
| Procedures | HCPCS | 20260701 | `hcpcsevents` |
| Measurements | LOINC | 2.82 | `labevents`, `chartevents` |
| Units | UCUM | 1.8.2 | Measurement units |
| Drugs | RxNorm | 20260601 | `prescriptions`, `pharmacy`, `emar` |
| Drugs | RxNorm Extension | 2026-06-05 | Drugs not in RxNorm |
| Drugs | NDC | 20260823 | NDC codes in `prescriptions` |
| Drug classes | ATC | 2026-02-01 | Grouping drugs for cohorts |
| Demographics | Gender | (no version) | `patients.gender` |
| Demographics | Race | 1.0 | `admissions.race` |
| Demographics | Ethnicity | 20250807 | `admissions.race` (Hispanic/Latino) |
| Visits | Visit | 20211216 | `admissions`, `transfers` |
| Visits | CMS Place of Service | 2009-01-11 | Care site / visit fields |
| Billing | DRG | 2011-18-02 | `drgcodes` |
| Providers | ABMS | 2018-06-26 | Provider specialty (likely unused: MIMIC has none) |
| Gap filler | OMOP Extension | 20260202 | Concepts missing from other vocabularies |
| Record types | Type Concept | 20260202 | `*_type_concept_id` fields |
| OMOP metadata | Domain, Concept Class, Relationship, Vocabulary | (no version) | Lookup tables |

## 2. MIMIC-IV-ED (new models added to the fork)

All concepts confirmed present and standard (`standard_concept = S`) in the download.

| MIMIC-IV-ED field | OMOP table | concept_id | Concept name | Vocabulary | Code |
|---|---|---|---|---|---|
| `edstays` (not admitted) | visit_occurrence | 9203 | Emergency Room Visit | Visit | ER |
| `edstays` (admitted, `hadm_id` present) | visit_occurrence | 262 | Emergency Room and Inpatient Visit | Visit | ERIP |
| `triage.heartrate` | measurement | 3027018 | Heart rate | LOINC | 8867-4 |
| `triage.resprate` | measurement | 3024171 | Respiratory rate | LOINC | 9279-1 |
| `triage.sbp` | measurement | 3004249 | Systolic blood pressure | LOINC | 8480-6 |
| `triage.dbp` | measurement | 3012888 | Diastolic blood pressure | LOINC | 8462-4 |
| `triage.temperature` | measurement | 3020891 | Body temperature | LOINC | 8310-5 |
| `triage.o2sat` | measurement | 40762499 | Oxygen saturation in Arterial blood by Pulse oximetry | LOINC | 59408-5 |
| `triage.pain` | measurement | 43055141 | Pain severity - 0-10 verbal numeric rating [Score] - Reported | LOINC | 72514-3 |
| `triage.chiefcomplaint` | observation | 3019237 | Chief complaint - Reported | LOINC | 8661-1 |
| `triage.acuity` (ESI 1–5) | observation | 46235367 | Emergency severity index [ESI] | LOINC | 75636-1 |

Notes:
- Triage measurements and observations are dated at ED arrival (`edstays.intime`), so "known at triage" is a time filter.
- `triage.pain` is free text in MIMIC and needs cleaning to a 0–10 number before loading.
- The chief complaint is kept as text in `observation.value_as_string`.
- ESI levels go in `observation.value_as_number` (1–5); LOINC answer list LL3056-0 holds ESI-1 to ESI-5 if answer concepts are wanted later.
- Still to map: `edstays.disposition` → `discharged_to_concept_id`, and ED `diagnosis` (ICD codes, via the same ICD → SNOMED route as the hospital data).
