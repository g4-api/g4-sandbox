<#
.SYNOPSIS
    Downloads the latest LTS OpenJDK (Eclipse Temurin) binaries for a specific operating system, verifies their
    SHA-256 checksum, and extracts them into a destination directory.

.DESCRIPTION
    Standalone deployment script extracted from Publish-G4Sandbox.ps1.

.COMPATIBILITY
    - PowerShell 5.x (Windows)
    - PowerShell Core (Windows, Linux, macOS)
#>
param(
    # Operating system selector used when resolving the Temurin asset.
    # Valid values map to the Adoptium API 'os' values (windows, linux, mac).
    [ValidateSet("Linux", "MacOs", "Windows")]
    [string]$OperatingSystem,

    # Directory used to store the downloaded archive file.
    [string]$ArchiveDirectory,

    # Destination directory where the archive will be extracted.
    [string]$DestinationDirectory,

    # When specified, removes the destination directory before extraction.
    # This guarantees a clean, deterministic installation state.
    [Switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Clean the destination directory if explicitly requested.
#
# Behavior:
#   - Removes the directory and all its contents
#   - Only executed when -Clean is specified
if ($Clean -and (Test-Path -Path $DestinationDirectory)) {

    Write-Host "Clean installation requested. Removing existing destination directory: '$($DestinationDirectory)'" -ForegroundColor DarkGray

    $ProgressPreference = 'SilentlyContinue'
    Remove-Item `
        -Path    $DestinationDirectory `
        -Recurse `
        -Force
    $ProgressPreference = 'Continue'
}

# Adoptium (Eclipse Temurin) API used to resolve the latest LTS feature release and its binaries.
#
# Notes:
#   - jdk.java.net only offers the newest GA feature release, which is usually not an LTS release; Temurin builds
#     every LTS line, and the API names the most recent one ('most_recent_lts'), so no version is pinned
$adoptiumApiUrl = 'https://api.adoptium.net/v3'

# Define HTTP headers.
#
# Notes:
#   - A User-Agent header reduces the likelihood of being blocked by upstream servers
#   - This is an unauthenticated request
$headers = @{
    'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
}

# Map the operating system selector to the Adoptium API's 'os' values.
$os = [string]::Empty
switch ($OperatingSystem.ToLower()) {
    "macos" { $os = "mac" }
    "linux" { $os = "linux" }
    default { $os = "windows" }
}

# Ensure the archive directory exists.
# `-Force` creates the directory if it does not exist.
New-Item -Path $ArchiveDirectory -ItemType Directory -Force | Out-Null

# Resolve the most recent LTS feature release (for example 25), so the sandbox always ships the newest LTS line and
# never a non-LTS feature release.
$availableReleasesUrl = "$($adoptiumApiUrl)/info/available_releases"
Write-Host "Retrieving the available OpenJDK releases: $($availableReleasesUrl)" -ForegroundColor DarkGray

$availableReleases = Invoke-RestMethod -Uri $availableReleasesUrl -Method Get -Headers $headers -UseBasicParsing
$ltsFeatureRelease = $availableReleases.most_recent_lts

if (-not $ltsFeatureRelease) {
    throw "The Adoptium API at '$($availableReleasesUrl)' did not name a most recent LTS release."
}

# Resolve the latest GA Temurin JDK build of that LTS line for this platform; the API returns the archive link and
# its SHA-256 checksum.
$assetsUrl = "$($adoptiumApiUrl)/assets/latest/$($ltsFeatureRelease)/hotspot?architecture=x64&image_type=jdk&os=$($os)&vendor=eclipse"
Write-Host "Retrieving the latest OpenJDK $($ltsFeatureRelease) LTS build: $($assetsUrl)" -ForegroundColor DarkGray

$assets = @(Invoke-RestMethod -Uri $assetsUrl -Method Get -Headers $headers -UseBasicParsing)

if ($assets.Count -eq 0 -or -not $assets[0].binary.package.link) {
    throw "No Temurin JDK $($ltsFeatureRelease) build for '$($os)' x64 was found at '$($assetsUrl)'."
}

$package = $assets[0].binary.package
$downloadUrl = [string]$package.link
$expectedChecksum = [string]$package.checksum

Write-Host "Resolved OpenJDK $($ltsFeatureRelease) LTS release $($assets[0].release_name): $($downloadUrl)" -ForegroundColor Cyan

# Download the resolved archive into the archive directory.
#
# Notes:
#   - The file name is derived from the URL
#   - A fallback file name is used if URL parsing does not produce a file name
$fileName = [string]$package.name
if ([string]::IsNullOrWhiteSpace($fileName)) {
    $fileName = "download-$([Guid]::NewGuid().ToString('N')).bin"
}

$outFile = Join-Path -Path $ArchiveDirectory -ChildPath $fileName

Write-Host "Downloading OpenJDK archive to: '$($outFile)'" -ForegroundColor DarkGray

try {
    Invoke-WebRequest `
        -Uri     $downloadUrl `
        -Method  Get `
        -OutFile $outFile `
        -Headers $headers `
        -UseBasicParsing
}
catch {
    Write-Warning "Download failed for: $($downloadUrl)"
    Write-Warning $_.Exception.Message
    return
}

Write-Host "Archive saved in: '$($ArchiveDirectory)'" -ForegroundColor DarkGray

# Verify the archive against the publisher's SHA-256 checksum before extracting it, and remove a mismatching
# download so no unverified JDK reaches the sandbox.
if (-not [string]::IsNullOrWhiteSpace($expectedChecksum)) {
    $actualChecksum = (Get-FileHash -LiteralPath $outFile -Algorithm SHA256).Hash

    if ($actualChecksum -ne $expectedChecksum) {
        Remove-Item -LiteralPath $outFile -Force
        $message = "The OpenJDK archive '$($fileName)' failed SHA-256 verification (expected $($expectedChecksum), found $($actualChecksum))."
        throw $message
    }

    Write-Host "Verified the OpenJDK archive SHA-256 checksum." -ForegroundColor DarkGray
}
else {
    Write-Warning "The Adoptium API returned no checksum for '$($fileName)'; the archive is not verified."
}

# Extract the archive into the destination directory.
#
# -Force ensures existing files are overwritten if present.
Write-Host "Extracting archive '$($outFile)' into destination directory: '$($DestinationDirectory)'" -ForegroundColor Cyan

$outFileLower = $outFile.ToLowerInvariant()

if ($outFileLower.EndsWith(".zip")) {

    # -Force ensures existing files are overwritten if present.
    Expand-Archive `
        -Path            $outFile `
        -DestinationPath $DestinationDirectory `
        -Force
}
elseif ($outFileLower.EndsWith(".tar.gz") -or $outFileLower.EndsWith(".tgz") -or $outFileLower.EndsWith(".tar.xz")) {

    # Use tar for tar-based archives.
    #
    # Notes:
    #   - tar is available by default on most Linux/macOS distributions
    #   - On Windows PowerShell 5, tar may be available on newer Windows builds;
    #     if not, users should install a tar-capable tool or use the Windows zip variant.
    $tar = Get-Command tar -ErrorAction SilentlyContinue
    if (-not $tar) {
        Write-Warning "Cannot extract tar archive because 'tar' was not found on PATH. Archive: '$($outFile)'"
        return
    }

    # -x: extract, -f: file, -C: destination directory
    New-Item `
        -Path $DestinationDirectory `
        -ItemType Directory `
        -Force `
    | Out-Null
    
    & tar -xf $outFile -C $DestinationDirectory
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "tar extraction failed for: '$($outFile)' (exit code: $($LASTEXITCODE))"
        return
    }
}
else {
    Write-Warning "Unsupported archive format for: '$($outFile)'."
    return
}

# Flatten the extracted folder structure.
#
# Notes:
#   - Many JDK archives extract into a single top-level directory
#   - This function moves all contents up one level to place the JDK files
#     directly under the destination directory
$jdkDirectory = Get-ChildItem -Path $DestinationDirectory -Directory |
Sort-Object Name |
Select-Object -First 1

if (-not $jdkDirectory) {
    Write-Warning "No extracted JDK directory was found in '$($DestinationDirectory)'"
    return
}

Write-Host "Flattening extracted layout by moving contents from '$($jdkDirectory.FullName)' to '$($DestinationDirectory)'"  -ForegroundColor DarkGray

# Move all extracted contents (files + folders) up one level.
Get-ChildItem -Path $jdkDirectory.FullName -Force | Move-Item -Destination $DestinationDirectory -Force

# Remove the now-empty top-level extracted directory.
$ProgressPreference = 'SilentlyContinue'
Remove-Item -Path $jdkDirectory.FullName -Force
$ProgressPreference = 'Continue'

Write-Host "OpenJDK installation completed. Destination directory: '$($DestinationDirectory)'"  -ForegroundColor Cyan

