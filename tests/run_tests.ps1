# Runs every test of tigr_zip from a clean checkout.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run_tests.ps1 [-Daomai PATH] [-NoLinux] [-NoRust]
#
# Needs sibling checkouts of tigr_deflate, tigr_checksums and tigr_bytesutil (or their released versions installed
# under modules/), Go on PATH, and for Rust cargo (set RUSTUP_HOME / CARGO_HOME / PATH for MinGW if needed).
# 1. tests/test_zip.tg      unit tests (writer, reader, ZIP64, errors, zip-slip, files on disk), native build
# 2. golden, Windows        archives written by Tigr (std, ZIP64, 70000 entries) listed by Go archive/zip and the Rust
#                           zip crate and compared with Tigr's expected listing; archives written by Go and Rust
#                           listed by Tigr and compared with their own listing
# 3. the same two steps as Linux x64 builds run in WSL (skipped with -NoLinux or without WSL); the Linux archives must be
#                           byte-identical to the Windows ones and the Linux reader must match Go and Rust
param([string]$Daomai = $(if ($env:DAOMAI) { $env:DAOMAI } else { 'daomai' }), [switch]$NoLinux, [switch]$NoRust)
$ErrorActionPreference = 'Continue'
if (-not $NoLinux) {
    $wslReady = $false
    try { & wsl.exe -e true *> $null; $wslReady = ($LASTEXITCODE -eq 0) } catch { }
    if (-not $wslReady) { $NoLinux = $true; Write-Host 'WSL distribution not available: Linux steps skipped' }
}
$root = Split-Path -Parent $PSScriptRoot
$parent = Split-Path $root -Parent
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('tigr_zip-tests-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force $tmp | Out-Null
$paths = @('--path', $root)
foreach ($sibling in 'tigr_deflate', 'tigr_checksums', 'tigr_bytesutil') {
    $dir = Join-Path $parent $sibling
    if (Test-Path $dir) { $paths += @('--path', $dir) }
}
$linuxPaths = @('--path', (Join-Path $root 'tests\select_linux')) + $paths
$spec = Join-Path $root 'tests\golden\spec.tsv'
$fail = 0
$count = 0

function Same([string]$A, [string]$B, [string]$Label) {
    $script:count++
    $x = [IO.File]::ReadAllBytes($A); $y = [IO.File]::ReadAllBytes($B)
    if ($x.Length -eq $y.Length -and [Linq.Enumerable]::SequenceEqual($x, $y)) { Write-Host "ok    $Label" }
    else { Write-Host "DIFF  $Label"; $script:fail++ }
}
function Step([string]$Name, [int]$Code) { if ($Code -ne 0) { Write-Host "FAILED: $Name"; $script:fail++ } }

# ---- helpers: Go (always) and Rust (unless -NoRust)
$go = Join-Path $tmp 'go_golden.exe'
Push-Location (Join-Path $root 'tests\golden\go'); go build -o $go .; Step 'go build' $LASTEXITCODE; Pop-Location
$rs = $null
$cargo = if ($env:CARGO) { $env:CARGO } else { 'cargo' }
if (-not $NoRust -and -not (Get-Command $cargo -ErrorAction SilentlyContinue)) {
    Write-Host "SKIP  Rust golden comparisons: cargo not found ($cargo)"
    $NoRust = $true
}
if (-not $NoRust) {
    Push-Location (Join-Path $root 'tests\golden\rust')
    & $cargo build --release --target-dir (Join-Path $tmp 'rust-target') 2>&1 | Select-Object -Last 2
    Step 'cargo build' $LASTEXITCODE
    Pop-Location
    $rs = Join-Path $tmp 'rust-target\release\zip_golden.exe'
}

# ---- 1. unit tests
Write-Host '== test_zip (windows-x64)'
& $Daomai build (Join-Path $root 'tests\test_zip.tg') @paths --release -o "$tmp\test_zip.exe"
if ($LASTEXITCODE -ne 0) { $fail++ } else { Push-Location $tmp; & "$tmp\test_zip.exe"; Step 'test_zip' $LASTEXITCODE; Pop-Location }

Write-Host '== test_package'
& $Daomai run @paths (Join-Path $root 'tests\test_package.tg'); Step 'test_package' $LASTEXITCODE

# ---- 2. golden on Windows
Write-Host '== golden (windows-x64)'
& $Daomai build (Join-Path $root 'tests\golden_tool.tg') @paths --release -o "$tmp\golden_tool.exe"
if ($LASTEXITCODE -ne 0) { $fail++ } else {
    $tg = "$tmp\tigr"; $go_dir = "$tmp\go"; $rs_dir = "$tmp\rust"
    New-Item -ItemType Directory -Force $tg, $go_dir, $rs_dir | Out-Null
    & "$tmp\golden_tool.exe" write $spec $tg; Step 'tigr write' $LASTEXITCODE
    & $go write $spec $go_dir; Step 'go write' $LASTEXITCODE
    if ($rs) { & $rs write $spec $rs_dir; Step 'rust write' $LASTEXITCODE }
    foreach ($f in Get-ChildItem $tg -Filter *.expected) {
        $arc = $f.FullName -replace '\.expected$', ''; $n = Split-Path $arc -Leaf
        & $go list $arc "$arc.go"; Same $f.FullName "$arc.go" "Go reads $n"
        if ($rs) { & $rs list $arc "$arc.rs"; Same $f.FullName "$arc.rs" "Rust reads $n" }
    }
    $others = @($go_dir); if ($rs) { $others += $rs_dir }
    foreach ($dir in $others) {
        foreach ($f in Get-ChildItem $dir -Filter *.expected) {
            $arc = $f.FullName -replace '\.expected$', ''; $n = Split-Path $arc -Leaf
            & "$tmp\golden_tool.exe" list $arc "$arc.tigr"; Same $f.FullName "$arc.tigr" "Tigr reads $n"
        }
    }
}

# ---- 3. Linux x64 in WSL
if (-not $NoLinux -and (Get-Command wsl -ErrorAction SilentlyContinue)) {
    Write-Host '== linux-x64 (WSL)'
    $drive = $tmp.Substring(0, 1).ToLower(); $wtmp = "/mnt/$drive" + $tmp.Substring(2).Replace('\', '/')
    & $Daomai build (Join-Path $root 'tests\test_zip.tg') @linuxPaths --target=linux --release -o "$tmp\test_zip_linux"
    if ($LASTEXITCODE -ne 0) { $fail++ } else {
        wsl -- bash -c "mkdir -p /tmp/tigr_zip-lw && cd /tmp/tigr_zip-lw && rm -rf zip_test_work && cp $wtmp/test_zip_linux . && ./test_zip_linux"; Step 'test_zip linux' $LASTEXITCODE
    }
    & $Daomai build (Join-Path $root 'tests\golden_tool.tg') @linuxPaths --target=linux --release -o "$tmp\golden_tool_linux"
    if ($LASTEXITCODE -ne 0) { $fail++ } else {
        $specw = "/mnt/" + $spec.Substring(0, 1).ToLower() + $spec.Substring(2).Replace('\', '/')
        wsl -- bash -c "mkdir -p $wtmp/tigr_linux && $wtmp/golden_tool_linux write $specw $wtmp/tigr_linux"; Step 'tigr write linux' $LASTEXITCODE
        foreach ($f in Get-ChildItem "$tmp\tigr" | Where-Object { $_.Name -notmatch '\.(go|rs|tigr)$' }) {
            Same $f.FullName (Join-Path "$tmp\tigr_linux" $f.Name) "Linux build writes the same bytes: $($f.Name)"
        }
        $others = @("$tmp\go"); if ($rs) { $others += "$tmp\rust" }
        foreach ($dir in $others) {
            foreach ($f in Get-ChildItem $dir -Filter *.expected) {
                $arc = $f.FullName -replace '\.expected$', ''; $n = Split-Path $arc -Leaf
                $arcw = "/mnt/" + $arc.Substring(0, 1).ToLower() + $arc.Substring(2).Replace('\', '/')
                wsl -- bash -c "$wtmp/golden_tool_linux list $arcw $arcw.tigrlinux"
                Same $f.FullName "$arc.tigrlinux" "Linux Tigr reads $n"
            }
        }
    }
}
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
if ($fail -gt 0) { Write-Host "FAILED: $fail"; exit 1 }
Write-Host "ALL PASSED ($count golden comparisons)"