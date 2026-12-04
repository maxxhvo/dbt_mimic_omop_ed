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
    src.arrival_transport                     AS admission_location,  -- ambulance / walk in ...
    src.disposition                           AS discharge_location,  -- home / admitted / expired ...
    CONCAT(CAST(src.subject_id AS TEXT), '|ed|', CAST(src.stay_id AS TEXT)) AS source_value,
    --
    'visit.edstays'                           AS unit_id,
    'edstays'                                 AS load_table_id,
    src.stay_id                               AS load_row_id,
    json_object('stay_id', src.stay_id)::TEXT AS trace_id
FROM {{ source('mimic', 'edstays') }} AS src
WHERE src.intime IS NOT NULL
