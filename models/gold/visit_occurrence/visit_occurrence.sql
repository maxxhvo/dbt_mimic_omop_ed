SELECT
    src.visit_occurrence_id AS visit_occurrence_id,
    per.person_id AS person_id,
    -- 9203 is the concept_id for "Emergency Room Visit", OMOP's standard concept for an ED encounter
    CASE WHEN src.unit_id = 'visit.edstays' THEN 9203   
        ELSE COALESCE(lat.target_concept_id, 0) END AS visit_concept_id,
    --
    CAST(src.start_datetime AS DATE) AS visit_start_date,
    src.start_datetime AS visit_start_datetime,
    CAST(src.end_datetime AS DATE) AS visit_end_date,
    src.end_datetime AS visit_end_datetime,
    32817 AS visit_type_concept_id,   -- EHR Type Concept Standard
    prov.provider_id AS provider_id,
    cs.care_site_id AS care_site_id,
    src.source_value AS visit_source_value, -- it should be an ID for visits
    COALESCE(lat.source_concept_id, 0) AS visit_source_concept_id, -- it is where visit_concept_id comes from
    CASE
        WHEN src.admission_location IS NOT NULL
        THEN COALESCE(la.target_concept_id, 0)
        ELSE NULL
    END AS admitted_from_concept_id,
    src.admission_location AS admitted_from_source_value,
    CASE
        WHEN src.discharge_location IS NOT NULL THEN COALESCE(ld.target_concept_id, 0)
        ELSE NULL
    END AS discharged_to_concept_id,
    src.discharge_location AS discharged_to_source_value,
    LAG(src.visit_occurrence_id) OVER (
        PARTITION BY subject_id, hadm_id
        ORDER BY start_datetime,
                 CASE WHEN src.unit_id = 'visit.edstays' THEN 0 ELSE 1 END   
                 -- ED stay first on ties; there are still some ED visits that occur after admission begins
    ) AS preceding_visit_occurrence_id
FROM
    {{ ref("int__lk_visit_clean") }} AS src
INNER JOIN
    {{ ref("person") }} AS per
        ON CAST(src.subject_id AS TEXT) = per.person_source_value
LEFT JOIN
    {{ ref("int__lk_visit_concept") }} AS lat
        ON lat.source_code = src.admission_type
LEFT JOIN
    {{ ref("int__lk_visit_concept") }} AS la
        ON la.source_code = src.admission_location
LEFT JOIN
    {{ ref("int__lk_visit_concept") }} AS ld
        ON ld.source_code = src.discharge_location
LEFT JOIN
    {{ ref("care_site") }} AS cs
        ON cs.care_site_name = 'BIDMC' -- Beth Israel hospital for all
LEFT JOIN {{ ref("provider") }} AS prov
    ON src.provider_id = prov.provider_id