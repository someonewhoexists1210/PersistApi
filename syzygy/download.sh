#!/usr/bin/env bash
#
# Downloads the 3-4-5 piece Syzygy tablebases and verifies them against
# checksums.md5. Ubuntu equivalent of download.ps1 + check.ps1 combined.
#
# Usage:
#   ./download.sh [output-dir]
#
# The output dir defaults to the directory this script lives in, and gets
# wdl/ (.rtbw) and dtz/ (.rtbz) subdirectories. checksums.md5 is expected
# next to this script.

set -uo pipefail

BASE_URL="http://tablebase.sesse.net/syzygy/3-4-5/"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR}"
CHECKSUM_FILE="$SCRIPT_DIR/checksums.md5"

mkdir -p "$OUT_DIR/wdl" "$OUT_DIR/dtz"

# Route a tablebase file to its subdirectory by extension.
dest_for() {
    case "$1" in
        *.rtbw) echo "$OUT_DIR/wdl/$1" ;;
        *)      echo "$OUT_DIR/dtz/$1" ;;
    esac
}

# ---------------------------------------------------------------- download ----

echo "Fetching directory listing..."
listing="$(curl -sS --fail --retry 3 "$BASE_URL")" || {
    echo "Failed to fetch $BASE_URL" >&2
    exit 1
}

mapfile -t files < <(
    grep -oE 'href="[^"]+\.(rtbw|rtbz)"' <<< "$listing" |
        sed -E 's/^href="//; s/"$//' |
        sort -u
)

if [ "${#files[@]}" -eq 0 ]; then
    echo "No tablebase files found in the listing." >&2
    exit 1
fi

echo "Found ${#files[@]} tablebase files."

downloaded=0
skipped=0
errors=0

for file in "${files[@]}"; do
    destination="$(dest_for "$file")"

    if [ -f "$destination" ]; then
        skipped=$((skipped + 1))
        continue
    fi

    echo "Downloading $file"
    if curl -sS -L --fail --retry 3 -o "$destination" "$BASE_URL$file"; then
        downloaded=$((downloaded + 1))
    else
        echo "  download failed: $file" >&2
        rm -f "$destination"
        errors=$((errors + 1))
    fi
    sleep 1
done

echo ""
echo "Downloaded: $downloaded   Already present: $skipped   Errors: $errors"

# ------------------------------------------------------------------ verify ----

if [ ! -f "$CHECKSUM_FILE" ]; then
    echo "Checksum file not found: $CHECKSUM_FILE" >&2
    exit 1
fi

echo ""
echo "Verifying checksums..."

passed=0
failed=0
missing=0

while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"

    # Expected format: HASH  filename   (the * marks binary mode, if present)
    if [[ ! "$line" =~ ^[[:space:]]*([a-fA-F0-9]{32})[[:space:]]+\*?(.+)$ ]]; then
        continue
    fi

    expected="${BASH_REMATCH[1],,}"
    file="${BASH_REMATCH[2]}"
    file="${file%"${file##*[![:space:]]}"}"   # trim trailing whitespace

    # Ignore anything that isn't a tablebase file
    case "$file" in
        *.rtbw|*.rtbz) ;;
        *) continue ;;
    esac

    path="$(dest_for "$file")"

    if [ ! -f "$path" ]; then
        echo "MISSING  $file"
        missing=$((missing + 1))
        continue
    fi

    actual="$(md5sum "$path" | cut -d' ' -f1)"

    if [ "$actual" = "$expected" ]; then
        passed=$((passed + 1))
    else
        echo "FAILED   $file (expected $expected, got $actual)"
        failed=$((failed + 1))
    fi
done < "$CHECKSUM_FILE"

echo ""
echo "================================"
echo "CHECKSUM RESULTS"
echo "================================"
echo "Passed:  $passed"
echo "Failed:  $failed"
echo "Missing: $missing"
echo ""

if [ "$failed" -gt 0 ] || [ "$missing" -gt 0 ]; then
    exit 1
fi

echo "All files passed."
exit 0
