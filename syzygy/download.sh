#!/usr/bin/env bash
#
# Download the 3-4-5 piece Syzygy tablebases from tablebase.sesse.net.
#
# Usage:
#   ./download.sh [output-dir]
#
# Output:
#   <output-dir>/wdl/*.rtbw
#   <output-dir>/dtz/*.rtbz
#
# checksums.md5 must be next to this script.
#

set -uo pipefail

BASE_URL="http://tablebase.sesse.net/syzygy/3-4-5/"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR}"
CHECKSUM_FILE="$SCRIPT_DIR/checksums.md5"

mkdir -p "$OUT_DIR/wdl" "$OUT_DIR/dtz"

# ---------------------------------------------------------------------------
# Check dependencies
# ---------------------------------------------------------------------------

if ! command -v wget >/dev/null 2>&1; then
    echo "wget is not installed."
    echo "Install it with:"
    echo "  apt update && apt install -y wget"
    exit 1
fi

if ! command -v md5sum >/dev/null 2>&1; then
    echo "md5sum is not available."
    exit 1
fi

if [ ! -f "$CHECKSUM_FILE" ]; then
    echo "Checksum file not found:"
    echo "  $CHECKSUM_FILE"
    exit 1
fi

# ---------------------------------------------------------------------------
# Download
# ---------------------------------------------------------------------------

echo "================================"
echo "Syzygy 3-4-5 downloader"
echo "================================"
echo ""
echo "Source:"
echo "  $BASE_URL"
echo ""
echo "Output:"
echo "  $OUT_DIR"
echo ""

TEMP_DIR="$OUT_DIR/.download"

mkdir -p "$TEMP_DIR"

echo "Downloading tablebases..."
echo ""

#
# Download the directory into a temporary directory.
#
# -r       recursive
# -np      don't ascend to parent directories
# -nd      don't recreate remote directory structure
# -c       continue partial downloads
# -A       only download Syzygy files
# -t 10    retry failed downloads
# -T 30    30 second network timeout
#
if ! wget \
    -r \
    -np \
    -nd \
    -c \
    -t 10 \
    -T 30 \
    -A '*.rtbw,*.rtbz' \
    -P "$TEMP_DIR" \
    "$BASE_URL"
then
    echo ""
    echo "wget reported one or more download errors."
    echo "You can simply run this script again to resume."
fi

echo ""

# ---------------------------------------------------------------------------
# Move files into wdl/ and dtz/
# ---------------------------------------------------------------------------

downloaded=0

shopt -s nullglob

for file in "$TEMP_DIR"/*.rtbw; do
    filename="$(basename "$file")"
    mv -f "$file" "$OUT_DIR/wdl/$filename"
    downloaded=$((downloaded + 1))
done

for file in "$TEMP_DIR"/*.rtbz; do
    filename="$(basename "$file")"
    mv -f "$file" "$OUT_DIR/dtz/$filename"
    downloaded=$((downloaded + 1))
done

shopt -u nullglob

echo "Files downloaded/moved: $downloaded"

# Remove temporary directory if empty.
rmdir "$TEMP_DIR" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Verify checksums
# ---------------------------------------------------------------------------

echo ""
echo "================================"
echo "Verifying checksums"
echo "================================"
echo ""

passed=0
failed=0
missing=0

while IFS= read -r line || [ -n "$line" ]; do

    # Remove Windows CR if checksums.md5 came from Windows.
    line="${line%$'\r'}"

    # Expected:
    #
    #   HASH  filename
    #
    # or:
    #
    #   HASH  *filename
    #
    if [[ ! "$line" =~ ^[[:space:]]*([a-fA-F0-9]{32})[[:space:]]+\*?(.+)$ ]]; then
        continue
    fi

    expected="${BASH_REMATCH[1],,}"
    filename="${BASH_REMATCH[2]}"

    # Trim trailing whitespace.
    filename="${filename%"${filename##*[![:space:]]}"}"

    case "$filename" in
        *.rtbw)
            path="$OUT_DIR/wdl/$filename"
            ;;
        *.rtbz)
            path="$OUT_DIR/dtz/$filename"
            ;;
        *)
            continue
            ;;
    esac

    if [ ! -f "$path" ]; then
        echo "MISSING  $filename"
        missing=$((missing + 1))
        continue
    fi

    actual="$(md5sum "$path" | awk '{print $1}')"

    if [ "$actual" = "$expected" ]; then
        echo "OK       $filename"
        passed=$((passed + 1))
    else
        echo "FAILED   $filename"
        echo "         expected: $expected"
        echo "         actual:   $actual"

        failed=$((failed + 1))
    fi

done < "$CHECKSUM_FILE"

# ---------------------------------------------------------------------------
# Results
# ---------------------------------------------------------------------------

echo ""
echo "================================"
echo "RESULTS"
echo "================================"
echo "Passed:  $passed"
echo "Failed:  $failed"
echo "Missing: $missing"
echo "================================"
echo ""

if [ "$failed" -gt 0 ] || [ "$missing" -gt 0 ]; then
    echo "Verification failed."
    echo ""
    echo "Run the script again to resume missing/failed downloads."
    exit 1
fi

echo "All tablebases passed checksum verification."
echo ""
exit 0