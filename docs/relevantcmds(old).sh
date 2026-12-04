#!/usr/bin/env bash
# =============================================================================
# MIMIC-IV 3.1 (+ MIMIC-IV-ED 2.2) -> OMOP CDM with dbt_mimic_omop_ed (DuckDB)
# Commands actually used, in order, with the fixes that were needed.
# Repo: ~/Documents/Github/dbt_mimic_omop_ed  (fork of CogStack/dbt_mimic_omop)
# Machine: Fedora 43, Ryzen 7 7800X3D (16 threads), 30 GB RAM, btrfs root
# NOTE: this is a log of steps, not a script to run top-to-bottom.
#       Several steps are one-time only (marked ONE-TIME).
# =============================================================================

REPO=~/Documents/Github/dbt_mimic_omop_ed
DATA="/run/media/Max_Vo/Simple Volume/datasets"      # external NTFS drive
cd "$REPO"

# -----------------------------------------------------------------------------
# 0. Python environment
#    dbt does NOT run on Python 3.14 (mashumaro "UnserializableField" error).
#    Pin 3.12 before syncing.
# -----------------------------------------------------------------------------
uv python install 3.12
uv python pin 3.12            # writes .python-version
uv sync                       # (re)builds .venv on 3.12
uv run python --version       # Python 3.12.x
uv run dbt --version          # dbt-core 1.11.x, duckdb adapter 1.10.x

# -----------------------------------------------------------------------------
# 1. MIMIC source files (ONE-TIME)
#    Fedora's unzip falsely flags the large PhysioNet zips as zip bombs.
# -----------------------------------------------------------------------------
cd "$DATA"
UNZIP_DISABLE_ZIPBOMB_DETECTION=TRUE unzip -o mimic-iv-3.1.zip    -d mimic_src
UNZIP_DISABLE_ZIPBOMB_DETECTION=TRUE unzip -o mimic-iv-ed-2.2.zip -d mimic_src

# Verify against PhysioNet checksums (no output = all OK)
(cd mimic_src/mimic-iv-3.1    && sha256sum -c --quiet SHA256SUMS.txt)
(cd mimic_src/mimic-iv-ed-2.2 && sha256sum -c --quiet SHA256SUMS.txt)
# emar_detail.csv.gz failed once -> re-extracted that single file with Python:
python3 -c "import zipfile; zipfile.ZipFile('mimic-iv-3.1.zip').extract('mimic-iv-3.1/hosp/emar_detail.csv.gz','mimic_src')"
(cd mimic_src/mimic-iv-3.1 && grep emar_detail SHA256SUMS.txt | sha256sum -c)

# Link files into the repo. The loader globs data/mimic/**/*.csv.gz and does NOT
# follow symlinked FOLDERS inside data/mimic, so link each FILE individually.
SRC="$DATA/mimic_src"
DST="$REPO/data/mimic"
cd "$SRC"
find . -name '*.csv.gz' | while read -r f; do
  mkdir -p "$DST/$(dirname "$f")"
  ln -s "$SRC/${f#./}" "$DST/$f"
done
cd "$REPO"
# Expect 37 files: hosp 22, icu 9, ed 6
python3 -c "from pathlib import Path; fs=list(Path('data/mimic').glob('**/*.csv.gz')); print(len(fs), sorted({f.parent.name for f in fs}))"

# -----------------------------------------------------------------------------
# 2. DuckDB settings (profiles.yml) and disk (ONE-TIME)
#    Final settings block (do NOT set temp_directory: dbt-duckdb re-applies it
#    per connection and DuckDB errors "Cannot switch temporary directory after
#    the current one has been used"). Default spill dir is
#    data/mimic_to_omop.duckdb.tmp/ next to the database.
#
#      settings:
#        preserve_insertion_order: false
#        memory_limit: '18GB'
#        max_memory: '18GB'
#
#    Turn off btrfs copy-on-write for the database folder (before the .duckdb
#    file exists):
# -----------------------------------------------------------------------------
chattr +C data

# -----------------------------------------------------------------------------
# 3. Athena vocabularies (ONE-TIME)
#    18 selected on athena.ohdsi.org: SNOMED, ICD9CM, ICD9Proc, ICD10CM,
#    ICD10PCS, HCPCS, LOINC, RxNorm, RxNorm Extension, NDC, ATC, Gender, Race,
#    Ethnicity, CMS Place of Service, DRG, ABMS, OMOP Extension (CPT4 skipped).
# -----------------------------------------------------------------------------
mkdir -p data/athena_vocabulary
unzip "/home/Max_Vo/Downloads/vocabulary_download_v5_{c1497e64-0c0a-455a-bdd5-544a7bfcdfd5}_1796175883382.zip" \
  -d data/athena_vocabulary
ls -lh data/athena_vocabulary        # 12 CSVs, ~3.8 GB

# All 25 vocabularies present? (18 selected + 7 OMOP built-ins)
python3 - <<'PY'
import csv
need = ["SNOMED","ICD9CM","ICD9Proc","ICD10CM","ICD10PCS","HCPCS","LOINC","RxNorm",
        "RxNorm Extension","NDC","ATC","Gender","Race","Ethnicity","CMS Place of Service",
        "DRG","ABMS","OMOP Extension",
        "UCUM","Visit","Type Concept","Domain","Concept Class","Relationship","Vocabulary"]
p = "data/athena_vocabulary/VOCABULARY.csv"
have = {r["vocabulary_id"]: r["vocabulary_version"] for r in csv.DictReader(open(p), delimiter="\t")}
for v in need:
    print(("OK      " if v in have else "MISSING ") + v + ("  " + have[v] if v in have else ""))
PY

# ED concepts present and standard? Columns: concept_id, name, domain,
# vocabulary, class, standard_concept (6th), concept_code, valid_start_date
grep -P "\t(75636-1|8661-1|72514-3|8867-4|9279-1|8480-6|8462-4|8310-5|59408-5)\t" \
  data/athena_vocabulary/CONCEPT.csv | cut -f1-8
grep -P "^(9203|262)\t" data/athena_vocabulary/CONCEPT.csv | cut -f1-8
# Result: all 11 standard (S). ESI = 46235367 (LOINC 75636-1),
# chief complaint = 3019237, ER visit = 9203, ER+inpatient = 262.

# -----------------------------------------------------------------------------
# 4. Project files for the ED work (ONE-TIME)
#    ed_concept_map.csv goes in seeds/, NOT data/custom_mappings/:
#    load_vocabularies_to_duckdb.py reads data/custom_mappings/*.csv into ONE
#    table (athena.custom_mappings, 16 columns); a file with other columns
#    breaks it.
# -----------------------------------------------------------------------------
mkdir -p docs seeds
mv ~/Downloads/vocabularies.md docs/
mv ~/Downloads/ed_concept_map.csv seeds/
ls data/custom_mappings/ | grep -v '^gcpt_'     # should print nothing

# -----------------------------------------------------------------------------
# 5. Load vocabularies into DuckDB (ONE-TIME: custom_mappings uses plain
#    CREATE TABLE and fails if run twice)
# -----------------------------------------------------------------------------
uv run python load_vocabularies_to_duckdb.py

uv run python - <<'PY'
import duckdb
c = duckdb.connect("data/mimic_to_omop.duckdb", read_only=True)
for t in ["CONCEPT","CONCEPT_RELATIONSHIP","CONCEPT_ANCESTOR","VOCABULARY","custom_mappings"]:
    print(f"{t:22s}", c.sql(f"select count(*) from athena.{t}").fetchone()[0])
print("custom_mappings columns:", len(c.sql("select * from athena.custom_mappings limit 0").columns))
print(c.sql("select concept_id, concept_name, standard_concept from athena.CONCEPT where concept_id in (46235367, 3019237, 9203)").fetchall())
PY
# Result: CONCEPT 5,762,066 | CONCEPT_RELATIONSHIP 39,821,334 |
# CONCEPT_ANCESTOR 41,957,404 | VOCABULARY 55 | custom_mappings 5,107 rows, 16 cols

# -----------------------------------------------------------------------------
# 6. Load raw MIMIC tables into DuckDB (schema "mimic"; skips existing tables,
#    so drop a half-loaded table before re-running)
# -----------------------------------------------------------------------------
uv run python load_mimic_to_duckdb.py           # 37 tables

uv run python - <<'PY'
import duckdb
c = duckdb.connect("data/mimic_to_omop.duckdb", read_only=True)
q = lambda s: c.sql(s).fetchone()[0]
for t in ["patients","admissions","icustays","labevents","chartevents","edstays","triage"]:
    print(f"{t:12s} {q(f'select count(*) from mimic.{t}'):>13,}")
print("\n--- ED linkage ---")
print("ED stays with an hadm_id:      ", f"{q('select count(*) from mimic.edstays where hadm_id is not null'):,}")
print("  ...matching an admission:     ", f"{q('select count(*) from mimic.edstays e join mimic.admissions a using (hadm_id)'):,}")
print("ED patients found in patients:  ", f"{q('select count(distinct e.subject_id) from mimic.edstays e join mimic.patients p using (subject_id)'):,}",
      "of", f"{q('select count(distinct subject_id) from mimic.edstays'):,}")
print("triage rows with an ESI level:  ", f"{q('select count(acuity) from mimic.triage'):,}")
PY
# Result: patients 364,627 | admissions 546,028 | icustays 94,458 |
# labevents 158,374,764 | chartevents 432,997,491 | edstays 425,087 | triage 425,087
# ED linkage: 203,016 admitted stays, 202,990 match an admission (99.99%);
# 205,465 of 205,504 ED patients in patients; 418,100 triage rows with ESI.

# -----------------------------------------------------------------------------
# 7. dbt connection + seed
# -----------------------------------------------------------------------------
uv run dbt debug --profiles-dir .       # All checks passed
uv run dbt seed  --profiles-dir .       # omop.ed_concept_map, 11 rows
# (MissingArgumentsPropertyInGenericTestDeprecation warnings are harmless)

# -----------------------------------------------------------------------------
# 8. Full ETL run, inside tmux
#    Start tmux FIRST, then type the dbt command inside it. Pasting
#    "tmux new" together with the command ran dbt twice -> DuckDB lock error.
#    Detach: Ctrl+B then D (never Ctrl+C).  Re-attach: tmux attach -t etl
# -----------------------------------------------------------------------------
tmux new -s etl                       # (or: tmux attach -t etl)
# --- inside tmux ---
uv run dbt run --profiles-dir . \
  --exclude tag:mimic_cxr image_occurrence image_feature \
            note note_nlp stg__discharge stg__radiology \
            stg__discharge_annotations stg__radiology_annotations \
  2>&1 | tee etl_run.log
# First run: PASS=73 ERROR=4 SKIP=14 (temp_directory error; removed setting).

# Re-run only errored + skipped models from the last run:
uv run dbt retry --profiles-dir . 2>&1 | tee etl_retry.log
# Result: PASS=14 ERROR=1 (observation_period) SKIP=3. visit_detail ~19 min.

# Progress / status from another terminal:
pgrep -af "dbt (retry|run)"           # running?
tail -n 5 etl_retry.log               # current model
grep "Done. PASS" etl_retry.log       # finished?

# -----------------------------------------------------------------------------
# 9. Fix observation_period (bug in the port: the model still used OHDSI
#    lineage columns unit_id / load_table_id / load_row_id / trace_id, which
#    the gold tables and the model's dbt contract no longer have)
# -----------------------------------------------------------------------------
F=models/gold/observation_period/observation_period.sql
cp "$F" "$F.bak"

# 9a. The 10 source branches read src.unit_id, which no gold table has.
#     unit_id is only used for intermediate grouping, so a fixed label is safe.
grep -n "unit_id" "$F"                                    # nothing filters on it
sed -i 's/src\.unit_id AS unit_id/'"'"'event_table'"'"' AS unit_id/g; s/, src\.unit_id//g' "$F"
grep -c "src.unit_id" "$F"                                # should print 0

# 9b. Final SELECT must match the contract in models/gold/observation_period/*.yml:
#     5 columns, period_type_concept_id UBIGINT; drop the 4 lineage columns.
python3 - "$F" <<'PY'
import sys, re
p = sys.argv[1]; t = open(p).read()
new, n = re.subn(
    r"32828 AS period_type_concept_id,.*?NULL AS trace_id\s*\n",
    "CAST(32828 AS UBIGINT) AS period_type_concept_id  -- 32828 EHR episode record\n",
    t, flags=re.S)
print("replaced" if n == 1 else f"NOT FOUND ({n} matches), file unchanged")
if n == 1: open(p, "w").write(new)
PY
tail -n 10 "$F"

uv run dbt run --profiles-dir . -s observation_period+ 2>&1 | tee etl_retry2.log
# Result: observation_period OK. The 3 metrics tables (me_total, me_mapping_rate,
# me_persons_visits) fail because they reference note / image_occurrence,
# which were excluded on purpose. Optional QA tables; nothing depends on them.

git add "$F"
git commit -m "Fix observation_period: drop lineage columns absent from gold tables, match contract types"

# -----------------------------------------------------------------------------
# 10. QA of the finished OMOP tables (schema omop_gold)
# -----------------------------------------------------------------------------
uv run python - <<'PY'
import duckdb
c = duckdb.connect("data/mimic_to_omop.duckdb", read_only=True)
q = lambda s: c.sql(s).fetchone()[0]
checks = {"person":None, "observation_period":None, "visit_occurrence":"visit_concept_id",
          "visit_detail":"visit_detail_concept_id", "condition_occurrence":"condition_concept_id",
          "procedure_occurrence":"procedure_concept_id", "drug_exposure":"drug_concept_id",
          "measurement":"measurement_concept_id", "observation":"observation_concept_id", "death":None}
print(f"{'table':22s} {'rows':>14s}  mapped")
for t, col in checks.items():
    n = q(f"select count(*) from omop_gold.{t}")
    m = f"{100*q(f'select avg(({col} <> 0)::int) from omop_gold.{t}'):5.1f}%" if col and n else ""
    print(f"{t:22s} {n:>14,}  {m}")
PY
# Result: person 364,627 | observation_period 318,265 | visit_occurrence 2,922,008 (18.4%)
# visit_detail 1,884,791 (49.4%) | condition 5,454,215 (100%) | procedure 6,562,893 (100%)
# drug 39,610,462 (96.7%) | measurement 296,705,150 (95.9%) | observation 13,911,742 (100%)
# death 38,301

# Visit types, with names. Non-zero rows (~538,833) = hospital admissions;
# concept 0 (~2.38 M) = lab/microbiology-only "visits" outside an admission.
uv run python -c "import duckdb; c=duckdb.connect('data/mimic_to_omop.duckdb', read_only=True); print(c.sql('select v.visit_concept_id, c.concept_name, count(*) n from omop_gold.visit_occurrence v left join athena.concept c on c.concept_id=v.visit_concept_id group by all order by n desc'))"

# -----------------------------------------------------------------------------
# Next: models/ed/ dbt models to bring mimic.edstays + mimic.triage into OMOP
# (visit_occurrence 9203 per ED stay, linked to admissions; measurement;
#  observation), using {{ ref('ed_concept_map') }}.
# -----------------------------------------------------------------------------
