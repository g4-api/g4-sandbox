<#
.SYNOPSIS
    Downloads the latest stable Android SDK platform-tools and build-tools for an operating system, verifies their
    SHA-1 checksums, and extracts them into an Android SDK root folder.

.DESCRIPTION
    Standalone deployment script called by Publish-G4Sandbox.ps1. The G4 Android recorder and the Appium
    UiAutomator2 driver need the Android SDK: adb from platform-tools to reach devices and emulators, and apksigner
    and aapt2 from build-tools to install and check the driver's server packages.

    The script reads Google's SDK repository manifest, the same source that sdkmanager reads, so no version is pinned
    and no Java runtime is needed. The Android SDK has no LTS line, so the newest stable release is used: the stable
    channel only, and never a release candidate or preview. The result is the standard SDK layout:

        <DestinationDirectory>\platform-tools
        <DestinationDirectory>\build-tools\<version>

    The emulator and system images are not part of the download.

.PARAMETER OperatingSystem
    The target operating system of the sandbox: Windows, Linux or MacOs. It selects the archive of each package.

.PARAMETER ArchiveDirectory
    The folder that receives the repository manifest and the downloaded archives. It is created when missing.

.PARAMETER DestinationDirectory
    The Android SDK root folder, for example '<sandbox>\runtime\android'. It is created when missing.

.PARAMETER Clean
    Removes the destination folder before the packages are extracted, so no earlier package version remains.

.EXAMPLE
    .\Get-AndroidSdk.ps1 -OperatingSystem Windows -ArchiveDirectory 'C:\work' -DestinationDirectory 'C:\stage\android' -Clean

    Installs the latest stable platform-tools and build-tools for Windows into 'C:\stage\android'.

.INPUTS
    None.

.OUTPUTS
    System.Management.Automation.PSCustomObject. The SDK root and the installed platform-tools and build-tools
    versions.

.NOTES
    Side effects: downloads into the archive folder and writes only inside the destination folder. A failed download,
    a checksum mismatch or a missing package throws, so the caller decides whether the sandbox can ship without the
    SDK.

    Compatibility: Windows PowerShell 5.1 and PowerShell 7 on Windows, Linux and macOS.
#>
#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Linux', 'MacOs', 'Windows')]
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

# Hide the download progress bar for this script only; in Windows PowerShell 5.1 it slows Invoke-WebRequest down
# many times over.
$ProgressPreference = 'SilentlyContinue'

# Google's SDK repository: the manifest lists every package revision with its channel and per-platform archives, and
# the archive URLs in it are relative to the same folder.
$repositoryBaseUrl = 'https://dl.google.com/android/repository/'
$repositoryManifestName = 'repository2-3.xml'

# The channel of stable releases; the other channels carry beta, dev and canary builds.
$stableChannelName = 'channel-0'

# A User-Agent header reduces the likelihood of being blocked by upstream servers; the requests are unauthenticated.
$requestHeaders = @{
    'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
}

function Get-StablePackage {
    [CmdletBinding()]
    [OutputType([System.Xml.XmlElement])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Xml.XmlDocument]$Manifest,

        [Parameter(Mandatory = $true)]
        [string]$PathPrefix,

        [Parameter(Mandatory = $true)]
        [string]$HostName
    )

    # Collect the packages of the requested kind; matching on the local name keeps the lookup independent of the
    # manifest's namespace prefixes.
    $packages = @($Manifest.SelectNodes("//*[local-name()='remotePackage']") | Where-Object {
        $_.GetAttribute('path') -eq $PathPrefix -or $_.GetAttribute('path').StartsWith("$($PathPrefix);")
    })
    $candidates = New-Object -TypeName System.Collections.Generic.List[object]

    foreach ($package in $packages) {
        # Keep stable releases only: the stable channel also lists release candidates ('build-tools;37.0.0-rc2'),
        # which carry a 'preview' revision part and a '-' in the version part of their path.
        $channelNode = $package.SelectSingleNode("*[local-name()='channelRef']")
        $isStableChannel = $null -ne $channelNode -and $channelNode.GetAttribute('ref') -eq $stableChannelName
        $isPreview = $null -ne $package.SelectSingleNode("*[local-name()='revision']/*[local-name()='preview']")
        $pathParts = $package.GetAttribute('path').Split(';')
        $isReleaseCandidate = $pathParts.Count -gt 1 -and $pathParts[1].Contains('-')

        if (-not $isStableChannel -or $isPreview -or $isReleaseCandidate) {
            continue
        }

        # Keep only packages that ship an archive for the target platform.
        $archive = $package.SelectSingleNode("*[local-name()='archives']/*[local-name()='archive'][*[local-name()='host-os']='$($HostName)']")

        if ($null -eq $archive) {
            continue
        }

        # Read the revision as a version, so 37.0.10 sorts after 37.0.9; a missing minor or micro part counts as 0.
        $revisionNode = $package.SelectSingleNode("*[local-name()='revision']")
        $revisionParts = @('major', 'minor', 'micro' | ForEach-Object {
            $partNode = $revisionNode.SelectSingleNode("*[local-name()='$($_)']")
            if ($null -eq $partNode) { '0' } else { $partNode.InnerText }
        })
        $candidates.Add([pscustomobject]@{
            Package = $package
            Version = [version]($revisionParts -join '.')
        })
    }

    # Fail when the manifest offers no stable build for this platform, because the SDK would ship incomplete.
    if ($candidates.Count -eq 0) {
        $message = "Google's SDK repository lists no stable '$($PathPrefix)' package for '$($HostName)'."
        throw [System.InvalidOperationException]::new($message)
    }

    # Return the newest stable revision.
    return ($candidates | Sort-Object -Property Version -Descending | Select-Object -First 1).Package
}

function Save-PackageArchive {
    # Google's repository manifest publishes only SHA-1 checksums for its archives, so SHA-1 is the one verification
    # this external contract allows; the archives are also served over HTTPS.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingBrokenHashAlgorithms', '', Justification = 'Google publishes only SHA-1 checksums for SDK archives.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Xml.XmlElement]$Package,

        [Parameter(Mandatory = $true)]
        [string]$HostName,

        [Parameter(Mandatory = $true)]
        [string]$DirectoryPath
    )

    # Read the platform archive's relative URL and its published SHA-1 checksum, the only checksum Google provides.
    $archive = $Package.SelectSingleNode("*[local-name()='archives']/*[local-name()='archive'][*[local-name()='host-os']='$($HostName)']")
    $complete = $archive.SelectSingleNode("*[local-name()='complete']")
    $archiveName = $complete.SelectSingleNode("*[local-name()='url']").InnerText
    $expectedChecksum = $complete.SelectSingleNode("*[local-name()='checksum']").InnerText
    # Accept a bare file name only, so a manifest entry can never write outside the archive folder.
    if ([System.IO.Path]::GetFileName($archiveName) -ne $archiveName) {
        $message = "The repository manifest names the archive '$($archiveName)', which is not a plain file name."
        throw [System.IO.InvalidDataException]::new($message)
    }

    $archiveUrl = "$($repositoryBaseUrl)$($archiveName)"
    $archivePath = Join-Path -Path $DirectoryPath -ChildPath $archiveName

    # Download the archive into the archive folder.
    Write-Information -MessageData "Downloading '$($archiveUrl)' to '$($archivePath)'" -InformationAction Continue
    Invoke-WebRequest -Uri $archiveUrl -Method Get -OutFile $archivePath -Headers $requestHeaders -UseBasicParsing

    # Verify the archive before it is extracted, and remove a mismatching download so no unverified tool reaches the
    # sandbox.
    $actualChecksum = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA1).Hash

    if ($actualChecksum -ne $expectedChecksum) {
        Remove-Item -LiteralPath $archivePath -Force
        $message = "The archive '$($archiveName)' failed SHA-1 verification (expected $($expectedChecksum), found $($actualChecksum))."
        throw [System.IO.InvalidDataException]::new($message)
    }

    Write-Information -MessageData "Verified the SHA-1 checksum of '$($archiveName)'." -InformationAction Continue

    return $archivePath
}

function Install-PackageArchive {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$WorkDirectory,

        [Parameter(Mandatory = $true)]
        [string]$TargetPath
    )

    # Extract into a private empty folder first; each SDK archive holds one top-level folder whose name differs from
    # its SDK location (build-tools archives unpack into 'android-<api>', for example).
    $extractPath = Join-Path -Path $WorkDirectory -ChildPath ('android-sdk-extract-{0}' -f [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $extractPath -Force | Out-Null

    try {
        # Use the .NET zip reader, which keeps the executable bits of the Linux and macOS tools under PowerShell 7,
        # where Expand-Archive drops them.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ArchivePath, $extractPath)

        $topFolders = @(Get-ChildItem -LiteralPath $extractPath -Directory)

        if ($topFolders.Count -ne 1) {
            $message = "The archive '$($ArchivePath)' holds $($topFolders.Count) top-level folders instead of one."
            throw [System.IO.InvalidDataException]::new($message)
        }

        # Replace an earlier copy of the same package, then move the extracted folder to its SDK location.
        if (Test-Path -LiteralPath $TargetPath) {
            Remove-Item -LiteralPath $TargetPath -Recurse -Force
        }

        New-Item -ItemType Directory -Path (Split-Path -Path $TargetPath -Parent) -Force | Out-Null
        Move-Item -LiteralPath $topFolders[0].FullName -Destination $TargetPath
    }
    finally {
        # Remove the private extraction folder, which belongs only to this call.
        if (Test-Path -LiteralPath $extractPath) {
            Remove-Item -LiteralPath $extractPath -Recurse -Force
        }
    }
}

# Resolve the folders once and refuse a drive or file-system root, because -Clean removes the destination folder.
$archiveRoot = [System.IO.Path]::GetFullPath($ArchiveDirectory)
$sdkRoot = [System.IO.Path]::GetFullPath($DestinationDirectory).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)

if ([string]::IsNullOrEmpty($sdkRoot) -or [string]::IsNullOrEmpty((Split-Path -Path $sdkRoot -Parent))) {
    $message = "The destination '$($DestinationDirectory)' is a root folder; the Android SDK needs its own folder."
    throw [System.ArgumentException]::new($message, 'DestinationDirectory')
}

# Remove the earlier SDK when a clean installation is requested.
if ($Clean -and (Test-Path -LiteralPath $sdkRoot)) {
    Write-Information -MessageData "Clean installation requested. Removing existing destination directory: '$($sdkRoot)'" -InformationAction Continue
    Remove-Item -LiteralPath $sdkRoot -Recurse -Force
}

New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
New-Item -ItemType Directory -Path $sdkRoot -Force | Out-Null

# Map the operating system to the manifest's host names.
$hostName = switch ($OperatingSystem) {
    'Linux' { 'linux' }
    'MacOs' { 'macosx' }
    default { 'windows' }
}

# Download and load the repository manifest; XmlDocument.Load honors the encoding the file declares.
$manifestUrl = "$($repositoryBaseUrl)$($repositoryManifestName)"
$manifestPath = Join-Path -Path $archiveRoot -ChildPath $repositoryManifestName
Write-Information -MessageData "Retrieving the Android SDK repository manifest: $($manifestUrl)" -InformationAction Continue
Invoke-WebRequest -Uri $manifestUrl -Method Get -OutFile $manifestPath -Headers $requestHeaders -UseBasicParsing

$manifest = New-Object -TypeName System.Xml.XmlDocument
$manifest.Load($manifestPath)

# Resolve the newest stable platform-tools and build-tools for the target platform.
$platformToolsPackage = Get-StablePackage -Manifest $manifest -PathPrefix 'platform-tools' -HostName $hostName
$buildToolsPackage = Get-StablePackage -Manifest $manifest -PathPrefix 'build-tools' -HostName $hostName
$buildToolsVersion = $buildToolsPackage.GetAttribute('path').Split(';')[1]
$platformToolsRevision = $platformToolsPackage.SelectSingleNode("*[local-name()='revision']")
$platformToolsVersion = @('major', 'minor', 'micro' | ForEach-Object { $platformToolsRevision.SelectSingleNode("*[local-name()='$($_)']").InnerText }) -join '.'

Write-Information -MessageData "Resolved the latest stable Android SDK packages: platform-tools $($platformToolsVersion), build-tools $($buildToolsVersion)" -InformationAction Continue

# Download, verify and install each package into the standard SDK layout.
$platformToolsArchive = Save-PackageArchive -Package $platformToolsPackage -HostName $hostName -DirectoryPath $archiveRoot
Install-PackageArchive -ArchivePath $platformToolsArchive -WorkDirectory $archiveRoot -TargetPath (Join-Path -Path $sdkRoot -ChildPath 'platform-tools')

$buildToolsArchive = Save-PackageArchive -Package $buildToolsPackage -HostName $hostName -DirectoryPath $archiveRoot
$buildToolsPath = [System.IO.Path]::Combine($sdkRoot, 'build-tools', $buildToolsVersion)
Install-PackageArchive -ArchivePath $buildToolsArchive -WorkDirectory $archiveRoot -TargetPath $buildToolsPath

Write-Information -MessageData "Android SDK installation completed. Destination directory: '$($sdkRoot)'" -InformationAction Continue

# Return what was installed, so the caller can log or check it.
return [pscustomobject]@{
    Path = $sdkRoot
    PlatformToolsVersion = $platformToolsVersion
    BuildToolsVersion = $buildToolsVersion
}
