# KyroOS CI artifact downloader (Windows PowerShell 5.1+)
#
# GitHub's Actions artifact CDN serves one connection at ~2 MB/s. This splits
# the artifact ZIP into byte ranges and fetches them in parallel with curl.exe
# (built into Windows 10/11), then concatenates and extracts it.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\tools\fetch-artifact.ps1
#   powershell -ExecutionPolicy Bypass -File .\tools\fetch-artifact.ps1 -Test
#   powershell -ExecutionPolicy Bypass -File .\tools\fetch-artifact.ps1 -Connections 16 -OutDir D:\isos
#
#   -Test         download 64 MiB only and report the aggregate speed
#   -ArtifactId   explicit artifact id; default = newest non-expired kyroos-iso
#   -KeepZip      keep the downloaded artifact ZIP after extraction
#   -ExpectedSha256  verify the extracted ISO against a known digest
#
# Requires a stored github.com credential (Git Credential Manager, created by
# the first `git push`). The token is read with `git credential fill` and is
# never printed.

param(
    [string]$Repo = "Casualdv/KyroOS-v1",
    [long]$ArtifactId = 0,
    [string]$OutDir = (Get-Location).Path,
    [int]$Connections = 16,
    [string]$Token = $env:GITHUB_TOKEN,
    [string]$ExpectedSha256 = "",
    [switch]$Test,
    [switch]$KeepZip
)

$ErrorActionPreference = "Stop"

function Get-Token {
    if ($Token) { return $Token }
    $cred = "protocol=https`nhost=github.com`n`n" | git credential fill
    $t = ($cred | Where-Object { $_ -like "password=*" }) -replace '^password=', ''
    if (-not $t) { throw "No stored github.com credential. Run 'git push' once or set GITHUB_TOKEN." }
    return $t
}

function Get-Redirect([string]$url, [string]$token) {
    $loc = & curl.exe -sS -o NUL -w "%{redirect_url}" `
        -H "Authorization: token $token" -H "User-Agent: kyroos-dl" $url
    if (-not $loc) { throw "GitHub returned no artifact redirect (expired artifact or bad token?)." }
    return $loc
}

function Get-RemoteSize([string]$loc) {
    $hdr = & curl.exe -sS -D - -o NUL -r 0-0 $loc
    $text = ($hdr -join "`n")
    $m = [regex]::Match($text, '(?im)^content-range:\s*bytes\s+\d+-\d+/(\d+)')
    if ($m.Success) { return [int64]$m.Groups[1].Value }
    $m = [regex]::Match($text, '(?im)^content-length:\s*(\d+)')
    if ($m.Success) { return [int64]$m.Groups[1].Value }
    throw "Could not determine artifact size (server did not honour a range request)."
}

$tok = Get-Token
$api = "https://api.github.com/repos/$Repo"

if ($ArtifactId -eq 0) {
    Write-Host ":: looking up the newest kyroos-iso artifact"
    $h = @{ Authorization = "token $tok"; Accept = "application/vnd.github+json"; "User-Agent" = "kyroos-dl" }
    $list = Invoke-RestMethod -Uri "$api/actions/artifacts?name=kyroos-iso&per_page=30" -Headers $h
    $art = $list.artifacts |
        Where-Object { -not $_.expired -and $_.workflow_run.head_branch -eq 'main' } |
        Sort-Object created_at -Descending | Select-Object -First 1
    if (-not $art) { throw "No non-expired kyroos-iso artifact found for $Repo." }
    $ArtifactId = [long]$art.id
    Write-Host (":: artifact {0} ({1:N0} bytes, run {2})" -f $art.id, $art.size_in_bytes, $art.workflow_run.id)
}

$loc = Get-Redirect "$api/actions/artifacts/$ArtifactId/zip" $tok
$total = Get-RemoteSize $loc
$downloadTotal = $total
if ($Test) { $downloadTotal = [Math]::Min($total, 64MB) }

$n = [Math]::Max(1, [Math]::Min($Connections, 64))
$chunk = [int64][Math]::Ceiling($downloadTotal / $n)
$dir = Join-Path ([IO.Path]::GetTempPath()) ("kyroos-dl-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force $dir | Out-Null

Write-Host (":: downloading {0:N0} MiB over {1} connections ({2:N0} MiB each)" -f `
    ($downloadTotal / 1MB), $n, ($chunk / 1MB))

$sw = [Diagnostics.Stopwatch]::StartNew()
$procs = @()
for ($i = 0; $i -lt $n; $i++) {
    $start = $i * $chunk
    if ($start -ge $downloadTotal) { break }
    $end = [Math]::Min($start + $chunk - 1, $downloadTotal - 1)
    $out = Join-Path $dir ("part{0:D2}" -f $i)
    $procs += Start-Process -FilePath "curl.exe" -PassThru -NoNewWindow -ArgumentList @(
        "-sS", "-L", "--retry", "5", "--retry-delay", "2", "--retry-all-errors",
        "--max-time", "1800", "-r", "$start-$end", "-o", $out, $loc
    )
}

$next = 0
while ($procs | Where-Object { -not $_.HasExited }) {
    Start-Sleep -Milliseconds 500
    $got = (Get-ChildItem $dir -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($null -eq $got) { $got = 0 }
    $sec = [Math]::Max(0.1, $sw.Elapsed.TotalSeconds)
    $pct = 100.0 * $got / $downloadTotal
    $mbs = ($got / 1MB) / $sec
    Write-Progress -Activity "KyroOS artifact" -Status ("{0:N1}%  {1:N1} MB/s" -f $pct, $mbs) -PercentComplete $pct
    if ($sw.Elapsed.TotalSeconds -ge $next) {
        Write-Host ("   {0,5:N1}%  {1,6:N1} MB/s  ({2:N0}/{3:N0} MiB)" -f $pct, $mbs, ($got / 1MB), ($downloadTotal / 1MB))
        $next = [int]$sw.Elapsed.TotalSeconds + 5
    }
}
Write-Progress -Activity "KyroOS artifact" -Completed
foreach ($p in $procs) { $p.WaitForExit() }

# Start-Process does not reliably expose ExitCode in Windows PowerShell 5.1
# (it reads as $null). Verify the only thing that matters: the byte count.
function Get-PartPlan([int]$i) {
    $start = $i * $chunk
    if ($start -ge $downloadTotal) { return $null }
    $end = [Math]::Min($start + $chunk - 1, $downloadTotal - 1)
    [pscustomobject]@{ Start = $start; End = $end; Expected = $end - $start + 1; Path = (Join-Path $dir ("part{0:D2}" -f $i)) }
}

for ($attempt = 1; $attempt -le 3; $attempt++) {
    $bad = @()
    for ($i = 0; $i -lt $n; $i++) {
        $plan = Get-PartPlan $i
        if (-not $plan) { continue }
        $have = if (Test-Path $plan.Path) { (Get-Item $plan.Path).Length } else { -1 }
        if ($have -ne $plan.Expected) { $bad += [pscustomobject]@{ Index = $i; Plan = $plan } }
    }
    if ($bad.Count -eq 0) { break }
    if ($attempt -eq 3) {
        throw ("{0} range(s) incomplete after retries: {1}" -f $bad.Count, (($bad | ForEach-Object { "part{0:D2}" -f $_.Index }) -join ", "))
    }
    Write-Host (":: retrying {0} incomplete range(s)" -f $bad.Count)
    # The SAS in the signed URL can expire; refresh it for the retry.
    $loc = Get-Redirect "$api/actions/artifacts/$ArtifactId/zip" $tok
    $retry = @()
    foreach ($item in $bad) {
        $plan = $item.Plan
        $retry += Start-Process -FilePath "curl.exe" -PassThru -NoNewWindow -ArgumentList @(
            "-sS", "-L", "--retry", "5", "--retry-delay", "2", "--retry-all-errors",
            "--max-time", "1800", "-r", "$($plan.Start)-$($plan.End)", "-o", $plan.Path, $loc
        )
    }
    foreach ($p in $retry) { $p.WaitForExit() }
}

if ($Test) {
    $got = (Get-ChildItem $dir -File | Measure-Object Length -Sum).Sum
    $mbs = ($got / 1MB) / [Math]::Max(0.1, $sw.Elapsed.TotalSeconds)
    Write-Host (":: test complete: {0:N1} MiB in {1:N1}s = {2:N1} MB/s" -f ($got / 1MB), $sw.Elapsed.TotalSeconds, $mbs)
    Remove-Item -Recurse -Force $dir
    return
}

$zip = Join-Path (Resolve-Path $OutDir) ("kyroos-artifact-" + $ArtifactId + ".zip")
Write-Host ":: assembling $zip"
$fs = [IO.File]::Create($zip)
try {
    for ($i = 0; $i -lt $n; $i++) {
        $part = Join-Path $dir ("part{0:D2}" -f $i)
        if (-not (Test-Path $part)) { continue }
        $in = [IO.File]::OpenRead($part)
        try { $in.CopyTo($fs) } finally { $in.Dispose() }
    }
} finally { $fs.Dispose() }
Remove-Item -Recurse -Force $dir

if ((Get-Item $zip).Length -ne $total) {
    throw ("Assembled ZIP is {0} bytes, expected {1}. Delete it and retry." -f (Get-Item $zip).Length, $total)
}

Write-Host ":: extracting"
& tar.exe -xf $zip -C $OutDir
if ($LASTEXITCODE -ne 0) { throw "tar extraction failed" }

$iso = Get-ChildItem $OutDir -File -Filter *.iso | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $iso) { throw "No .iso in $OutDir after extraction" }

Write-Host (":: ISO: {0} ({1:N2} GiB)" -f $iso.FullName, ($iso.Length / 1GB))
$hash = (Get-FileHash $iso.FullName -Algorithm SHA256).Hash.ToLower()
Write-Host (":: SHA-256: {0}" -f $hash)

if ($ExpectedSha256) {
    if ($hash -ne $ExpectedSha256.ToLower()) {
        throw "SHA-256 mismatch: expected $ExpectedSha256"
    }
    Write-Host ":: checksum verified"
} else {
    $sums = Join-Path $OutDir "SHA256SUMS"
    if (Test-Path $sums) {
        $line = Get-Content $sums | Where-Object { $_ -match [regex]::Escape($iso.Name) } | Select-Object -First 1
        if ($line -and $line.ToLower().StartsWith($hash)) {
            Write-Host ":: checksum matches the build's SHA256SUMS"
        } else {
            Write-Warning "Extracted ISO does not match SHA256SUMS; the download may be corrupt."
        }
    }
}

if (-not $KeepZip) {
    Remove-Item $zip -Force
    Write-Host ":: artifact ZIP removed (use -KeepZip to keep it)"
}
Write-Host (":: done in {0:N1}s" -f $sw.Elapsed.TotalSeconds)
