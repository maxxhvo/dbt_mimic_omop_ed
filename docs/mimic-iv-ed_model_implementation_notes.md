# MIMIC-IV-ED model implementation notes

How the MIMIC-IV-ED module (v2.2) was added to the CogStack `dbt_mimic_omop` ETL in this fork, `dbt_mimic_omop_ed` (MIMIC-IV v3.1, DuckDB).
The upstream ETL converts hospital and ICU data only; these notes cover the models added for the ED.

**Status:** ED visits, triage vitals/pain, ESI and chief complaint are in OMOP and verified against the raw data (section 6).

## 1. How the ETL is organised

A dbt **model** is one `.sql` file holding a `SELECT`; dbt saves the result as a table or view named after the file, and models refer to each other with `{{ ref('...') }}`, which sets the build order.

| Layer | DuckDB schema | Holds | Files |
|---|---|---|---|
| Bronze | `mimic`, `athena` | Raw MIMIC tables and Athena vocabularies, as loaded | `models/bronze/sources.yml` (declarations only) |
| Silver | `omop_silver` | Cleaning, joins, code lookups; keeps lineage columns (`unit_id`, `load_table_id`, `load_row_id`, `trace_id`) | `stg__*.sql`, `int__*.sql` (`lk` = lookup) |
| Gold | `omop_gold` | Final OMOP CDM tables; each has a dbt **contract** (exact columns and types, defined in its `.yml`) | `models/gold/<table>/<table>.sql` |

Data flows one way: bronze → silver → gold. A gold table is built by exactly **one** model, so new data is added on the silver side or as an extra `UNION ALL` branch inside the existing gold model.

## 2. Where ED data belongs in OMOP

| MIMIC-IV-ED data | OMOP table | Why |
|---|---|---|
| `edstays` (one row per ED stay) | `visit_occurrence` | An ED stay is an encounter → a visit (concept **9203**, Emergency Room Visit) |
| `triage` vitals, pain | `measurement` | Numeric clinical values (LOINC) |
| `triage` ESI level, chief complaint | `observation` | Assessment score and reported complaint (LOINC) |

The visit comes first: every `measurement` and `observation` row carries a `visit_occurrence_id`, and the study cohort's index event is the ED visit (start = ED arrival).

- **9203 = "Emergency Room Visit"**: OMOP `concept_id` (vocabulary Visit, code `ER`, standard). OMOP tables store concept IDs; source codes live in `concept_code`.
- **Why not `visit_detail`?** It holds parts of a larger visit (e.g. an ICU stay within an admission). 52% of ED stays end in discharge home with no admission to belong to, so every ED stay is its own visit.
- **Why 9203 for every ED stay, not 262 (ER and Inpatient) for admitted ones?** The admission already has its own visit row and type. The ED stay stays 9203 and the admission points back to it through `preceding_visit_occurrence_id` (a standard OMOP column the ETL already had), so each row describes one encounter.

## 3. ED visits

### 3.1 Sources (bronze)
`models/bronze/sources.yml`, under `sources: - name: mimic` → `tables:`
```yaml
      - name: edstays
      - name: triage
```

### 3.2 Silver model: `models/silver/ed/int__lk_visit_ed.sql`
Same 15 columns, same order, as `int__lk_visit_clean` (required for `UNION ALL`).
```sql
-- One visit per MIMIC-IV-ED stay; unioned into int__lk_visit_clean
SELECT
    hash('ed_stay', src.stay_id)              AS visit_occurrence_id,
    src.subject_id                            AS subject_id,
    src.hadm_id                               AS hadm_id,        -- set when admitted
    CAST(NULL AS DATE)                        AS date_id,
    CAST(src.intime  AS TIMESTAMP)            AS start_datetime,
    CAST(src.outtime AS TIMESTAMP)            AS end_datetime,
    'ED STAY'                                 AS admission_type,
    NULL                                      AS provider_id,
    src.arrival_transport                     AS admission_location,  -- ambulance, walk in, ...
    src.disposition                           AS discharge_location,  -- home, admitted, expired, ...
    CONCAT(CAST(src.subject_id AS TEXT), '|ed|', CAST(src.stay_id AS TEXT)) AS source_value,
    'visit.edstays'                           AS unit_id,
    'edstays'                                 AS load_table_id,
    src.stay_id                               AS load_row_id,
    json_object('stay_id', src.stay_id)::TEXT AS trace_id
FROM {{ source('mimic', 'edstays') }} AS src
WHERE src.intime IS NOT NULL
```
| Choice | Reason |
|---|---|
| `hash('ed_stay', stay_id)` | Follows the ETL's hashed-ID convention; the `'ed_stay'` prefix prevents collisions with admission / lab-visit IDs; deterministic across rebuilds |
| `hadm_id` kept | Links admitted ED stays to their admission |
| `intime` / `outtime` | ED arrival is the cohort's time zero |
| `arrival_transport`, `disposition` | Land in `admitted_from_source_value` / `discharged_to_source_value`; arrival mode is a planned covariate |
| `unit_id = 'visit.edstays'` | Lets the gold model recognise ED rows |

### 3.3 Union into the visit pipeline (silver)
Appended to `models/silver/admissions/int__lk_visit_clean.sql`, which already unions admissions and lab-only ("AMBULATORY OBSERVATION") visits:
```sql
UNION ALL
SELECT * FROM {{ ref("int__lk_visit_ed") }}
```

### 3.4 Gold model changes: `models/gold/visit_occurrence/visit_occurrence.sql`
Visit type is looked up from `admission_type`; `'ED STAY'` has no entry, so ED rows are set explicitly:
```sql
    -- 9203 is the concept_id for "Emergency Room Visit", OMOP's standard concept for an ED encounter
    CASE WHEN src.unit_id = 'visit.edstays' THEN 9203
        ELSE COALESCE(lat.target_concept_id, 0) END AS visit_concept_id,
```
and the link between ED stay and admission gets a **tie-break**:
```sql
    LAG(src.visit_occurrence_id) OVER (
        PARTITION BY subject_id, hadm_id
        ORDER BY start_datetime,
                 CASE WHEN src.unit_id = 'visit.edstays' THEN 0 ELSE 1 END   -- ED stay first on ties
    ) AS preceding_visit_occurrence_id
```
**Why the tie-break:** the ETL starts an admission at MIMIC's `edregtime` (ED registration) when that is earlier than `admittime`, which is the same moment as the ED stay's `intime`. 201,805 admitted ED stays tie with their admission; with ties the sort order is arbitrary, and 188,718 links pointed the wrong way (the ED visit's "preceding visit" was its own admission, i.e. admission → ED). The tie-break changes no times or other columns; it only decides which row is listed first when times are equal, so the admission points back to the ED stay (the clinical order) and the result is deterministic across rebuilds. Output columns are unchanged, so the gold contract still passes.

### 3.5 The ED source key (`visit_source_value`)
ED visits are stored with `visit_source_value = subject_id|ed|stay_id` (e.g. `10001|ed|3456`).

| Part | Comes from |
|---|---|
| `subject_id` | MIMIC (`edstays.subject_id`) |
| `\|ed\|` | **This project**: a convention added in `int__lk_visit_ed.sql` |
| `stay_id` | MIMIC (`edstays.stay_id`) |

- MIMIC has no `|ed|`; it stores `stay_id` as a plain number. The `|` separator style follows the upstream ETL (`subject_id|hadm_id` for admissions, `subject_id|date` for lab-only visits); `ed` keeps ED keys apart from admission keys, since `hadm_id` and `stay_id` are both 8-digit numbers in overlapping ranges.
- **Not an OMOP standard.** OMOP identifies ED visits by `visit_concept_id = 9203`; `visit_source_value` only has to hold the source identifier as text, in whatever format the ETL chooses.
- Two layers, two jobs: `visit_concept_id = 9203` is what analyses, cohort definitions and OHDSI tools use; the `|ed|` key is used inside the ETL to attach triage rows to their ED visit and to trace a row back to MIMIC.
- Both sides must build the key identically (visit model and triage gold branches); a mismatch would silently drop triage rows.

## 4. Triage measurements and observations

Each gold table is a `UNION ALL` of source branches; ED triage is added as one more branch in each, reading a new silver model.

| File | Purpose |
|---|---|
| `models/silver/ed/int__lk_meas_ed.sql` | One row per stay × vital sign / pain, with concept, unit and value |
| `models/silver/ed/int__lk_observation_ed.sql` | One row per stay × ESI level / chief complaint |
| `measurement.sql`, `observation.sql` (gold) | Each gains a final `UNION ALL` branch mapping the silver rows to the contract's columns and types |

| `triage` column | Table | concept_id | Value | Unit concept |
|---|---|---|---|---|
| `heartrate` | measurement | 3027018 | `value_as_number` | 8541 per minute |
| `resprate` | measurement | 3024171 | `value_as_number` | 8541 per minute |
| `sbp` / `dbp` | measurement | 3004249 / 3012888 | `value_as_number` | 8876 millimeter mercury column |
| `temperature` | measurement | 3020891 | `value_as_number` | 9289 degree Fahrenheit (MIMIC records °F) |
| `o2sat` | measurement | 40762499 | `value_as_number` | 8554 percent |
| `pain` | measurement | 43055141 | `value_as_number` only if a valid 0–10 score; raw text in `value_source_value` | — |
| `acuity` (ESI) | observation | 46235367 | `value_as_number` (1–5) | — |
| `chiefcomplaint` | observation | 3019237 | `value_as_string` (cut at 60 characters) | — |

All concept and unit IDs confirmed present and standard in the Athena download.

Design decisions:
- **Dated at ED arrival (`edstays.intime`)**: triage has no timestamp of its own; "known at triage" is then a time filter.
- **Linked to the ED visit** by `visit_source_value = subject_id|ed|stay_id` (section 3.5).
- **IDs**: `hash('ed_triage', stay_id, item)`, unique and stable across rebuilds.
- **Type concept 32817 (EHR)**, as for visits (the lab branch's 32856 "Lab" does not fit triage).
- **Source concept 0**: triage items have no source vocabulary code; `measurement_source_value` / `observation_source_value` hold `triage.<column>`.
- **Vitals kept as recorded**; implausible values are removed at the analysis stage, following the benchmark's outlier rules, so OMOP stays a faithful copy.
- **Chief complaint cut at 60 characters** to fit the contract's `value_as_string VARCHAR(60)` (58 complaints affected); full text remains in `mimic.triage`.

## 5. Build commands
```bash
# ED visits
uv run dbt run --profiles-dir . -s int__lk_visit_ed int__lk_visit_clean visit_occurrence observation_period
# triage
uv run dbt run --profiles-dir . -s int__lk_meas_ed int__lk_observation_ed measurement observation observation_period
```
Existing visit IDs never change, so other gold tables (conditions, drugs, …) don't need rebuilding.

## 6. Verification results

| Check | Result | Expected / explanation |
|---|---|---|
| ER visits (9203) | 425,011 | 425,087 raw stays; the 76 missing belong to the 39 ED patients not in `patients`, dropped by the gold `person` join |
| Admissions linked back to their ED visit | 201,736 | ≈ 202,990 admitted stays; before the tie-break only 14,142 |
| ED visits whose preceding visit is their admission | 612 | See section 7 |
| `observation_period` | 343,746 | Up from 318,265 (ED-only patients now have a visit); `person` = 364,627 |
| ESI (`triage.acuity`) | 418,025 | 418,100 raw with ESI; 75 belong to the dropped patients |
| Chief complaint | 424,989 | Stays with a non-blank complaint and a matching patient |
| Vital signs | 401,601 – 407,925 each | 4–6% of stays missing a given vital at triage |
| Pain | 412,118 rows, 385,703 numeric | 26,415 (6.4%) not a valid 0–10 number (e.g. "unable", "13"); text kept |

## 7. Known limitations

- **ED visits after admission (612).** Some ED stays start 8–22 hours after their linked admission began; only 14 of these involve admissions with two ED stays. They are genuine ED visits during an ongoing admission, not ETL errors, and the `LAG` link follows the timestamps correctly. As a consequence, these stays are not linked forward to their admission, which accounts for part of the 1,181 hospitalizations the OMOP cohort misses relative to the raw data (99.7% agreement).
- **Discharged-home ED stays chain to lab-only visits.** Both have `hadm_id = NULL`, so the `LAG` partition groups them, and `preceding_visit_occurrence_id` can link an ED stay to an unrelated outpatient visit. Admissions are distinguished by their source key (`subject|hadm`), so analyses that need ED-to-admission links filter on it.
- **Arrival mode and disposition concepts.** `admitted_from_concept_id` and `discharged_to_concept_id` use the admissions lookup, so ED values such as `AMBULANCE`, `WALK IN` and `ADMITTED` map to concept 0. The source text is preserved in the `_source_value` columns and is what analyses use.
- **ICU stays.** ICU time comes from `visit_detail` (built from MIMIC `transfers`) and is identified by care-site name, because most ICU units map to non-Visit concepts (stored as 0). This captures some ICU transfers that MIMIC's derived `icustays` table omits (928 additional 12-hour ICU transfers in the benchmark cohort, +0.2 percentage points).
- **ID types.** OMOP IDs are stored as unsigned 64-bit hashes (`UBIGINT`), while the CDM specifies signed `bigint`. OHDSI tools such as Circe and PatientLevelPrediction cast or load IDs as signed integers, and about half the hashes fall outside that range; downstream analyses use a copy with converted IDs.
- **Seed documentation.** `ed_concept_map.csv` still lists concept 262 for admitted ED stays; the models assign 9203 to all ED stays. The seed documents the mapping, while the models hard-code the concept IDs.
- **Raw-data linkage.** 202,990 of 203,016 admitted ED stays match an admission (99.99%), and 39 of 205,504 ED patients are absent from `patients`; their 76 ED stays are not in OMOP.

## 8. Downstream use

The ED tables support the MIMIC-IV-ED benchmark (Xie et al., 2022) on OMOP:

- **Cohort:** 425,011 ED visits; 418,025 adult visits with ESI from 201,214 patients (benchmark v1.0: 441,437). The 1.6% excluded for missing ESI matches the benchmark's 1.7%.
- **Outcomes:** critical outcome 6.1% (benchmark 5.9%), with all outcome rates within 0.3 percentage points of the paper. Stay-level agreement with the benchmark's logic applied to the same raw data is at least 99.7% for every variable.
- **Models:** ESI alone gives an AUROC of 0.806, and models with the benchmark's 64 features reach 0.867–0.883, all within 0.010 of the published results.
- **OHDSI tools:** the cohort is reproduced with Capr/CohortGenerator, and the misclassification analysis uses FeatureExtraction, Cyclops and PatientLevelPrediction, which relies on the ID conversion described above.
