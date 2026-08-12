$baseUrl = "http://tablebase.sesse.net/syzygy/3-4-5/"
$outDir = "C:\Users\darsh\OneDrive\Desktop\Coding\DeepPly\StockfishWorker\syzygy"

New-Item -ItemType Directory -Force -Path "$outDir\wdl" | Out-Null
New-Item -ItemType Directory -Force -Path "$outDir\dtz" | Out-Null

# Get directory listing
$html = curl.exe -s $baseUrl

# Extract tablebase filenames
$files = [regex]::Matches($html, 'href="([^"]+\.(?:rtbw|rtbz))"') |
    ForEach-Object { $_.Groups[1].Value } |
    Sort-Object -Unique

Write-Host "Found $($files.Count) tablebase files."

foreach ($file in $files) {
    $url = $baseUrl + $file

    if ($file.EndsWith(".rtbw")) {
        $destination = Join-Path "$outDir\wdl" $file
    }
    else {
        $destination = Join-Path "$outDir\dtz" $file
    }

    if (Test-Path $destination) {
        Write-Host "Skipping $file (already exists)"
        continue
    }

    Write-Host "Downloading $file"
    curl.exe -L --fail --retry 3 -o "$destination" "$url"
}