-- MIMIC-IV-ED triage ESI level and chief complaint, one row per ED stay x item.
-- Added to the gold observation table as its own UNION ALL branch. Dated at ED arrival.
WITH tri AS (
    SELECT
        t.subject_id,
        t.stay_id,
        CAST(e.intime AS TIMESTAMP) AS start_datetime,
        t.acuity,
        t.chiefcomplaint
    FROM {{ source('mimic', 'triage') }} AS t
    INNER JOIN {{ source('mimic', 'edstays') }} AS e
        ON e.stay_id = t.stay_id
)

-- ESI level (1 = most urgent ... 5 = least), LOINC 75636-1
SELECT
    hash('ed_triage', stay_id, 'triage.acuity') AS observation_id,
    subject_id, stay_id, start_datetime,
    'triage.acuity'            AS source_code,
    46235367                   AS target_concept_id,
    acuity                     AS value_as_number,
    CAST(NULL AS VARCHAR)      AS value_as_string
FROM tri
WHERE acuity IS NOT NULL

UNION ALL

-- Chief complaint, LOINC 8661-1; OMOP value_as_string is VARCHAR(60), so text is cut at 60 characters
SELECT
    hash('ed_triage', stay_id, 'triage.chiefcomplaint'),
    subject_id, stay_id, start_datetime,
    'triage.chiefcomplaint',
    3019237,
    CAST(NULL AS DOUBLE),
    LEFT(TRIM(chiefcomplaint), 60)
FROM tri
WHERE chiefcomplaint IS NOT NULL AND TRIM(chiefcomplaint) <> ''
