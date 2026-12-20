<#
.SYNOPSIS
    Downloads Microsoft's vsdbg debugger into the sandbox, the way the C# Dev Tools extension would on first start.

.DESCRIPTION
    Inside VS Code the C# Dev Tools extension debugs with Microsoft's 'vsdbg'. On first activation it looks up the
    download address in the 'package.json' of the 'dotnet/vscode-csharp' repository, downloads the zip from
    Microsoft, extracts it into '~/.vscode-csharp-dev-tools/debuggers/vscode', and copies 'vsdbg-ui' to 'clrdbg'.
    That download cannot work in an air-gapped environment.

    This script does the same steps while the sandbox is built, on the machine of the person who builds it, and
    writes into the sandbox's home mirror 'data/home/.vscode-csharp-dev-tools/debuggers/vscode'. start-vscode links
    the profile folder to that mirror, so the extension finds a complete install and never goes online.

    The debugger is Microsoft's software under the license of the .NET Core Debugger Components. It may be used with
    VS Code on your own machines, and it may not be shared or offered to others, so a built sandbox that holds it
    must not be passed on. remove-debugger.cmd / remove-debugger.sh in the sandbox root delete it again, and
    Publish-G4Sandbox.ps1 -SkipDebugger never downloads it.

.PARAMETER OperatingSystem
    Target operating system of the sandbox: Windows or Linux. VS Code portable is not part of the macOS sandbox.

.PARAMETER ArchiveDirectory
    Directory that receives the downloaded zip.

.PARAMETER VsCodeDataDirectory
    The 'data' folder of the portable VS Code (normally '<sandbox>/bot-utilities/vs-code/data').

.EXAMPLE
    .\Get-VsDbg.ps1 -OperatingSystem Windows -ArchiveDirectory C:\work -VsCodeDataDirectory C:\stage\bot-utilities\vs-code\data

.OUTPUTS
    PSCustomObject with DownloadUrl, Sha256, ArchivePath, and InstallPath.

.NOTES
    Compatible with Windows PowerShell 5.1 and PowerShell 7 on Windows and Linux. Writes only inside the archive
    directory and the VS Code data directory. Microsoft publishes no checksum for the zip, so the script restricts the
    download to HTTPS on Microsoft's download host, checks the archive entries, and logs the SHA-256 it received. A
    Linux debugger extracted on a Windows host loses its executable bits; the script marks the files executable with
    chmod when the host provides it and warns otherwise.
#>
#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Windows', 'Linux')]
    [string]$OperatingSystem,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ArchiveDirectory,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$VsCodeDataDirectory
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Where the extension finds the download address, and the only host a download address may point at.
$packageConfigurationUri = 'https://raw.githubusercontent.com/dotnet/vscode-csharp/main/package.json'
$allowedDownloadHost = 'download.visualstudio.microsoft.com'

# The platform names of the vscode-csharp package for each target.
$platformSelections = @{
    'Linux' = [pscustomobject]@{ Architecture = 'x86_64'; Platform = 'linux' }
    'Windows' = [pscustomobject]@{ Architecture = 'x86_64'; Platform = 'win32' }
}

# The folder the extension fills with the debugger, relative to the VS Code data folder.
$installSegments = @('home', '.vscode-csharp-dev-tools', 'debuggers', 'vscode')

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
    Picks the debugger entry for a platform from the runtime dependencies of the vscode-csharp package.
#>
function Select-DebuggerEntry {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$RuntimeDependency,

        [Parameter(Mandatory = $true)]
        [string]$Platform,

        [Parameter(Mandatory = $true)]
        [string]$Architecture
    )

    # Keep the debugger entries that list the platform and the architecture, and prefer the most specific one (the
    # shortest architecture list), which is the choice the extension makes.
    $candidates = @($RuntimeDependency | Where-Object {
        $hasId = $_.PSObject.Properties['id'] -and $_.id -eq 'Debugger'
        $hasPlatform = $_.PSObject.Properties['platforms'] -and @($_.platforms) -contains $Platform
        $hasArchitecture = $_.PSObject.Properties['architectures'] -and @($_.architectures) -contains $Architecture
        $hasUrl = $_.PSObject.Properties['url'] -and $_.url
        $hasId -and $hasPlatform -and $hasArchitecture -and $hasUrl
    })

    if ($candidates.Count -eq 0) {
        throw "No debugger download was found for $Platform $Architecture in the vscode-csharp package."
    }

    return $candidates | Sort-Object -Property { @($_.architectures).Count } | Select-Object -First 1
}

<#
.SYNOPSIS
    Fails when a download address is not HTTPS on Microsoft's download host.
#>
function Assert-MicrosoftDownloadUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,

        [Parameter(Mandatory = $true)]
        [string]$AllowedHost
    )

    # The address comes from a file on the internet, so it must name the expected host before anything is fetched.
    $address = $null
    $isValidAddress = [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$address)

    if (-not $isValidAddress -or $address.Scheme -ne 'https' -or $address.Host -ne $AllowedHost) {
        $message = "Refusing to download the debugger from '$Url': it is not an https address on $AllowedHost."
        throw [System.Security.SecurityException]::new($message)
    }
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
function Expand-DebuggerArchive {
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

# Read the download address of the debugger for the target platform from the vscode-csharp package.
$selection = $platformSelections[$OperatingSystem]
$requestHeaders = @{ 'User-Agent' = 'g4-sandbox-builder' }
$configuration = Invoke-RestMethod -Uri $packageConfigurationUri -Headers $requestHeaders -UseBasicParsing
$runtimeDependencies = @()

if ($configuration.PSObject.Properties['runtimeDependencies']) {
    $runtimeDependencies = @($configuration.runtimeDependencies)
}

$entry = Select-DebuggerEntry -RuntimeDependency $runtimeDependencies -Platform $selection.Platform -Architecture $selection.Architecture
$downloadUrl = [string]$entry.url
Assert-MicrosoftDownloadUrl -Url $downloadUrl -AllowedHost $allowedDownloadHost
Write-Information -MessageData "vsdbg download for $($selection.Platform) $($selection.Architecture): $downloadUrl" -InformationAction Continue

# Download the zip into the archive directory; progress rendering slows Windows PowerShell downloads a lot.
New-Item -ItemType Directory -Path $ArchiveDirectory -Force | Out-Null
$archivePath = Join-Path -Path $ArchiveDirectory -ChildPath 'vsdbg.zip'
$previousProgressPreference = $ProgressPreference

try {
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $downloadUrl -Headers $requestHeaders -OutFile $archivePath -UseBasicParsing
}
finally {
    $ProgressPreference = $previousProgressPreference
}

# Microsoft publishes no checksum, so record what was received; the log lets a later audit compare builds.
$sha256 = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Information -MessageData "Received vsdbg zip, SHA-256 $sha256" -InformationAction Continue

# Replace the folder, which is what the extension does before it extracts a download.
$installPath = $VsCodeDataDirectory

foreach ($segment in $installSegments) {
    $installPath = Join-Path -Path $installPath -ChildPath $segment
}

Assert-PathWithinRoot -Path $installPath -RootPath $VsCodeDataDirectory

if (Test-Path -LiteralPath $installPath) {
    Remove-Item -LiteralPath $installPath -Recurse -Force
}

try {
    Write-Information -MessageData "Extracting the debugger into: '$installPath'" -InformationAction Continue
    Expand-DebuggerArchive -ArchivePath $archivePath -DestinationPath $installPath

    # The extension treats the install as complete when 'clrdbg' and 'vsdbg-ui' exist, and it starts 'clrdbg', which
    # is a copy of 'vsdbg-ui'. Fail when the archive layout changed, so the sandbox never ships a half install.
    $executableSuffix = ''

    if ($OperatingSystem -eq 'Windows') {
        $executableSuffix = '.exe'
    }

    $userInterfacePath = Join-Path -Path $installPath -ChildPath "vsdbg-ui$executableSuffix"
    $launcherPath = Join-Path -Path $installPath -ChildPath "clrdbg$executableSuffix"

    if (-not (Test-Path -LiteralPath $userInterfacePath -PathType Leaf)) {
        $message = "The debugger archive did not contain 'vsdbg-ui$executableSuffix'."
        throw [System.IO.InvalidDataException]::new($message)
    }

    Copy-Item -LiteralPath $userInterfacePath -Destination $launcherPath -Force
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
        foreach ($programName in @('vsdbg', 'vsdbg-ui', 'clrdbg')) {
            $programPath = Join-Path -Path $installPath -ChildPath $programName

            if (Test-Path -LiteralPath $programPath -PathType Leaf) {
                & $chmodCommand.Source '+x' $programPath

                if ($LASTEXITCODE -ne 0) {
                    throw "chmod failed for '$programPath' (exit code: $LASTEXITCODE)."
                }
            }
        }
    }
}
elseif ($isCrossHostLinuxTarget) {
    Write-Warning 'The Linux debugger was extracted on a Windows host, so its files are not marked executable. Build the Linux sandbox on a Linux host, or run chmod +x on vsdbg, vsdbg-ui and clrdbg before first use.'
}

Write-Information -MessageData 'vsdbg downloaded from Microsoft for use on this machine. Do not pass the sandbox on with it; see README.' -InformationAction Continue
Write-Information -MessageData "Destination:  $installPath" -InformationAction Continue

# Return a summary object so the caller or a test can inspect the result without parsing host output.
return [pscustomobject]@{
    ArchivePath = $archivePath
    DownloadUrl = $downloadUrl
    InstallPath = $installPath
    Sha256 = $sha256
}
