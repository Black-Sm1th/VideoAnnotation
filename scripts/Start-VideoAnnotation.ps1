param([switch]$PrepareOnly)

$ErrorActionPreference = "Stop"
$archive = Join-Path $PSScriptRoot "runtime\inference-env.tar"
if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
    throw "The inference runtime archive is missing: $archive"
}
$packageRoot = $PSScriptRoot
$runtimeRoot = Join-Path $packageRoot "runtime"
$environment = Join-Path $runtimeRoot "inference-env"
$packageBin = Join-Path $packageRoot "bin"
$packageTools = @("ffmpeg.exe", "ffprobe.exe")
$marker = Join-Path $environment ".conda-unpacked-path"

if (Test-Path -LiteralPath $marker -PathType Leaf) {
    $preparedAt = (Get-Content -LiteralPath $marker -Raw).Trim()
    if (-not [string]::Equals($preparedAt, $environment, [StringComparison]::OrdinalIgnoreCase)) {
        throw "This folder was moved after runtime setup. Extract the distribution again in its final location."
    }
    $runtimeBin = Join-Path (Join-Path $environment "Library") "bin"
    $oldPath = $env:PATH
    try {
        $env:PATH = "$runtimeBin;$oldPath"
        & (Join-Path $environment "python.exe") -c "import torch, torchvision, cv2; print('PyTorch', torch.__version__, 'CUDA available:', torch.cuda.is_available()); print('torchvision', torchvision.__version__, 'OpenCV', cv2.__version__)"
        if ($LASTEXITCODE -ne 0) { throw "Inference runtime validation failed." }
        foreach ($toolName in $packageTools) {
            $toolPath = Join-Path $packageBin $toolName
            if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) { throw "Packaged FFmpeg tool is missing: $toolPath" }
        }
    } finally {
        $env:PATH = $oldPath
    }
} else {
    New-Item -ItemType Directory -Path $environment -Force | Out-Null
    Write-Host "Extracting the 5 GB inference runtime. This can take several minutes."
    & tar.exe -xf $archive -C $environment
    if ($LASTEXITCODE -ne 0) { throw "Runtime extraction failed with exit code $LASTEXITCODE." }

    $python = Join-Path $environment "python.exe"
    $unpack = Join-Path (Join-Path $environment "Scripts") "conda-unpack.exe"
    if (-not (Test-Path -LiteralPath $python -PathType Leaf) -or -not (Test-Path -LiteralPath $unpack -PathType Leaf)) {
        throw "The extracted inference runtime is incomplete."
    }

    foreach ($toolName in $packageTools) {
        $toolPath = Join-Path $packageBin $toolName
        if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) { throw "Packaged FFmpeg tool is missing: $toolPath" }
    }

    Write-Host "Preparing Python, PyTorch and FFmpeg paths. This runs once after extraction."
    Push-Location $environment
    try {
        & $unpack
        if ($LASTEXITCODE -ne 0) { throw "conda-unpack failed with exit code $LASTEXITCODE." }
    } finally {
        Pop-Location
    }

    $oldPath = $env:PATH
    try {
        $libraryBin = Join-Path (Join-Path $environment "Library") "bin"
        $env:PATH = "$libraryBin;$oldPath"
        & $python -c "import torch, torchvision, cv2; print('PyTorch', torch.__version__, 'CUDA available:', torch.cuda.is_available()); print('torchvision', torchvision.__version__, 'OpenCV', cv2.__version__)"
        if ($LASTEXITCODE -ne 0) { throw "Inference runtime smoke test failed." }
    } finally {
        $env:PATH = $oldPath
    }

    Set-Content -LiteralPath $marker -Value $environment -Encoding utf8
}

if (-not $PrepareOnly) {
    $oldPath = $env:PATH
    $runtimeBin = Join-Path (Join-Path $environment "Library") "bin"
    $env:PATH = "$packageBin;$runtimeBin;$oldPath"
    Start-Process -FilePath (Join-Path $packageRoot "VideoAnnotation.exe") -WorkingDirectory $packageRoot
}

