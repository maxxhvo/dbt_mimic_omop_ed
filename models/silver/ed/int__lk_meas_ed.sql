-- MIMIC-IV-ED triage vitals and pain, one row per ED stay x measurement.
-- Added to the gold measurement table as its own UNION ALL branch.
-- Dated at ED arrival (edstays.intime): triage happens on arrival and has no timestamp of its own.
WITH tri AS (
    SELECT
        t.subject_id,
        t.stay_id,
        CAST(e.intime AS TIMESTAMP) AS start_datetime,
        t.temperature, t.heartrate, t.resprate, t.o2sat, t.sbp, t.dbp, t.pain
    FROM {{ source('mimic', 'triage') }} AS t
    INNER JOIN {{ source('mimic', 'edstays') }} AS e
        ON e.stay_id = t.stay_id
),

long AS (
    --         source_code          LOINC concept       value                      raw value text                 unit concept   unit text
    SELECT subject_id, stay_id, start_datetime, 'triage.heartrate'   AS source_code, 3027018  AS target_concept_id, heartrate   AS value_as_number, CAST(heartrate AS VARCHAR)   AS value_source_value, 8541 AS unit_concept_id, '/min' AS unit_source_value FROM tri
    UNION ALL
    SELECT subject_id, stay_id, start_datetime, 'triage.resprate',                   3024171,                      resprate,                      CAST(resprate AS VARCHAR),                         8541,                     '/min'                     FROM tri
    UNION ALL
    SELECT subject_id, stay_id, start_datetime, 'triage.sbp',                        3004249,                      sbp,                           CAST(sbp AS VARCHAR),                              8876,                     'mmHg'                     FROM tri
    UNION ALL
    SELECT subject_id, stay_id, start_datetime, 'triage.dbp',                        3012888,                      dbp,                           CAST(dbp AS VARCHAR),                              8876,                     'mmHg'                     FROM tri
    UNION ALL
    SELECT subject_id, stay_id, start_datetime, 'triage.temperature',                3020891,                      temperature,                   CAST(temperature AS VARCHAR),                      9289,                     'degF'                     FROM tri
    UNION ALL
    SELECT subject_id, stay_id, start_datetime, 'triage.o2sat',                      40762499,                     o2sat,                         CAST(o2sat AS VARCHAR),                            8554,                     '%'                        FROM tri
    UNION ALL
    -- pain is free text in MIMIC: keep a number only when it is a valid 0-10 score; the raw text is kept either way
    SELECT subject_id, stay_id, start_datetime, 'triage.pain',                       43055141,
           CASE WHEN TRY_CAST(pain AS DOUBLE) BETWEEN 0 AND 10 THEN TRY_CAST(pain AS DOUBLE) END,
           LEFT(TRIM(pain), 50),                                                                                 NULL,                     NULL                       FROM tri
)

SELECT
    hash('ed_triage', stay_id, source_code) AS measurement_id,
    subject_id,
    stay_id,
    start_datetime,
    source_code,
    target_concept_id,
    value_as_number,
    value_source_value,
    unit_concept_id,
    unit_source_value
FROM long
WHERE value_as_number IS NOT NULL
   OR (value_source_value IS NOT NULL AND value_source_value <> '')
