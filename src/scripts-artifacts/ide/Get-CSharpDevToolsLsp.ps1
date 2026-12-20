<#
.SYNOPSIS
    Pre-installs the C# Dev Tools language server into the sandbox's portable VS Code data folder.

.DESCRIPTION
    The C# Dev Tools extension ships without its language server. On first activation it downloads
    'csharp-dev-tools-lsp-<rid>.zip' from the GitHub release 'v<lspVersion>' of its repository into
    '<VS Code data>/user-data/User/globalStorage/jakubkozera.csharp-dev-tools/lsp/<lspVersion>'. That download
    cannot work when the sandbox is moved into an air-gapped environment.

    This script does the download while the sandbox is built. It reads 'lspVersion' from the extension's own
    package.json inside the bundled VSIX, so the language server always matches the extension that the sandbox
    installs, downloads the zip of the target operating system, verifies the SHA-256 digest that GitHub publishes for
    the asset, checks the archive entries, and extracts the zip into the folder the extension looks in first. The
    extension then finds the language server and never goes online.

.PARAMETER OperatingSystem
    Target operating system of the sandbox: Windows or Linux. VS Code portable is not part of the macOS sandbox.

.PARAMETER VsixDirectory
    Directory that holds the downloaded extension packages (normally '<sandbox>/bot-utilities/vsixs').

.PARAMETER ArchiveDirectory
    Directory that receives the downloaded language server zip.

.PARAMETER VsCodeDataDirectory
    The 'data' folder of the portable VS Code (normally '<sandbox>/bot-utilities/vs-code/data').

.PARAMETER Token
    Optional GitHub token, sent only to the GitHub API to avoid its anonymous rate limit.

.EXAMPLE
    .\Get-CSharpDevToolsLsp.ps1 -OperatingSystem Windows -VsixDirectory C:\stage\bot-utilities\vsixs -ArchiveDirectory C:\work -VsCodeDataDirectory C:\stage\bot-utilities\vs-code\data

.OUTPUTS
    PSCustomObject with LspVersion, RuntimeIdentifier, AssetName, ArchivePath, and InstallPath.

.NOTES
    Compatible with Windows PowerShell 5.1 and PowerShell 7 on Windows and Linux. Writes only inside the
    archive directory and the VS Code data directory. A language server for Linux that is extracted on a Windows
    host loses its executable bits; the script marks the files executable with chmod when the host provides it and
    warns otherwise.
#>
#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Windows', 'Linux')]
    [string]$OperatingSystem,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$VsixDirectory,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ArchiveDirectory,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$VsCodeDataDirectory,

    [Parameter()]
    [string]$Token
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression.FileSystem

# The extension, its release repository, and the zip of each target ('{0}' is the runtime identifier).
$extensionPackagePattern = 'jakubkozera.csharp-dev-tools.*.vsix'
$releaseRepository = 'jakubkozera/vsc-csharp-dev-tools'
$assetNameTemplate = 'csharp-dev-tools-lsp-{0}.zip'
$runtimeIdentifiers = @{
    'Linux' = 'linux-x64'
    'Windows' = 'win-x64'
}

# The folder the extension fills with the language server, relative to the VS Code data folder.
$globalStorageSegments = @('user-data', 'User', 'globalStorage', 'jakubkozera.csharp-dev-tools', 'lsp')

<#
.SYNOPSIS
    Tests whether the current host runs Windows.
#>
function Test-WindowsHost {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Read the Core-only automatic variable indirectly so strict mode stays safe in Windows PowerShell.
    $isWindowsVariable = Get-Variable -Name IsWindows -ErrorAction SilentlyContinue

    if ($null -ne $isWindowsVariable) {
        return [bool]$isWindowsVariable.Value
    }

    return $env:OS -eq 'Windows_NT'
}

<#
.SYNOPSIS
    Reads the 'lspVersion' that the newest bundled extension package declares.
#>
function Get-LspVersion {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory,

        [Parameter(Mandatory = $true)]
        [string]$PackagePattern
    )

    # Pick the newest package, so a folder that still holds an older download cannot decide the version.
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "The extension package folder '$Directory' does not exist."
    }

    $package = Get-ChildItem -LiteralPath $Directory -Filter $PackagePattern -File |
        Sort-Object -Property LastWriteTimeUtc -Descending |
        Select-Object -First 1

    if (-not $package) {
        throw "No '$PackagePattern' package was found in '$Directory'."
    }

    # Read package.json straight from the VSIX, because the version is part of the extension, not of this script.
    $archive = [System.IO.Compression.ZipFile]::OpenRead($package.FullName)

    try {
        $entry = $archive.GetEntry('extension/package.json')

        if ($null -eq $entry) {
            throw "The package '$($package.Name)' has no extension/package.json."
        }

        $reader = New-Object -TypeName System.IO.StreamReader -ArgumentList $entry.Open()

        try {
            $manifest = ConvertFrom-Json -InputObject $reader.ReadToEnd()
        }
        finally {
            $reader.Dispose()
        }
    }
    finally {
        $archive.Dispose()
    }

    # The version names a folder and a release tag, so accept only a plain dotted number.
    $versionProperty = $manifest.PSObject.Properties['lspVersion']

    if (-not $versionProperty -or [string]$versionProperty.Value -notmatch '^\d+(\.\d+){1,3}$') {
        throw "The package '$($package.Name)' does not declare a valid lspVersion."
    }

    return [string]$versionProperty.Value
}

<#
.SYNOPSIS
    Resolves the language server asset of a release together with its published SHA-256 digest.
#>
function Resolve-VerifiedLspAsset {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter(Mandatory = $true)]
        [string]$AssetName,

        [Parameter()]
        [string]$Token
    )

    # Read the metadata of the exact release tag; the token goes to the API only, never to the asset download.
    $headers = @{
        'Accept' = 'application/vnd.github+json'
        'User-Agent' = 'g4-sandbox-builder'
        'X-GitHub-Api-Version' = '2022-11-28'
    }

    if (-not [string]::IsNullOrWhiteSpace($Token)) {
        $headers['Authorization'] = "Bearer $Token"
    }

    $requestParameters = @{
        Headers = $headers
        Method = 'Get'
        Uri = "https://api.github.com/repos/$Repository/releases/tags/v$Version"
        UseBasicParsing = $true
    }
    $release = Invoke-RestMethod @requestParameters
    $asset = @($release.assets) | Where-Object { $_.name -eq $AssetName } | Select-Object -First 1

    if (-not $asset) {
        throw "Asset '$AssetName' was not found in release 'v$Version' of '$Repository'."
    }

    # Require the digest GitHub publishes for the asset, so the download can be verified before use.
    $digestProperty = $asset.PSObject.Properties['digest']

    if (-not $digestProperty -or -not $digestProperty.Value) {
        $message = "Asset '$AssetName' does not publish a SHA-256 digest."
        throw [System.Security.SecurityException]::new($message)
    }

    $digest = ([string]$digestProperty.Value).Trim().ToLowerInvariant() -replace '^sha256:', ''

    if ($digest -notmatch '^[0-9a-f]{64}$') {
        $message = "Asset '$AssetName' publishes an invalid SHA-256 digest."
        throw [System.Security.SecurityException]::new($message)
    }

    return [pscustomobject]@{
        AssetName = $AssetName
        DownloadUrl = [string]$asset.browser_download_url
        Sha256 = $digest
    }
}

<#
.SYNOPSIS
    Downloads a resolved asset and verifies its SHA-256 digest.
#>
function Receive-VerifiedLspAsset {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Asset,

        [Parameter(Mandatory = $true)]
        [string]$Directory
    )

    # Download into the archive directory; progress rendering slows Windows PowerShell downloads a lot.
    New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    $archivePath = Join-Path -Path $Directory -ChildPath $Asset.AssetName
    $downloadParameters = @{
        Headers = @{ 'User-Agent' = 'g4-sandbox-builder' }
        OutFile = $archivePath
        Uri = $Asset.DownloadUrl
        UseBasicParsing = $true
    }

    Write-Information -MessageData "Downloading verified release asset: '$($Asset.AssetName)'" -InformationAction Continue
    $previousProgressPreference = $ProgressPreference

    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest @downloadParameters
    }
    finally {
        $ProgressPreference = $previousProgressPreference
    }

    # Reject and remove a payload whose digest differs from the published one.
    $actualHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()

    if ($actualHash -ne $Asset.Sha256) {
        Remove-Item -LiteralPath $archivePath -Force
        $message = "SHA-256 mismatch for '$($Asset.AssetName)'. Expected $($Asset.Sha256); received $actualHash."
        throw [System.Security.SecurityException]::new($message)
    }

    return $archivePath
}

<#
.SYNOPSIS
    Fails when a path is not inside a root folder.
#>
function Assert-PathWithinRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$RootPath
    )

    # Compare full paths with a trailing separator, so a sibling such as 'data-old' never counts as inside 'data'.
    $separator = [System.IO.Path]::DirectorySeparatorChar
    $fullRoot = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/') + $separator
    $fullPath = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/') + $separator
    $isInside = $fullPath.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase) -and $fullPath.Length -gt $fullRoot.Length

    if (-not $isInside) {
        throw "Refusing to touch '$Path' because it is outside '$RootPath'."
    }
}

<#
.SYNOPSIS
    Checks the zip entries and extracts the archive into an empty folder.
#>
function Expand-LspArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath
    )

    # List the entries first and reject absolute paths and parent traversal, so nothing lands outside the folder.
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)

    try {
        foreach ($entry in $archive.Entries) {
            $isAbsoluteEntry = $entry.FullName -match '^([\\/]|[A-Za-z]:)'
            $isTraversalEntry = $entry.FullName -match '(^|[\\/])\.\.([\\/]|$)'

            if ($isAbsoluteEntry -or $isTraversalEntry) {
                $message = "The archive '$ArchivePath' contains an unsafe entry '$($entry.FullName)'."
                throw [System.IO.InvalidDataException]::new($message)
            }
        }
    }
    finally {
        $archive.Dispose()
    }

    # Extract the checked archive; the .NET reader keeps the executable bits under PowerShell 7 on Linux.
    New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
    [System.IO.Compression.ZipFile]::ExtractToDirectory($ArchivePath, $DestinationPath)
}

# Resolve the extension's language server version and the asset of the target operating system.
$lspVersion = Get-LspVersion -Directory $VsixDirectory -PackagePattern $extensionPackagePattern
$runtimeIdentifier = $runtimeIdentifiers[$OperatingSystem]
$assetName = $assetNameTemplate -f $runtimeIdentifier
Write-Information -MessageData "C# Dev Tools language server version: $lspVersion ($assetName)" -InformationAction Continue

$assetParameters = @{
    AssetName = $assetName
    Repository = $releaseRepository
    Token = $Token
    Version = $lspVersion
}
$asset = Resolve-VerifiedLspAsset @assetParameters

# Download the zip and verify it before anything is extracted.
$archivePath = Receive-VerifiedLspAsset -Asset $asset -Directory $ArchiveDirectory

# Replace the version folder, which is exactly what the extension itself does before it extracts a download.
$lspRootPath = $VsCodeDataDirectory

foreach ($segment in $globalStorageSegments) {
    $lspRootPath = Join-Path -Path $lspRootPath -ChildPath $segment
}

$installPath = Join-Path -Path $lspRootPath -ChildPath $lspVersion
Assert-PathWithinRoot -Path $installPath -RootPath $VsCodeDataDirectory

if (Test-Path -LiteralPath $installPath) {
    Remove-Item -LiteralPath $installPath -Recurse -Force
}

try {
    Write-Information -MessageData "Extracting the language server into: '$installPath'" -InformationAction Continue
    Expand-LspArchive -ArchivePath $archivePath -DestinationPath $installPath

    # Fail when the server is missing, so a changed archive layout cannot ship a folder the extension would reject.
    # The extension accepts the apphost of the platform or the .NET assembly.
    $serverFileNames = @('CsharpDevTools.exe', 'CsharpDevTools', 'CsharpDevTools.dll')
    $serverPaths = @($serverFileNames | ForEach-Object { [System.IO.Path]::Combine($installPath, 'LanguageServer', $_) })
    $hasServer = @($serverPaths | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }).Count -gt 0

    if (-not $hasServer) {
        $message = "The language server archive did not contain a CsharpDevTools program in 'LanguageServer'."
        throw [System.IO.InvalidDataException]::new($message)
    }
}
catch {
    # Leave no half-extracted folder behind: the extension would treat it as a finished install.
    if (Test-Path -LiteralPath $installPath) {
        Remove-Item -LiteralPath $installPath -Recurse -Force
    }

    throw
}

# Mark the Linux programs executable when the host extracted them without their bits, as the extension would.
$isCrossHostLinuxTarget = $OperatingSystem -eq 'Linux' -and (Test-WindowsHost)

if ($OperatingSystem -eq 'Linux' -and -not $isCrossHostLinuxTarget) {
    $chmodCommand = Get-Command -Name chmod -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($chmodCommand) {
        $executablePaths = @(
            [System.IO.Path]::Combine($installPath, 'LanguageServer', 'CsharpDevTools'),
            [System.IO.Path]::Combine($installPath, 'DebuggerMono', 'monodbg')
        )

        foreach ($executablePath in $executablePaths) {
            if (Test-Path -LiteralPath $executablePath -PathType Leaf) {
                & $chmodCommand.Source '+x' $executablePath

                if ($LASTEXITCODE -ne 0) {
                    throw "chmod failed for '$executablePath' (exit code: $LASTEXITCODE)."
                }
            }
        }
    }
}
elseif ($isCrossHostLinuxTarget) {
    Write-Warning 'The Linux language server was extracted on a Windows host, so its files are not marked executable. Build the Linux sandbox on a Linux host, or run chmod +x on LanguageServer/CsharpDevTools and DebuggerMono/monodbg before first use.'
}

Write-Information -MessageData 'C# Dev Tools language server pre-installed.' -InformationAction Continue
Write-Information -MessageData "Version:      $lspVersion" -InformationAction Continue
Write-Information -MessageData "Destination:  $installPath" -InformationAction Continue

# Return a summary object so the caller or a test can inspect the result without parsing host output.
return [pscustomobject]@{
    ArchivePath = $archivePath
    AssetName = $assetName
    InstallPath = $installPath
    LspVersion = $lspVersion
    RuntimeIdentifier = $runtimeIdentifier
}
