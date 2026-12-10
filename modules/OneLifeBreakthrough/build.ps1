#Requires -Version 5.1
param(
    [string]$Compiler,
    [string]$DeployDir
)
$ErrorActionPreference = 'Stop'

$root   = Split-Path -Parent $MyInvocation.MyCommand.Path
$srcDir = Join-Path $root 'src'
$binDir = Join-Path $root 'bin'

function Find-GppCompiler {
    param([string]$Override)
    $cands = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Override)) { $cands.Add($Override.Trim()) }
    $cands.Add('K:\TDM\bin\g++.exe')
    $cmd = Get-Command 'g++.exe' -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { $cands.Add($cmd.Source) }
    $cands.Add('C:\msys64\ucrt64\bin\g++.exe')
    $cands.Add('C:\msys64\mingw64\bin\g++.exe')
    $cands.Add('C:\TDM-GCC-64\bin\g++.exe')
    foreach ($c in ($cands | Select-Object -Unique)) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath $c)) {
            return $c
        }
    }
    return $null
}

$gpp = Find-GppCompiler -Override $Compiler
if (-not $gpp) {
    throw 'x64 MinGW/TDM g++.exe not found. Pass -Compiler <path-to-g++.exe> or add g++ to PATH.'
}

if (-not (Test-Path -LiteralPath $binDir)) { New-Item -ItemType Directory -Path $binDir -Force | Out-Null }

$dllOut = Join-Path $binDir 'bf1_onelife_breakthrough.dll'
$exeOut = Join-Path $binDir 'OneLifeLoader.exe'

Write-Host "[1/3] Compiling bf1_onelife_breakthrough.dll (x64) via $gpp..." -ForegroundColor Cyan
& $gpp -std=c++17 -O2 -Wall -Wextra -shared -static-libgcc -static-libstdc++ `
    -o $dllOut (Join-Path $srcDir 'bf1_onelife_breakthrough.cpp') -lkernel32 -lpsapi
if ($LASTEXITCODE -ne 0) { throw "DLL compile failed ($LASTEXITCODE)" }

Write-Host '[2/3] Compiling OneLifeLoader.exe (x64)...' -ForegroundColor Cyan
& $gpp -std=c++17 -O2 -Wall -Wextra -static-libgcc -static-libstdc++ `
    -o $exeOut (Join-Path $srcDir 'onelife_loader.cpp') -lkernel32
if ($LASTEXITCODE -ne 0) { throw "Loader compile failed ($LASTEXITCODE)" }

if ([string]::IsNullOrWhiteSpace($DeployDir) -and (Test-Path -LiteralPath 'Q:\BF1Launcher\OneLifeBreakthrough')) {
    $DeployDir = 'Q:\BF1Launcher\OneLifeBreakthrough'
}

if (-not [string]::IsNullOrWhiteSpace($DeployDir)) {
    Write-Host "[3/3] Deploying to Normal-IL runtime dir: $DeployDir" -ForegroundColor Cyan
    if (-not (Test-Path -LiteralPath $DeployDir)) { New-Item -ItemType Directory -Path $DeployDir -Force | Out-Null }
    $dstDll = Join-Path $DeployDir 'bf1_onelife_breakthrough.dll'
    $oldDll = "$dstDll.old"
    if (Test-Path -LiteralPath $oldDll) { Remove-Item -LiteralPath $oldDll -Force -ErrorAction SilentlyContinue }
    try {
        Copy-Item -LiteralPath $dllOut -Destination $dstDll -Force -ErrorAction Stop
    } catch {
        if (Test-Path -LiteralPath $dstDll) {
            $bakPath = if (Test-Path -LiteralPath $oldDll) { "$dstDll.old.$(Get-Date -Format 'yyyyMMddHHmmss')" } else { $oldDll }
            Move-Item -LiteralPath $dstDll -Destination $bakPath -Force
        }
        Copy-Item -LiteralPath $dllOut -Destination $dstDll -Force
    }
    Copy-Item -LiteralPath $exeOut -Destination (Join-Path $DeployDir 'OneLifeLoader.exe') -Force
    Get-Item -LiteralPath $dstDll, (Join-Path $DeployDir 'OneLifeLoader.exe') | Select-Object FullName, Length
} else {
    Write-Host "[3/3] Built cleanly into: $binDir" -ForegroundColor Cyan
    Get-ChildItem -LiteralPath $binDir | Select-Object FullName, Length
}
