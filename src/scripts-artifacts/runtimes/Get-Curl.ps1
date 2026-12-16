<#
.SYNOPSIS
    Downloads a portable, statically linked curl build into the sandbox.

.DESCRIPTION
    Resolves the latest 'stunnel/static-curl' release, picks the x86_64 asset of the target operating system,
    verifies the SHA-256 digest that GitHub publishes for it, checks the archive entries, and extracts the archive
    into the destination directory. The archive has no top-level folder, so 'curl' (or 'curl.exe') lands directly
    in the destination root.

    The curl project publishes only source archives on GitHub, so the sandbox takes the static builds of the
    'stunnel/static-curl' project, which follow the curl releases and ship one build per operating system.

    When the build host runs the same operating system as the target, the script also runs 'curl --version' as a
    smoke check.

.PARAMETER OperatingSystem
    Target operating system of the sandbox: Windows, Linux, or MacOs.

.PARAMETER ArchiveDirectory
    Directory that receives the downloaded archive.

.PARAMETER DestinationDirectory
    Directory that receives the extracted curl files (normally '<sandbox>/bot-utilities/curl').

.PARAMETER Clean
    Removes the destination directory before the extraction.

.EXAMPLE
    .\Get-Curl.ps1 -OperatingSystem Windows -ArchiveDirectory C:\work -DestinationDirectory C:\stage\bot-utilities\curl -Clean

.OUTPUTS
    PSCustomObject with Version, AssetName, ExecutablePath, and ArchivePath.

.NOTES
    Compatible with Windows PowerShell 5.1 and PowerShell 7 on Windows, Linux, and macOS. Extraction uses the
    'tar' on PATH (Windows 10 and later ship one that reads .tar.xz).
#>
#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Windows', 'Linux', 'MacOs')]
    [string]$OperatingSystem,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ArchiveDirectory,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$DestinationDirectory,

    [Parameter()]
    [switch]$Clean
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# The repository that publishes static curl builds, and the asset name of each target ('{0}' is the version).
$curlRepository = 'stunnel/static-curl'
$assetNameTemplates = @{
    'Linux' = 'curl-linux-x86_64-musl-{0}.tar.xz'
    'MacOs' = 'curl-macos-x86_64-{0}.tar.xz'
    'Windows' = 'curl-windows-x86_64-{0}.tar.xz'
}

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
    Resolves the operating system of the current host as Windows, Linux, or MacOs.
#>
function Get-HostOperatingSystem {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if (Test-WindowsHost) {
        return 'Windows'
    }

    # Only PowerShell 7 runs outside Windows, so IsMacOS exists whenever this line is reached.
    $isMacOsVariable = Get-Variable -Name IsMacOS -ErrorAction SilentlyContinue

    if ($null -ne $isMacOsVariable -and [bool]$isMacOsVariable.Value) {
        return 'MacOs'
    }

    return 'Linux'
}

<#
.SYNOPSIS
    Resolves the latest release asset of a repository together with its published SHA-256 digest.
#>
function Resolve-VerifiedGitHubAsset {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [string]$AssetNameTemplate
    )

    # Read the latest release metadata; the API needs a user agent and stays unauthenticated for a public repo.
    $headers = @{
        'Accept' = 'application/vnd.github+json'
        'User-Agent' = 'g4-sandbox-builder'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    $requestParameters = @{
        Headers = $headers
        Method = 'Get'
        Uri = "https://api.github.com/repos/$Repository/releases/latest"
        UseBasicParsing = $true
    }
    $release = Invoke-RestMethod @requestParameters

    if (-not $release.tag_name -or -not $release.assets) {
        throw "GitHub release metadata for '$Repository' is incomplete."
    }

    # Parse the version from the tag so the asset name of this exact release can be built.
    $versionMatch = [regex]::Match([string]$release.tag_name, '\d+(?:\.\d+)+')

    if (-not $versionMatch.Success) {
        throw "Could not parse a version from the GitHub release tag '$($release.tag_name)'."
    }

    $assetName = $AssetNameTemplate -f $versionMatch.Value
    $asset = @($release.assets) | Where-Object { $_.name -eq $assetName } | Select-Object -First 1

    if (-not $asset) {
        throw "Asset '$assetName' was not found in release '$($release.tag_name)' of '$Repository'."
    }

    # Require the digest GitHub publishes for the asset, so the download can be verified before use.
    $digestProperty = $asset.PSObject.Properties['digest']

    if (-not $digestProperty -or -not $digestProperty.Value) {
        $message = "Asset '$assetName' does not publish a SHA-256 digest."
        throw [System.Security.SecurityException]::new($message)
    }

    $digest = ([string]$digestProperty.Value).Trim().ToLowerInvariant() -replace '^sha256:', ''

    if ($digest -notmatch '^[0-9a-f]{64}$') {
        $message = "Asset '$assetName' publishes an invalid SHA-256 digest."
        throw [System.Security.SecurityException]::new($message)
    }

    return [pscustomobject]@{
        AssetName = $assetName
        DownloadUrl = [string]$asset.browser_download_url
        Headers = $headers
        Sha256 = $digest
        Version = $versionMatch.Value
    }
}

<#
.SYNOPSIS
    Downloads a resolved release asset and verifies its SHA-256 digest.
#>
function Receive-VerifiedGitHubAsset {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Asset,

        [Parameter(Mandatory = $true)]
        [string]$ArchiveDirectory
    )

    # Download into the archive directory; progress rendering slows Windows PowerShell downloads a lot.
    New-Item -ItemType Directory -Path $ArchiveDirectory -Force | Out-Null
    $archivePath = Join-Path -Path $ArchiveDirectory -ChildPath $Asset.AssetName
    $downloadParameters = @{
        Headers = $Asset.Headers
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
    Returns the tar that extracts .tar.xz archives on this host, or fails with the missing prerequisite.
#>
function Get-TarCommand {
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ApplicationInfo])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Windows', 'Linux', 'MacOs')]
        [string]$HostOperatingSystem
    )

    # Every host extracts with the tar on PATH (Windows 10 and later and macOS ship bsdtar).
    $tarCommand = Get-Command -Name tar -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $tarCommand) {
        throw 'Cannot extract curl because tar is not available on PATH.'
    }

    # GNU tar on Linux reads .tar.xz only through the separate xz program, so require it before anything changes.
    $isXzMissing = -not (Get-Command -Name xz -CommandType Application -ErrorAction SilentlyContinue)

    if ($HostOperatingSystem -eq 'Linux' -and $isXzMissing) {
        throw 'Cannot extract curl because xz is not available on PATH. Install it (for example the xz-utils package).'
    }

    return $tarCommand
}

<#
.SYNOPSIS
    Checks the archive entries and extracts the archive with tar.
#>
function Expand-CurlArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ApplicationInfo]$TarCommand,

        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath
    )

    # List the entries first and reject absolute paths and parent traversal, so nothing lands outside the folder.
    $entryNames = @(& $TarCommand.Source -tf $ArchivePath)
    $listExitCode = $LASTEXITCODE

    if ($listExitCode -ne 0) {
        throw "tar failed to list '$ArchivePath' (exit code: $listExitCode)."
    }

    foreach ($entryName in $entryNames) {
        $isAbsoluteEntry = $entryName -match '^([\\/]|[A-Za-z]:)'
        $isTraversalEntry = $entryName -match '(^|[\\/])\.\.([\\/]|$)'

        if ($isAbsoluteEntry -or $isTraversalEntry) {
            $message = "The archive '$ArchivePath' contains an unsafe entry '$entryName'."
            throw [System.IO.InvalidDataException]::new($message)
        }
    }

    # Extract the checked archive into the destination.
    New-Item -ItemType Directory -Path $DestinationPath -Force | Out-Null
    & $TarCommand.Source -xf $ArchivePath -C $DestinationPath
    $extractExitCode = $LASTEXITCODE

    if ($extractExitCode -ne 0) {
        throw "tar failed to extract '$ArchivePath' (exit code: $extractExitCode)."
    }
}

<#
.SYNOPSIS
    Removes the destination directory after checking that it is not a file-system root.
#>
function Remove-DestinationDirectory {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    # Nothing to clean on a first deployment.
    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    # Refuse to remove a drive or file-system root, which a wrong argument could otherwise wipe.
    # The root is read from the untrimmed path because trimming '/' leaves an empty string on Linux and macOS.
    $resolvedPath = [System.IO.Path]::GetFullPath($Path)
    $rootPath = [string][System.IO.Path]::GetPathRoot($resolvedPath)
    $fullPath = $resolvedPath.TrimEnd('\', '/')
    $isRootPath = [string]::IsNullOrEmpty($fullPath) -or $fullPath -eq $rootPath.TrimEnd('\', '/')

    if ($isRootPath) {
        throw "Refusing to clean '$Path' because it is a file-system root."
    }

    # Remove the checked folder so the new release does not mix with files of an older one.
    if (-not $PSCmdlet.ShouldProcess($fullPath, 'Remove the previous curl files')) {
        return
    }

    Write-Information -MessageData "Clean installation requested. Removing existing destination directory: '$fullPath'" -InformationAction Continue
    Remove-Item -LiteralPath $fullPath -Recurse -Force
}

# Check the extraction prerequisites first, so a host that cannot extract leaves the previous curl untouched.
$hostOperatingSystem = Get-HostOperatingSystem
$tarCommand = Get-TarCommand -HostOperatingSystem $hostOperatingSystem

# Clear the previous curl files when asked, so the folder holds exactly one release.
if ($Clean) {
    Remove-DestinationDirectory -Path $DestinationDirectory
}

# Resolve the asset of the target operating system and its published digest.
$asset = Resolve-VerifiedGitHubAsset -Repository $curlRepository -AssetNameTemplate $assetNameTemplates[$OperatingSystem]
Write-Information -MessageData "Resolved curl release: $($asset.Version) ($($asset.AssetName))" -InformationAction Continue

# Download the archive and verify it before anything is extracted.
$archivePath = Receive-VerifiedGitHubAsset -Asset $asset -ArchiveDirectory $ArchiveDirectory

# Extract the verified archive; it has no top-level folder, so curl lands in the destination root.
Write-Information -MessageData "Extracting curl archive '$archivePath' into: '$DestinationDirectory'" -InformationAction Continue
Expand-CurlArchive -TarCommand $tarCommand -ArchivePath $archivePath -DestinationPath $DestinationDirectory

# Fail when the executable is missing, so a changed archive layout cannot ship an empty folder.
$executableName = 'curl'

if ($OperatingSystem -eq 'Windows') {
    $executableName = 'curl.exe'
}

$executablePath = Join-Path -Path $DestinationDirectory -ChildPath $executableName

if (-not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
    $message = "The curl archive did not contain the expected executable '$executableName'."
    throw [System.IO.InvalidDataException]::new($message)
}

# Run a smoke check only when the host can run the target build.
if ($hostOperatingSystem -eq $OperatingSystem) {
    $versionOutput = @(& $executablePath --version)
    $versionExitCode = $LASTEXITCODE

    if ($versionExitCode -ne 0) {
        throw "The extracted curl failed 'curl --version' (exit code: $versionExitCode)."
    }

    Write-Information -MessageData "Smoke check: $($versionOutput[0])" -InformationAction Continue
}

Write-Information -MessageData "curl deployed successfully." -InformationAction Continue
Write-Information -MessageData "Version:      $($asset.Version)" -InformationAction Continue
Write-Information -MessageData "Destination:  $DestinationDirectory" -InformationAction Continue
Write-Information -MessageData "Archive:      $archivePath" -InformationAction Continue

# Return a summary object so the caller or a test can inspect the result without parsing host output.
return [pscustomobject]@{
    ArchivePath = $archivePath
    AssetName = $asset.AssetName
    ExecutablePath = $executablePath
    Version = $asset.Version
}
