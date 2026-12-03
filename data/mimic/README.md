Download the MIMIC-IV dataset with the command:

wget -r -N -c -np --user < username > --ask-password https://physionet.org/files/mimiciv/3.1/

Download the MIMIC-IV note dataset with the command:

wget -r -N -c -np --user < username > --ask-password https://physionet.org/files/mimic-iv-note/2.2/


For Symlinks

SRC="path to data"
DST="~/Github/dbt_mimic_omop/data/mimic"

find . -name '*.csv.gz' | while read -r f; do
  mkdir -p "$DST/$(dirname "$f")"
  ln -s "$SRC/${f#./}" "$DST/$f"
done

NOTE:

btrfs's copy-on-write fragments large database files badly over time. Turn it off for the data/ folder before the database file is created:

RUN ONCE: 
uv sync
uv run python load_vocabularies_to_duckdb.py

CHECK:

