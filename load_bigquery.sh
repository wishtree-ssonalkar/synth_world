#!/usr/bin/env bash
# Load the delivered synthetic tables into BigQuery (raw layer).
# Usage: ./load_bigquery.sh <gcp-project> <dataset> <path-to-delivered-dir> [location]
set -euo pipefail
PROJECT="$1"; DATASET="$2"; DIR="$3"; LOCATION="${4:-asia-south1}"

bq --project_id="$PROJECT" --location="$LOCATION" mk --dataset --if_not_exists "$PROJECT:$DATASET" || true
for f in "$DIR"/*.parquet; do
  t=$(basename "$f" .parquet)
  echo "Loading $t ..."
  bq --project_id="$PROJECT" --location="$LOCATION" load --replace --source_format=PARQUET \
     "$DATASET.$t" "$f"
done
echo "Done. Keep answer_key/ out of the engine's project or dataset."
