#!/usr/bin/env bash
#
# Downloads the 3-4-5 piece Syzygy tablebases and verifies them against
# checksums.md5.
#
# Usage:
#   ./download.sh [output-dir]
#
# The output dir defaults to the directory this script lives in.
# Files are placed into:
#   wdl/  (*.rtbw)
#   dtz/  (*.rtbz)
#
# checksums.md5 is expected next to this script.

set -uo pipefail

BASE_URL="http://tablebase.sesse.net/syzygy/3-4-5/"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-$SCRIPT_DIR}"
CHECKSUM_FILE="$SCRIPT_DIR/checksums.md5"

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

RETRIES=10
RETRY_DELAY=10
CONNECT_TIMEOUT=30
MAX_TIME=3600

mkdir -p "$OUT_DIR/wdl" "$OUT_DIR/dtz"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

dest_for() {
    local file="$1"

    case "$file" in
        *.rtbw)
            echo "$OUT_DIR/wdl/$file"
            ;;
        *.rtbz)
            echo "$OUT_DIR/dtz/$file"
            ;;
        *)
            return 1
            ;;
    esac
}

expected_checksum() {
    local target="$1"
    local line
    local hash
    local file

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"

        if [[ "$line" =~ ^[[:space:]]*([a-fA-F0-9]{32})[[:space:]]+\*?(.+)$ ]]; then
            hash="${BASH_REMATCH[1],,}"
            file="${BASH_REMATCH[2]}"

            # Trim trailing whitespace.
            file="${file%"${file##*[![:space:]]}"}"

            if [ "$file" = "$target" ]; then
                echo "$hash"
                return 0
            fi
        fi
    done < "$CHECKSUM_FILE"

    return 1
}

verify_file() {
    local file="$1"
    local path="$2"
    local expected
    local actual

    expected="$(expected_checksum "$file")" || return 2

    actual="$(md5sum "$path" | awk '{print $1}')" || return 2

    if [ "$actual" = "$expected" ]; then
        return 0
    fi

    return 1
}

download_file() {
    local file="$1"
    local destination="$2"
    local temporary="${destination}.part"

    # Remove stale partial download.
    rm -f "$temporary"

    echo "Downloading $file"

    if curl \
        -sS \
        -L \
        --fail \
        --retry "$RETRIES" \
        --retry-delay "$RETRY_DELAY" \
        --retry-all-errors \
        --connect-timeout "$CONNECT_TIMEOUT" \
        --max-time "$MAX_TIME" \
        -o "$temporary" \
        "$BASE_URL$file"
    then
        # Only make the file visible as complete after curl succeeds.
        mv "$temporary" "$destination"
        return 0
    fi

    echo "  download failed: $file" >&2
    rm -f "$temporary"
    return 1
}

# ---------------------------------------------------------------------------
# Validate checksum file
# ---------------------------------------------------------------------------

if [ ! -f "$CHECKSUM_FILE" ]; then
    echo "Checksum file not found: $CHECKSUM_FILE" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Download
# ---------------------------------------------------------------------------

echo "Fetching directory listing..."

listing="$(
    curl \
        -sS \
        --fail \
        --retry "$RETRIES" \
        --retry-delay "$RETRY_DELAY" \
        --retry-all-errors \
        --connect-timeout "$CONNECT_TIMEOUT" \
        "$BASE_URL"
)"

if [ $? -ne 0 ]; then
    echo "Failed to fetch $BASE_URL" >&2
    exit 1
fi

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
echo ""

downloaded=0
skipped=0
redownloaded=0
errors=0

for file in "${files[@]}"; do

    # Only accept plain filenames.
    case "$file" in
        */*)
            echo "Skipping unexpected path: $file" >&2
            continue
            ;;
    esac

    destination="$(dest_for "$file")"

    if [ -f "$destination" ]; then

        # If we have a checksum, verify the existing file before skipping.
        if verify_file "$file" "$destination"; then
            echo "Already verified: $file"
            skipped=$((skipped + 1))
            continue
        fi

        echo "Existing file failed checksum, re-downloading: $file"
        rm -f "$destination"
        redownloaded=$((redownloaded + 1))
    fi

    if download_file "$file" "$destination"; then
        downloaded=$((downloaded + 1))
    else
        errors=$((errors + 1))
    fi

    # Be polite to the shared tablebase server.
    sleep 1
done

echo ""
echo "================================"
echo "DOWNLOAD RESULTS"
echo "================================"
echo "Downloaded:     $downloaded"
echo "Already present: $skipped"
echo "Redownloaded:   $redownloaded"
echo "Errors:         $errors"
echo ""

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------

echo "Verifying checksums..."
echo ""

passed=0
failed=0
missing=0
unknown=0

while IFS= read -r line || [ -n "$line" ]; do

    line="${line%$'\r'}"

    # Expected format:
    # HASH  filename
    # HASH  *filename
    if [[ ! "$line" =~ ^[[:space:]]*([a-fA-F0-9]{32})[[:space:]]+\*?(.+)$ ]]; then
        continue
    fi

    expected="${BASH_REMATCH[1],,}"
    file="${BASH_REMATCH[2]}"

    # Trim trailing whitespace.
    file="${file%"${file##*[![:space:]]}"}"

    # Ignore anything that isn't a tablebase file.
    case "$file" in
        *.rtbw|*.rtbz)
            ;;
        *)
            continue
            ;;
    esac

    path="$(dest_for "$file")"

    if [ ! -f "$path" ]; then
        echo "MISSING  $file"
        missing=$((missing + 1))
        continue
    fi

    actual="$(md5sum "$path" | awk '{print $1}')"

    if [ "$actual" = "$expected" ]; then
        passed=$((passed + 1))
    else
        echo "FAILED   $file"
        echo "         expected: $expected"
        echo "         actual:   $actual"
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
echo "Unknown: $unknown"
echo "================================"
echo ""

if [ "$errors" -gt 0 ]; then
    echo "Some downloads failed. Run the script again to retry them." >&2
    exit 1
fi

if [ "$failed" -gt 0 ] || [ "$missing" -gt 0 ]; then
    echo "Checksum verification failed." >&2
    exit 1
fi

echo "All files passed."
exit 0