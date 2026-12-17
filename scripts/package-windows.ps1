param(
    [string]$QtBin = "D:\Qt\5.15.2\msvc2019_64\bin",
    [string]$PythonEnv = "$env:LOCALAPPDATA\VideoAnnotation\VideoAnnotation\inference-env",
    [string]$ModelRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) "x64\Debug\model\ours_xh55_inference"),
    [string]$FfmpegBin = "",
    [string]$QtMediaRuntimeDir = "",
    [string]$RuntimeArchive = "",
    [string]$SigningCertificateThumbprint = "",
    [switch]$AllowUnsignedPackage
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$releaseDir = Join-Path $repoRoot "x64\Release"
$appExe = Join-Path $releaseDir "VideoAnnotation.exe"
$qtDeploy = Join-Path $QtBin "windeployqt.exe"
if ([string]::IsNullOrWhiteSpace($QtMediaRuntimeDir)) { $QtMediaRuntimeDir = $releaseDir }
if (-not (Test-Path -LiteralPath $QtMediaRuntimeDir -PathType Container)) { throw "Qt Multimedia runtime directory not found: $QtMediaRuntimeDir" }

if (-not (Test-Path -LiteralPath $appExe -PathType Leaf)) { throw "Release exe not found: $appExe" }
if (-not (Test-Path -LiteralPath $qtDeploy -PathType Leaf)) { throw "windeployqt not found: $qtDeploy" }
if (-not (Test-Path -LiteralPath $ModelRoot -PathType Container)) { throw "Model project not found: $ModelRoot" }
 $qtMediaFfmpegNames = @("avcodec-57.dll", "avdevice-57.dll", "avfilter-6.dll", "avformat-57.dll", "avresample-3.dll", "avutil-55.dll", "swresample-2.dll", "swscale-4.dll")
foreach ($dllName in $qtMediaFfmpegNames) {
    $sourceDll = Join-Path $QtMediaRuntimeDir $dllName
    if (-not (Test-Path -LiteralPath $sourceDll -PathType Leaf)) {
        throw "Qt Multimedia runtime DLL missing: $sourceDll. Pass -QtMediaRuntimeDir with the matching Qt FFmpeg runtime."
    }
}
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

$stamp = Get-Date -Format "yyyyMMdd-HHmmss-fff"
$distRoot = Join-Path $repoRoot "dist"
$stage = Join-Path $distRoot "VideoAnnotation-$stamp"
$runtimeTarget = Join-Path $distRoot ".runtime-validation-$stamp"
$runtimeSignTarget = Join-Path $distRoot ".runtime-signing-$stamp"
$runtimeBin = $null
$runtimePackageSource = $RuntimeArchive
$oldPath = $env:PATH
$runtimeSucceeded = $false
if ([string]::IsNullOrWhiteSpace($RuntimeArchive)) {
    throw "A portable Python/PyTorch environment is required for the inference release candidate. Pass -RuntimeArchive."
}
if ($RuntimeArchive -notmatch '(?i)\.tar(\.gz)?$') {
    throw "RuntimeArchive must be a conda-pack .tar or .tar.gz file."
}
if (-not [string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
    & (Join-Path $PSScriptRoot "sign-windows.ps1") -Path $appExe -CertificateThumbprint $SigningCertificateThumbprint -ValidateOnly
    if (-not [string]::IsNullOrWhiteSpace($FfmpegBin)) {
        & (Join-Path $PSScriptRoot "sign-windows.ps1") -Path $FfmpegBin -CertificateThumbprint $SigningCertificateThumbprint -ValidateOnly
    }
    & (Join-Path $PSScriptRoot "sign-windows.ps1") -Path $QtMediaRuntimeDir -CertificateThumbprint $SigningCertificateThumbprint -ValidateOnly
    if (-not (Test-Path -LiteralPath (Join-Path $QtMediaRuntimeDir "avcodec-57.dll") -PathType Leaf)) {
        throw "Qt Multimedia runtime directory is incomplete: missing avcodec-57.dll in $QtMediaRuntimeDir"
    }
}
if ([string]::IsNullOrWhiteSpace($SigningCertificateThumbprint) -and -not $AllowUnsignedPackage) {
    throw "A trusted Authenticode code-signing certificate is required for a distributable package. For local testing only, pass -AllowUnsignedPackage."
}
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item -LiteralPath $appExe -Destination $stage

& $qtDeploy --release --compiler-runtime --qmldir (Join-Path $repoRoot "VideoAnnotation\qml") (Join-Path $stage "VideoAnnotation.exe")
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed with exit code $LASTEXITCODE" }

foreach ($dllName in $qtMediaFfmpegNames) {
    $sourceDll = Join-Path $QtMediaRuntimeDir $dllName
    if (-not (Test-Path -LiteralPath $sourceDll -PathType Leaf)) { throw "Qt Multimedia runtime DLL missing: $sourceDll" }
    Copy-Item -LiteralPath $sourceDll -Destination $stage
}

$modelTarget = Join-Path $stage "model\ours_xh55_inference"
$modelFiles = @(
    "pre.py", "requirements.txt",
    "inference\__init__.py", "inference\ours_network.py", "inference\postprocess.py", "inference\sparse_flow.py",
    "model\__init__.py", "model\class_mapping.py", "model\ConvGRU.py", "model\knowledge_graph.py",
    "model\label_policy.py", "model\label_schema.py", "model\model.py", "model\resnet.py",
    "raft_backend\LICENSE", "raft_backend\core\__init__.py", "raft_backend\core\corr.py",
    "raft_backend\core\extractor.py", "raft_backend\core\raft.py", "raft_backend\core\update.py",
    "raft_backend\core\utils\__init__.py", "raft_backend\core\utils\flow_viz.py", "raft_backend\core\utils\utils.py",
    "weights\best_model.ckpt", "weights\best_action_joint.pth.tar", "weights\best_action_joint.thresholds.json",
    "weights\best_phase_finetuned_stable.pth.tar", "weights\raft-things.pth"
)
foreach ($relativePath in $modelFiles) {
    $sourceFile = Join-Path $ModelRoot $relativePath
    if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { throw "Required model source missing: $sourceFile" }
    $targetFile = Join-Path $modelTarget $relativePath
    New-Item -ItemType Directory -Path (Split-Path -Parent $targetFile) -Force | Out-Null
    Copy-Item -LiteralPath $sourceFile -Destination $targetFile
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
    $signScript = Join-Path $PSScriptRoot "sign-windows.ps1"
    if ([string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
        New-Item -ItemType Directory -Path $runtimeTarget -Force | Out-Null
        if ($RuntimeArchive.EndsWith(".tar.gz", [StringComparison]::OrdinalIgnoreCase)) {
            & tar.exe -xzf $RuntimeArchive -C $runtimeTarget
        } else {
            & tar.exe -xf $RuntimeArchive -C $runtimeTarget
        }
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract portable Python runtime archive." }
        $runtimePython = Join-Path $runtimeTarget "python.exe"
        if (-not (Test-Path -LiteralPath $runtimePython -PathType Leaf)) {
            throw "Portable archive must contain the environment root (python.exe) at its top level."
        }
        $condaMetadataPath = Join-Path $runtimeTarget "conda-meta"
        if (-not (Test-Path -LiteralPath $condaMetadataPath -PathType Container) -or
            -not (Get-ChildItem -LiteralPath $condaMetadataPath -Filter "*.json" -File | Select-Object -First 1)) {
            throw "Portable archive must contain Conda package metadata so relocation-mutable binaries can be identified."
        }
        $condaUnpackScript = Join-Path $runtimeTarget "Scripts\conda-unpack-script.py"
        $condaUnpackExe = Join-Path $runtimeTarget "Scripts\conda-unpack.exe"
        if (-not (Test-Path -LiteralPath $condaUnpackScript -PathType Leaf) -or
            -not (Test-Path -LiteralPath $condaUnpackExe -PathType Leaf)) {
            throw "Portable Conda archive must include Scripts/conda-unpack.exe and conda-unpack-script.py."
        }
    }

    $runtimePackageSource = $RuntimeArchive
    if (-not [string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
        $archiveSuffix = if ($RuntimeArchive.EndsWith(".tar.gz", [StringComparison]::OrdinalIgnoreCase)) { ".tar.gz" } else { ".tar" }
        $runtimePackageSource = Join-Path $distRoot ".signed-inference-env-$stamp$archiveSuffix"
        New-Item -ItemType Directory -Path $runtimeSignTarget -Force | Out-Null
        if ($archiveSuffix -eq ".tar.gz") {
            & tar.exe -xzf $RuntimeArchive -C $runtimeSignTarget
        } else {
            & tar.exe -xf $RuntimeArchive -C $runtimeSignTarget
        }
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract clean runtime for signing." }
        $runtimeSignPython = Join-Path $runtimeSignTarget "python.exe"
        $runtimeUnpackExe = Join-Path $runtimeSignTarget "Scripts\conda-unpack.exe"
        $runtimeUnpackScript = Join-Path $runtimeSignTarget "Scripts\conda-unpack-script.py"
        if (-not (Test-Path -LiteralPath $runtimeSignPython -PathType Leaf) -or
            -not (Test-Path -LiteralPath $runtimeUnpackExe -PathType Leaf) -or
            -not (Test-Path -LiteralPath $runtimeUnpackScript -PathType Leaf)) {
            throw "Conda runtime archive must contain python.exe and both conda-unpack launcher files."
        }
        $signMetadataPath = Join-Path $runtimeSignTarget "conda-meta"
        if (-not (Test-Path -LiteralPath $signMetadataPath -PathType Container) -or
            -not (Get-ChildItem -LiteralPath $signMetadataPath -Filter "*.json" -File | Select-Object -First 1)) {
            throw "Conda runtime archive must contain Conda package metadata to sign it safely."
        }
        $prefixMetadata = Get-ChildItem -LiteralPath $signMetadataPath -Filter "*.json" -File |
            ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json }
        foreach ($metadata in $prefixMetadata) {
            foreach ($entry in $metadata.paths_data.paths) {
                if ($entry.prefix_placeholder) {
                    $relative = $entry._path -replace "/", [IO.Path]::DirectorySeparatorChar
                    $mutablePath = Join-Path $runtimeSignTarget $relative
                    if (-not (Test-Path -LiteralPath $mutablePath -PathType Leaf)) {
                        if ($relative -match '(?i)\.(dll|exe|pyd|ocx|sys|efi|cpl|ps1)$') {
                            throw "Conda prefix-mutable native file is missing from runtime: $relative"
                        }
                        continue
                    }
                    $mutableSignature = Get-AuthenticodeSignature -LiteralPath $mutablePath
                    if ($mutableSignature.Status -notin @(
                        [System.Management.Automation.SignatureStatus]::Valid,
                        [System.Management.Automation.SignatureStatus]::NotSigned
                    )) {
                        throw "Conda prefix-mutable file has an invalid signature and cannot be safely packaged: $relative"
                    }
                }
            }
        }
        & $signScript -Path $runtimeSignTarget -CertificateThumbprint $SigningCertificateThumbprint -ExcludeCondaPrefixMutableFiles
        & $signScript -Path $runtimeSignTarget -VerifyOnly -ExcludeCondaPrefixMutableFiles
        $condaLauncherSignature = Get-AuthenticodeSignature -LiteralPath $runtimeUnpackExe
        if ($condaLauncherSignature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
            throw "Scripts/conda-unpack.exe must be Authenticode-signed by a trusted publisher; status is $($condaLauncherSignature.Status)."
        }
        if ($archiveSuffix -eq ".tar.gz") {
            & tar.exe -czf $runtimePackageSource -C $runtimeSignTarget .
        } else {
            & tar.exe -cf $runtimePackageSource -C $runtimeSignTarget .
        }
        if ($LASTEXITCODE -ne 0) { throw "Failed to create the signed inference runtime archive." }
        Remove-Item -LiteralPath $runtimeSignTarget -Recurse -Force

        if (Test-Path -LiteralPath $runtimeTarget) { Remove-Item -LiteralPath $runtimeTarget -Recurse -Force }
        New-Item -ItemType Directory -Path $runtimeTarget -Force | Out-Null
        if ($archiveSuffix -eq ".tar.gz") {
            & tar.exe -xzf $runtimePackageSource -C $runtimeTarget
        } else {
            & tar.exe -xf $runtimePackageSource -C $runtimeTarget
        }
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract signed runtime for final validation." }
        $runtimePython = Join-Path $runtimeTarget "python.exe"
        $condaUnpackScript = Join-Path $runtimeTarget "Scripts\conda-unpack-script.py"
        $condaUnpackExe = Join-Path $runtimeTarget "Scripts\conda-unpack.exe"
        Push-Location $runtimeTarget
        try {
            & $condaUnpackExe
            if ($LASTEXITCODE -ne 0) { throw "Signed runtime conda-unpack failed with exit code $LASTEXITCODE" }
        } finally {
            Pop-Location
        }
        & $signScript -Path $runtimeTarget -VerifyOnly -ExcludeCondaPrefixMutableFiles
        $unpackScriptSignature = Get-AuthenticodeSignature -LiteralPath $condaUnpackScript
        if ($unpackScriptSignature.Status -ne [System.Management.Automation.SignatureStatus]::NotSigned) {
            throw "Relocated conda-unpack-script.py unexpectedly has an Authenticode signature."
        }
        Push-Location $runtimeTarget
        try {
            $runtimeBin = Join-Path $runtimeTarget "Library\bin"
            $env:PATH = "$runtimeBin;$oldPath"
            & $runtimePython -c "import torch, cv2, numpy, scipy, torchvision; print('signed torch', torch.__version__, 'CUDA', torch.cuda.is_available()); print('signed opencv', cv2.__version__, 'torchvision', torchvision.__version__)"
            if ($LASTEXITCODE -ne 0) { throw "Signed Python runtime smoke test failed with exit code $LASTEXITCODE." }
            & (Join-Path $runtimeBin "ffmpeg.exe") -version | Select-Object -First 1
            if ($LASTEXITCODE -ne 0) { throw "Signed FFmpeg runtime smoke test failed." }
            & (Join-Path $runtimeBin "ffprobe.exe") -version | Select-Object -First 1
            if ($LASTEXITCODE -ne 0) { throw "Signed FFprobe runtime smoke test failed." }
        } finally {
            $env:PATH = $oldPath
            Pop-Location
        }
    }

    if ([string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
        Push-Location $runtimeTarget
        try {
            & $condaUnpackExe
            if ($LASTEXITCODE -ne 0) { throw "conda-unpack failed with exit code $LASTEXITCODE" }
            $runtimeBin = Join-Path $runtimeTarget "Library\bin"
            $env:PATH = "$runtimeBin;$oldPath"
            & $runtimePython -c "import torch, cv2, numpy, scipy, torchvision; print('torch', torch.__version__, 'CUDA', torch.cuda.is_available()); print('opencv', cv2.__version__, 'torchvision', torchvision.__version__)"
            if ($LASTEXITCODE -ne 0) { throw "Portable Python runtime import smoke test failed." }
            & (Join-Path $runtimeBin "ffmpeg.exe") -version | Select-Object -First 1
            if ($LASTEXITCODE -ne 0) { throw "Bundled FFmpeg runtime smoke test failed." }
            & (Join-Path $runtimeBin "ffprobe.exe") -version | Select-Object -First 1
            if ($LASTEXITCODE -ne 0) { throw "Bundled FFprobe runtime smoke test failed." }
        } finally {
            $env:PATH = $oldPath
            Pop-Location
        }
    }

    if ([string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
        $localCondaLauncher = Get-AuthenticodeSignature -LiteralPath $condaUnpackExe
        if ($localCondaLauncher.Status -eq [System.Management.Automation.SignatureStatus]::NotSigned) {
            Write-Warning "Local test runtime has unsigned Scripts/conda-unpack.exe; temporary pre-deployment mutation-policy warnings may need review. The signed release path signs it."
        } elseif ($localCondaLauncher.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
            throw "Conda-unpack launcher has an invalid Authenticode signature: $($localCondaLauncher.StatusMessage)"
        }
    }
    $runtimeBin = Join-Path $runtimeTarget "Library\bin"
    $packageRuntime = Join-Path $stage "runtime"
    New-Item -ItemType Directory -Path $packageRuntime -Force | Out-Null
    $runtimeArchiveName = if ($runtimePackageSource.EndsWith(".tar.gz", [StringComparison]::OrdinalIgnoreCase)) {
        "inference-env.tar.gz"
    } else {
        "inference-env.tar"
    }
    $packagedRuntimeArchive = Join-Path $packageRuntime $runtimeArchiveName
    Copy-Item -LiteralPath $runtimePackageSource -Destination $packagedRuntimeArchive
    if (-not [string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
        $sourceArchiveHash = (Get-FileHash -LiteralPath $runtimePackageSource -Algorithm SHA256).Hash
        $packagedArchiveHash = (Get-FileHash -LiteralPath $packagedRuntimeArchive -Algorithm SHA256).Hash
        if (-not [string]::Equals($sourceArchiveHash, $packagedArchiveHash, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Packaged inference runtime hash does not match the signed source archive."
        }
    }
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
    $runtimeSucceeded = $true
}

if ($runtimeSucceeded) {
    Remove-Item -LiteralPath $runtimeTarget -Recurse -Force
    if (Test-Path -LiteralPath $runtimeSignTarget) { Remove-Item -LiteralPath $runtimeSignTarget -Recurse -Force }
    if ($runtimePackageSource -ne $RuntimeArchive -and (Test-Path -LiteralPath $runtimePackageSource)) {
        Remove-Item -LiteralPath $runtimePackageSource -Force
    }
}

$licensesSource = Join-Path $modelTarget "raft_backend\LICENSE"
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

if (-not [string]::IsNullOrWhiteSpace($SigningCertificateThumbprint)) {
    $signScript = Join-Path $PSScriptRoot "sign-windows.ps1"
    & $signScript -Path $stage -CertificateThumbprint $SigningCertificateThumbprint
    & $signScript -Path $stage -VerifyOnly
} else {
    Write-Warning "Created an unsigned test package by explicit request. Do not distribute it to systems enforcing Smart App Control or code-integrity signing policies."
}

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
