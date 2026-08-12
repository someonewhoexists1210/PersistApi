$root = "C:\Users\darsh\OneDrive\Desktop\Coding\DeepPly\StockfishWorker\syzygy"
$checksumFile = Join-Path $root "checksums.md5"

if (-not (Test-Path $checksumFile)) {
    Write-Host "Checksum file not found: $checksumFile" -ForegroundColor Red
    exit 1
}

$passed = 0
$failed = 0
$missing = 0

Write-Host "Reading checksums..."
Write-Host ""

foreach ($line in Get-Content $checksumFile) {

    # Expected format:
    # HASH  filename
    if ($line -notmatch '^\s*([a-fA-F0-9]{32})\s+[* ]?(.+?)\s*$') {
        continue
    }

    $expected = $matches[1].ToLower()
    $file = $matches[2].Trim()

    # Ignore anything that isn't a tablebase file
    if ($file -notmatch '\.(rtbw|rtbz)$') {
        continue
    }

    if ($file.EndsWith(".rtbw")) {
        $path = Join-Path $root "wdl\$file"
    }
    else {
        $path = Join-Path $root "dtz\$file"
    }

    if (-not (Test-Path $path)) {
        Write-Host "MISSING  $file" -ForegroundColor Yellow
        $missing++
        continue
    }

    $actual = (Get-FileHash -Path $path -Algorithm MD5).Hash.ToLower()

    if ($actual -eq $expected) {
        Write-Host "OK       $file" -ForegroundColor Green
        $passed++
    }
    else {
        Write-Host "FAILED   $file" -ForegroundColor Red
        Write-Host "         Expected: $expected"
        Write-Host "         Actual:   $actual"
        $failed++
    }
}

Write-Host ""
Write-Host "================================"
Write-Host "CHECKSUM RESULTS"
Write-Host "================================"
Write-Host "Passed:  $passed"
Write-Host "Failed:  $failed"
Write-Host "Missing: $missing"
Write-Host ""

if ($failed -gt 0 -or $missing -gt 0) {
    exit 1
}

Write-Host "All files passed." -ForegroundColor Green
exit 0