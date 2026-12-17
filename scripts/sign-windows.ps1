[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [string]$CertificateThumbprint = "",
    [switch]$VerifyOnly,
    [switch]$ValidateOnly,
    [switch]$ExcludeCondaPrefixMutableFiles,
    [string]$TimestampServer = "http://timestamp.digicert.com",
    [string]$SignToolPath = ""
)

$ErrorActionPreference = "Stop"
$target = Get-Item -LiteralPath $Path -ErrorAction Stop
$nativeExtensions = @(".dll", ".exe", ".pyd", ".ocx", ".sys", ".efi", ".cpl")
if ($target.PSIsContainer) {
    $signatureExtensions = @($nativeExtensions | ForEach-Object { $_.ToUpperInvariant() })
    $signatureFiles = @(Get-ChildItem -LiteralPath $target.FullName -File -Recurse -Force |
        Where-Object { $_.Extension.ToUpperInvariant() -in $signatureExtensions -or $_.Extension -ieq ".ps1" })
} else {
    if ($nativeExtensions -notcontains $target.Extension.ToLowerInvariant()) {
        throw "Target is not a supported Windows native binary: $($target.FullName)"
    }
    $signatureFiles = @($target)
}
if ($signatureFiles.Count -eq 0) {
    throw "No Windows native binaries or PowerShell scripts were found under $($target.FullName)."
}

$excludedFiles = @{}
if ($ExcludeCondaPrefixMutableFiles -and $target.PSIsContainer) {
    $condaMeta = Join-Path $target.FullName "conda-meta"
    if (-not (Test-Path -LiteralPath $condaMeta -PathType Container)) {
        throw "Cannot identify Conda prefix-mutable binaries: missing $condaMeta"
    }
    foreach ($metadataFile in Get-ChildItem -LiteralPath $condaMeta -Filter "*.json" -File) {
        $metadata = Get-Content -LiteralPath $metadataFile.FullName -Raw | ConvertFrom-Json
        foreach ($entry in $metadata.paths_data.paths) {
            if ($entry.prefix_placeholder) {
                $relativePath = $entry._path -replace "/", [IO.Path]::DirectorySeparatorChar
                $excludedFiles[(Join-Path $target.FullName $relativePath).ToLowerInvariant()] = $true
            }
        }
    }
    $signatureFiles = @($signatureFiles | Where-Object { -not $excludedFiles.ContainsKey($_.FullName.ToLowerInvariant()) })
}
if ($signatureFiles.Count -eq 0) {
    throw "No Windows native binaries or PowerShell scripts remain after applying exclusions."
}

$thumbprint = ($CertificateThumbprint -replace "\s", "").ToUpperInvariant()
$certificate = $null
$certificateStore = $null
if (-not $VerifyOnly) {
    if ([string]::IsNullOrWhiteSpace($thumbprint)) {
        throw "Provide -CertificateThumbprint when signing files."
    }
    foreach ($store in @(
        @{ Path = "Cert:\CurrentUser\My"; Machine = $false },
        @{ Path = "Cert:\LocalMachine\My"; Machine = $true }
    )) {
        $candidate = Get-ChildItem -Path $store.Path -ErrorAction SilentlyContinue |
            Where-Object { $_.Thumbprint -eq $thumbprint } | Select-Object -First 1
        if ($candidate) {
            $certificate = $candidate
            $certificateStore = $store
            break
        }
    }
    if (-not $certificate) {
        throw "Code-signing certificate $thumbprint was not found in CurrentUser\My or LocalMachine\My."
    }
    if (-not $certificate.HasPrivateKey) {
        throw "Code-signing certificate $thumbprint does not have an accessible private key."
    }
    $ekuExtension = $certificate.Extensions |
        Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } |
        Select-Object -First 1
    if (-not $ekuExtension -or -not ($ekuExtension.EnhancedKeyUsages | Where-Object { $_.Value -eq "1.3.6.1.5.5.7.3.3" })) {
        throw "Certificate $thumbprint is not valid for Code Signing (EKU 1.3.6.1.5.5.7.3.3)."
    }
    if ($certificate.NotBefore -gt (Get-Date) -or $certificate.NotAfter -le (Get-Date)) {
        throw "Code-signing certificate $thumbprint is not currently valid."
    }
}

if ($ValidateOnly) {
    Write-Output "Code-signing certificate is valid for release use: $($certificate.Subject)"
    return
}

if ([string]::IsNullOrWhiteSpace($SignToolPath)) {
    $command = Get-Command signtool.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) {
        $SignToolPath = $command.Source
    } else {
        $kitsRoot = Join-Path ([Environment]::GetEnvironmentVariable("ProgramFiles(x86)")) "Windows Kits\10\bin"
        $command = Get-ChildItem -LiteralPath $kitsRoot -Filter "signtool.exe" -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Directory.Name -eq "x64" } |
            Sort-Object FullName -Descending | Select-Object -First 1
        if (-not $command) { throw "signtool.exe was not found. Install the Windows SDK or provide -SignToolPath." }
        $SignToolPath = $command.FullName
    }
}
if (-not (Test-Path -LiteralPath $SignToolPath -PathType Leaf)) {
    throw "signtool.exe was not found: $SignToolPath"
}

$signedCount = 0
$skippedSignedCount = 0
foreach ($file in $signatureFiles) {
    $existingSignature = Get-AuthenticodeSignature -LiteralPath $file.FullName
    if ($VerifyOnly) {
        if ($existingSignature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
            throw "Authenticode verification failed for $($file.FullName): $($existingSignature.StatusMessage)"
        }
        $skippedSignedCount++
        continue
    }
    if ($existingSignature.Status -notin @(
        [System.Management.Automation.SignatureStatus]::Valid,
        [System.Management.Automation.SignatureStatus]::NotSigned
    )) {
        throw "Refusing to overwrite a non-valid existing signature on $($file.FullName): $($existingSignature.StatusMessage)"
    }
    if ($existingSignature.Status -eq [System.Management.Automation.SignatureStatus]::Valid -and $file.Extension -ieq ".ps1") {
        $skippedSignedCount++
        continue
    }

    if ($file.Extension -ieq ".ps1") {
        $signatureParameters = @{
            LiteralPath = $file.FullName
            Certificate = $certificate
            HashAlgorithm = "SHA256"
        }
        if (-not [string]::IsNullOrWhiteSpace($TimestampServer)) {
            $signatureParameters.TimestampServer = $TimestampServer
        }
        $signResult = Set-AuthenticodeSignature @signatureParameters
        if ($signResult.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
            throw "PowerShell script signing failed for $($file.FullName): $($signResult.StatusMessage)"
        }
    } else {
        $signArgs = @("sign", "/as", "/fd", "SHA256", "/sha1", $thumbprint, "/s", "My")
        if ($certificateStore.Machine) { $signArgs += "/sm" }
        if (-not [string]::IsNullOrWhiteSpace($TimestampServer)) {
            $signArgs += @("/tr", $TimestampServer, "/td", "SHA256")
        }
        $signArgs += $file.FullName
        $signOutput = & $SignToolPath @signArgs 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "signtool failed to sign $($file.FullName) (exit code $LASTEXITCODE): $($signOutput -join [Environment]::NewLine)"
        }
    }

    $finalSignature = Get-AuthenticodeSignature -LiteralPath $file.FullName
    if ($finalSignature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        throw "Signature verification failed for $($file.FullName): $($finalSignature.StatusMessage)"
    }
    $signedCount++
}

if ($VerifyOnly) {
    Write-Output "Verified Authenticode signatures on $($signedCount + $skippedSignedCount) native binaries and PowerShell scripts; excluded $($excludedFiles.Count) Conda prefix-mutable binaries."
} else {
    Write-Output "Signed $signedCount files and retained $skippedSignedCount existing signatures; excluded $($excludedFiles.Count) Conda prefix-mutable binaries."
}
