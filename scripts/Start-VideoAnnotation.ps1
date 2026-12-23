param([switch]$PrepareOnly)

$ErrorActionPreference = "Stop"
if ($PrepareOnly) {
    # Setup may inherit PowerShell 7 module paths while running Windows PowerShell 5.1.
    $env:PSModulePath = Join-Path $PSHOME "Modules"
    Import-Module "$PSHOME\Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1"
    if ([Console]::IsOutputRedirected) {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    }
}
$gzipArchive = Join-Path $PSScriptRoot "runtime\inference-env.tar.gz"
$tarArchive = Join-Path $PSScriptRoot "runtime\inference-env.tar"
$archive = if (Test-Path -LiteralPath $gzipArchive -PathType Leaf) { $gzipArchive } else { $tarArchive }
if (-not (Test-Path -LiteralPath $archive -PathType Leaf)) {
    throw "The inference runtime archive is missing: $archive"
}
$packageRoot = $PSScriptRoot
$runtimeRoot = Join-Path $packageRoot "runtime"
$environment = Join-Path $runtimeRoot "inference-env"
foreach ($directory in @($runtimeRoot, $environment)) {
    if ((Test-Path -LiteralPath $directory) -and
        ((Get-Item -LiteralPath $directory -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Cannot prepare the inference runtime in a linked folder: $directory"
    }
}
$packageBin = Join-Path $packageRoot "bin"
$packageTools = @("ffmpeg.exe", "ffprobe.exe")
$env:PYTHONHOME = $null
$env:PYTHONPATH = $null
$env:PYTHONNOUSERSITE = "1"
$marker = Join-Path $environment ".conda-unpacked-path"
$runtimeHashMarker = Join-Path $environment ".distribution-runtime-sha256"
$expectedRuntimeHash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
$preparedHash = ""

function Test-InferenceRuntime {
    param(
        [string]$PythonPath,
        [string]$LibraryBin,
        [string]$FailureMessage
    )

    Write-Host "Checking the inference runtime."
    $oldPath = $env:PATH
    $previousErrorAction = $ErrorActionPreference
    try {
        $env:PATH = "$LibraryBin;$oldPath"
        # Windows PowerShell 5 can treat redirected native stderr as a terminating error.
        # Capture it with the exit code so application-control errors reach the diagnostic below.
        $ErrorActionPreference = "Continue"
        $output = & $PythonPath -c "import torch, torchvision, cv2; print('PyTorch', torch.__version__, 'CUDA available:', torch.cuda.is_available()); print('torchvision', torchvision.__version__, 'OpenCV', cv2.__version__)" 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $env:PATH = $oldPath
        $ErrorActionPreference = $previousErrorAction
    }

    foreach ($line in $output) { Write-Host $line }
    if ($exitCode -ne 0) {
        $diagnostic = $output -join [Environment]::NewLine
        if ($diagnostic -match '(?i)(WinError\s*4551|application control policy has blocked|应用程序控制策略已阻止)') {
            throw @"
Windows 应用程序控制策略阻止了 PyTorch 组件加载（错误 4551）。当前归档对应的运行环境已解压并保留；使用同一归档再次启动不会重新解压。更换新版完整目录或安装包后，启动器会依据归档哈希重建运行环境。
请从软件提供方获取正式签名的完整版本。若这是单位管理的电脑且正式签名版仍被拦截，请将上方被阻止文件路径及诊断日志交给管理员检查 Windows Code Integrity / AppLocker 策略。
不要单独替换 DLL，也不要关闭系统应用控制策略。
"@
        }
        throw "$FailureMessage Exit code: $exitCode."
    }
}

if (Test-Path -LiteralPath $marker -PathType Leaf) {
    $preparedAt = (Get-Content -LiteralPath $marker -Raw).Trim()
    if (-not [string]::Equals($preparedAt, $environment, [StringComparison]::OrdinalIgnoreCase) -or
        -not (Test-Path -LiteralPath (Join-Path $environment "python.exe") -PathType Leaf)) {
        Write-Host "This package moved to a new folder. Rebuilding the relocated Python environment."
        Remove-Item -LiteralPath $environment -Recurse -Force
    } else {
        $preparedHash = if (Test-Path -LiteralPath $runtimeHashMarker -PathType Leaf) {
            (Get-Content -LiteralPath $runtimeHashMarker -Raw).Trim()
        } else {
            ""
        }
        if (-not [string]::Equals($preparedHash, $expectedRuntimeHash, [StringComparison]::OrdinalIgnoreCase)) {
            Write-Host "The packaged runtime changed. Replacing the previous extracted environment."
            Remove-Item -LiteralPath $environment -Recurse -Force
        } else {
            $runtimeBin = Join-Path (Join-Path $environment "Library") "bin"
            Test-InferenceRuntime -PythonPath (Join-Path $environment "python.exe") -LibraryBin $runtimeBin -FailureMessage "Inference runtime validation failed."
            foreach ($toolName in $packageTools) {
                $toolPath = Join-Path $packageBin $toolName
                if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) { throw "Packaged FFmpeg tool is missing: $toolPath" }
            }
        }
    }
}
if (-not (Test-Path -LiteralPath $marker -PathType Leaf) -or
    -not [string]::Equals($preparedHash, $expectedRuntimeHash, [StringComparison]::OrdinalIgnoreCase)) {
    if (Test-Path -LiteralPath $environment -PathType Container) {
        Remove-Item -LiteralPath $environment -Recurse -Force
    }
    New-Item -ItemType Directory -Path $environment -Force | Out-Null
    Write-Host "Extracting the inference runtime. This can take several minutes."
    if ([IO.Path]::GetExtension($archive) -ieq ".gz") {
        & "$env:SystemRoot\System32\tar.exe" -xzf $archive -C $environment
    } else {
        & "$env:SystemRoot\System32\tar.exe" -xf $archive -C $environment
    }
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

    Set-Content -LiteralPath $marker -Value $environment -Encoding utf8
    Set-Content -LiteralPath $runtimeHashMarker -Value $expectedRuntimeHash -Encoding ascii
    $libraryBin = Join-Path (Join-Path $environment "Library") "bin"
    Test-InferenceRuntime -PythonPath $python -LibraryBin $libraryBin -FailureMessage "Inference runtime smoke test failed."
}

if ($PrepareOnly) {
    foreach ($toolName in $packageTools) {
        $version = & (Join-Path $packageBin $toolName) -version
        if ($LASTEXITCODE -ne 0) { throw "Failed to run $toolName (exit code $LASTEXITCODE)." }
        $version | Select-Object -First 1
    }
} else {
    $oldPath = $env:PATH
    $runtimeBin = Join-Path (Join-Path $environment "Library") "bin"
    $env:PATH = "$packageBin;$runtimeBin;$oldPath"
    Start-Process -FilePath (Join-Path $packageRoot "VideoAnnotation.exe") -WorkingDirectory $packageRoot
}

