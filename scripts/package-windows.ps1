param(
    [string]$QtBin = "D:\Qt\5.15.2\msvc2019_64\bin",
    [string]$PythonEnv = "$env:LOCALAPPDATA\VideoAnnotation\VideoAnnotation\inference-env",
    [string]$ModelRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) "x64\Debug\model\raft_slot_end_to_end"),
    [string]$FfmpegBin = "",
    [string]$QtMediaRuntimeDir = "",
    [string]$RuntimeArchive = ""
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$releaseDir = Join-Path $repoRoot "x64\Release"
$appExe = Join-Path $releaseDir "VideoAnnotation.exe"
$qtDeploy = Join-Path $QtBin "windeployqt.exe"
if ([string]::IsNullOrWhiteSpace($QtMediaRuntimeDir)) { $QtMediaRuntimeDir = $releaseDir }

if (-not (Test-Path -LiteralPath $appExe -PathType Leaf)) { throw "Release exe not found: $appExe" }
if (-not (Test-Path -LiteralPath $qtDeploy -PathType Leaf)) { throw "windeployqt not found: $qtDeploy" }
if (-not (Test-Path -LiteralPath $ModelRoot -PathType Container)) { throw "Model project not found: $ModelRoot" }
if ([string]::IsNullOrWhiteSpace($FfmpegBin) -and [string]::IsNullOrWhiteSpace($RuntimeArchive)) {
    $FfmpegBin = Join-Path $PythonEnv "Library\bin"
}
if (-not [string]::IsNullOrWhiteSpace($FfmpegBin)) {
    foreach ($requiredExe in @("ffmpeg.exe", "ffprobe.exe")) {
        if (-not (Test-Path -LiteralPath (Join-Path $FfmpegBin $requiredExe) -PathType Leaf)) {
            throw "Required FFmpeg program not found: $(Join-Path $FfmpegBin $requiredExe)"
        }
    }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$distRoot = Join-Path $repoRoot "dist"
$stage = Join-Path $distRoot "VideoAnnotation-$stamp"
if ([string]::IsNullOrWhiteSpace($RuntimeArchive)) {
    throw "A portable Python/PyTorch environment is required for the inference release candidate. Pass -RuntimeArchive."
}
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item -LiteralPath $appExe -Destination $stage

& $qtDeploy --release --compiler-runtime --qmldir (Join-Path $repoRoot "VideoAnnotation\qml") (Join-Path $stage "VideoAnnotation.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed with exit code $LASTEXITCODE" }

$qtMediaFfmpegNames = @("avcodec-57.dll", "avdevice-57.dll", "avfilter-6.dll", "avformat-57.dll", "avresample-3.dll", "avutil-55.dll", "swresample-2.dll", "swscale-4.dll")
foreach ($dllName in $qtMediaFfmpegNames) {
    $sourceDll = Join-Path $QtMediaRuntimeDir $dllName
    if (-not (Test-Path -LiteralPath $sourceDll -PathType Leaf)) { throw "Qt Multimedia runtime DLL missing: $sourceDll" }
    Copy-Item -LiteralPath $sourceDll -Destination $stage
}

$modelTarget = Join-Path $stage "model\raft_slot_end_to_end"
New-Item -ItemType Directory -Path $modelTarget -Force | Out-Null
$modelFiles = @("pre.py", "class_mapping.py", "dataset.py", "inference_dataset.py", "losses.py", "utils.py")
foreach ($relativePath in $modelFiles) {
    $sourceFile = Join-Path $ModelRoot $relativePath
    if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { throw "Required model source missing: $sourceFile" }
    Copy-Item -LiteralPath $sourceFile -Destination $modelTarget
}
foreach ($relativeDirectory in @("model", "third_party\raft", "weights", "checkpoints")) {
    $sourceDirectory = Join-Path $ModelRoot $relativeDirectory
    if (-not (Test-Path -LiteralPath $sourceDirectory -PathType Container)) { throw "Required model directory missing: $sourceDirectory" }
    $targetDirectory = Join-Path $modelTarget $relativeDirectory
    New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
    Get-ChildItem -LiteralPath $sourceDirectory -Force |
        Copy-Item -Destination $targetDirectory -Recurse -Force
}

if (-not [string]::IsNullOrWhiteSpace($FfmpegBin)) {
    $binTarget = Join-Path $stage "bin"
    New-Item -ItemType Directory -Path $binTarget -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $FfmpegBin "ffmpeg.exe") -Destination $binTarget
    Copy-Item -LiteralPath (Join-Path $FfmpegBin "ffprobe.exe") -Destination $binTarget
    $ffmpegDependencyDlls = @(Get-ChildItem -LiteralPath $FfmpegBin -Filter "*.dll" -File)
    if ($ffmpegDependencyDlls.Count -eq 0) { throw "No FFmpeg dependency DLLs found in $FfmpegBin; provide the complete FFmpeg runtime directory." }
    foreach ($dependency in $ffmpegDependencyDlls) { Copy-Item -LiteralPath $dependency.FullName -Destination $binTarget }
}

if (-not [string]::IsNullOrWhiteSpace($RuntimeArchive)) {
    if (-not (Test-Path -LiteralPath $RuntimeArchive -PathType Leaf)) { throw "Portable runtime archive not found: $RuntimeArchive" }
    $runtimeTarget = Join-Path $distRoot ".runtime-validation-$stamp"
    New-Item -ItemType Directory -Path $runtimeTarget -Force | Out-Null
    if ([IO.Path]::GetExtension($RuntimeArchive) -ieq ".zip") {
        Expand-Archive -LiteralPath $RuntimeArchive -DestinationPath $runtimeTarget -Force
    } else {
        & tar.exe -xf $RuntimeArchive -C $runtimeTarget
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract portable Python runtime archive." }
    }
    $runtimePython = Join-Path $runtimeTarget "python.exe"
    if (-not (Test-Path -LiteralPath $runtimePython -PathType Leaf)) {
        throw "Portable archive must contain the environment root (python.exe) at its top level."
    }
    $condaUnpack = Join-Path $runtimeTarget "Scripts\conda-unpack.exe"
    Push-Location $runtimeTarget
    try {
        if (Test-Path -LiteralPath $condaUnpack -PathType Leaf) {
            & $condaUnpack
            if ($LASTEXITCODE -ne 0) { throw "conda-unpack failed with exit code $LASTEXITCODE" }
        } else {
            $condaUnpackScript = Join-Path $runtimeTarget "Scripts\conda-unpack"
            if (-not (Test-Path -LiteralPath $condaUnpackScript -PathType Leaf)) {
                throw "Portable Conda archive is missing Scripts/conda-unpack."
            }
            & $runtimePython $condaUnpackScript
            if ($LASTEXITCODE -ne 0) { throw "conda-unpack failed with exit code $LASTEXITCODE" }
        }
        $runtimeBin = Join-Path $runtimeTarget "Library\bin"
        $oldPath = $env:PATH
        $env:PATH = "$runtimeBin;$oldPath"
        & $runtimePython -c "import torch, cv2, numpy, scipy, torchvision; print('torch', torch.__version__, 'CUDA', torch.cuda.is_available()); print('opencv', cv2.__version__, 'torchvision', torchvision.__version__)"
        if ($LASTEXITCODE -ne 0) { throw "Portable Python runtime import smoke test failed." }
        & (Join-Path $runtimeBin "ffmpeg.exe") -version | Select-Object -First 1
        if ($LASTEXITCODE -ne 0) { throw "Bundled FFmpeg runtime smoke test failed." }
        & (Join-Path $runtimeBin "ffprobe.exe") -version | Select-Object -First 1
        if ($LASTEXITCODE -ne 0) { throw "Bundled FFprobe runtime smoke test failed." }
        $env:PATH = $oldPath
    } finally {
        Pop-Location
    }
    $packageRuntime = Join-Path $stage "runtime"
    New-Item -ItemType Directory -Path $packageRuntime -Force | Out-Null
    Copy-Item -LiteralPath $RuntimeArchive -Destination (Join-Path $packageRuntime "inference-env.tar")

    $packageBin = Join-Path $stage "bin"
    New-Item -ItemType Directory -Path $packageBin -Force | Out-Null
    foreach ($toolName in @("ffmpeg.exe", "ffprobe.exe")) {
        $toolSource = Join-Path $runtimeBin $toolName
        if (-not (Test-Path -LiteralPath $toolSource -PathType Leaf)) {
            throw "Portable runtime is missing ${toolName}: $toolSource"
        }
        Copy-Item -LiteralPath $toolSource -Destination $packageBin -Force
    }
    $runtimeFfmpegDlls = @(Get-ChildItem -LiteralPath $runtimeBin -Filter "*.dll" -File)
    if ($runtimeFfmpegDlls.Count -eq 0) {
        throw "Portable runtime has no FFmpeg dependency DLLs in $runtimeBin."
    }
    foreach ($dependency in $runtimeFfmpegDlls) {
        Copy-Item -LiteralPath $dependency.FullName -Destination $packageBin -Force
    }
    # Run the exact binaries that the application will use, with the packaged
    # directory as their DLL search path. This catches missing FFmpeg DLLs here.
    foreach ($toolName in @("ffmpeg.exe", "ffprobe.exe")) {
        $packagedTool = Join-Path $packageBin $toolName
        if (-not (Test-Path -LiteralPath $packagedTool -PathType Leaf)) {
            throw "Packaged FFmpeg tool is missing: $packagedTool"
        }
        $toolVersion = & $packagedTool -hide_banner -version 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) {
            throw "Packaged $toolName cannot start with its bin directory on PATH. Exit code: $LASTEXITCODE"
        }
        $expectedPrefix = if ($toolName -eq "ffmpeg.exe") { "ffmpeg version" } else { "ffprobe version" }
        if ($toolVersion -notmatch [regex]::Escape($expectedPrefix)) {
            throw "Packaged $toolName did not return a valid version string."
        }
    }
    Remove-Item -LiteralPath $runtimeTarget -Recurse -Force
}

$licensesSource = Join-Path $ModelRoot "third_party\raft\LICENSE"
if (Test-Path -LiteralPath $licensesSource -PathType Leaf) {
    $licensesDir = Join-Path $stage "LICENSES"
    New-Item -ItemType Directory -Path $licensesDir -Force | Out-Null
    Copy-Item -LiteralPath $licensesSource -Destination (Join-Path $licensesDir "RAFT-LICENSE")
}
$userReadme = Join-Path $repoRoot "README-User.txt"
if (-not (Test-Path -LiteralPath $userReadme -PathType Leaf)) { throw "README-User.txt not found at repository root." }
Copy-Item -LiteralPath $userReadme -Destination $stage
$launcher = Join-Path $PSScriptRoot "Start-VideoAnnotation.cmd"
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) { throw "Start-VideoAnnotation.cmd template not found: $launcher" }
Copy-Item -LiteralPath $launcher -Destination $stage
$launcherScript = Join-Path $PSScriptRoot "Start-VideoAnnotation.ps1"
if (-not (Test-Path -LiteralPath $launcherScript -PathType Leaf)) { throw "Start-VideoAnnotation.ps1 not found: $launcherScript" }
Copy-Item -LiteralPath $launcherScript -Destination $stage

$distributionNote = @"
This package contains Qt and Python/PyTorch dependencies. Review LICENSES and the notices
inside runtime/inference-env before redistribution. The bundled FFmpeg 9.0.2 build
enables GPL components including x264 and x265. If you redistribute these binaries,
include their applicable license texts and source-code offers as required by the
licenses and obtain any additional permissions required for your use.
"@
Set-Content -LiteralPath (Join-Path $stage "DISTRIBUTION-NOTICE.txt") -Value $distributionNote -Encoding utf8

$qtLicenseSource = Join-Path $QtBin "..\..\..\Licenses"
if (Test-Path -LiteralPath $qtLicenseSource -PathType Container) {
    $qtLicenseTarget = Join-Path $stage "LICENSES\Qt"
    New-Item -ItemType Directory -Path $qtLicenseTarget -Force | Out-Null
    Get-ChildItem -LiteralPath $qtLicenseSource -Force |
        Copy-Item -Destination $qtLicenseTarget -Recurse -Force
} else {
    Write-Warning "Qt SDK license directory was not found at $qtLicenseSource; add the correct licenses before redistribution."
}

$vsRedistRoot = Join-Path $env:ProgramFiles "Microsoft Visual Studio\2022"
$vcRedist = Get-ChildItem -LiteralPath $vsRedistRoot -Filter "vc_redist.x64.exe" -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $vcRedist) { throw "Microsoft Visual C++ 2015-2022 x64 Redistributable was not found." }
Copy-Item -LiteralPath $vcRedist.FullName -Destination $stage
$vcRuntimeDll = Get-ChildItem -LiteralPath $vsRedistRoot -Filter "vcruntime140.dll" -File -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match "\\x64\\Microsoft\.VC143\.CRT\\" } | Select-Object -First 1
if (-not $vcRuntimeDll) { throw "MSVC x64 runtime DLLs were not found in the Visual Studio installation." }
$vcRuntimeDir = Split-Path -Parent $vcRuntimeDll.FullName
Get-ChildItem -LiteralPath $vcRuntimeDir -Filter "*.dll" -File |
    Copy-Item -Destination $stage -Force
$manifestPath = Join-Path $stage "SHA256SUMS.txt"
$manifest = Get-ChildItem -LiteralPath $stage -File -Recurse | Where-Object { $_.FullName -ne $manifestPath } | ForEach-Object {
    $relative = $_.FullName.Substring($stage.Length).TrimStart([char]92, [char]47)
    $hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $relative"
}
Set-Content -LiteralPath $manifestPath -Value $manifest -Encoding utf8
Write-Output "Staging package created: $stage"
if ([string]::IsNullOrWhiteSpace($RuntimeArchive)) {
    Write-Warning "This package has no bundled Python/PyTorch runtime. It is a setup package, not a self-contained inference release."
} else {
    Write-Warning "This is a release candidate. Validate application inference on a clean Windows x64 machine before distribution."
}
