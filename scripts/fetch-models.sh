#!/usr/bin/env bash
# Downloads the recognition models and Stockfish networks into ios/ChessLens/Models.
# Set CHESSLENS_MODELS_URL to use a different release.
set -euo pipefail
cd "$(dirname "$0")/../ios/ChessLens/Models"
RELEASE="${CHESSLENS_MODELS_URL:-https://github.com/mattogn/ChessLens/releases/download/models-v1}"
NETS="https://tests.stockfishchess.org/api/nn"

fetch() {  # url, file, sha256
  if [ -f "$2" ] && echo "$3  $2" | shasum -a 256 -c --status; then echo "ok    $2"; return; fi
  echo "fetch $2"
  curl -fL --retry 3 -o "$2.part" "$1"
  echo "$3  $2.part" | shasum -a 256 -c --status || { echo "checksum mismatch for $2"; rm -f "$2.part"; exit 1; }
  mv "$2.part" "$2"
}

while read -r file sha source; do
  [ -z "$file" ] && continue
  if [ "$source" = "nets" ]; then fetch "$NETS/$file" "$file" "$sha"; else fetch "$RELEASE/$file" "$file" "$sha"; fi
done < ../../../scripts/models.sha256
echo "All models are in ios/ChessLens/Models."
