# ---------------------------------------------------------------------------
# Script: G4 Sandbox Builder
#
# Purpose:
#   Builds a fully portable G4 sandbox environment by downloading,
#   assembling, and staging all required runtimes, browsers, drivers,
#   utilities, and configuration assets.
#
# Description:
#   - Orchestrates the end-to-end sandbox build process
#   - Delegates every deployment block to a standalone, self-contained
#     script under 'scripts-artifacts' (browsers/, runtimes/, ide/,
#     github/, ai-agents/)
#   - Each standalone script owns its own parameters and duplicates any
#     shared helper functions it needs; this script only calls them with
#     the relevant parameters
#   - Produces a deterministic, portable output layout suitable for:
#       * Local execution
#       * CI/CD artifacts
#       * Container mounting
#       * Air-gapped environments
#
# Compatibility:
#   - PowerShell 5.x (Windows)
#   - PowerShell Core (Windows, Linux, macOS)
#
# Assumptions:
#   - Network access to required upstream endpoints is available
#   - Output directory is writable
#   - tar is available on PATH for non-zip extractions when required
# ---------------------------------------------------------------------------
[CmdletBinding()]
param(
    # Root volume/path where the bot will operate.
    #
    # Notes:
    #   - Typically mounted into containers or used as the runtime working directory
    #   - Caller is responsible for ensuring sufficient disk space
    [string]$BotVolume,
    
    # Chrome version to download.
    #
    # Notes:
    #   - Passed through to Chrome artifact resolver
    #   - Can be full version (e.g., 120.0.6099.71) or major prefix (e.g., 120)
    #   - When omitted in downstream calls, latest stable may be used
    [Alias('ChormeVersion')]
    [string]$ChromeVersion,
    
    # .NET major version selector.
    #
    # Notes:
    #   - Default is empty: Get-Dotnet resolves the latest active LTS channel, so the sandbox follows the newest LTS
    #     .NET without a pinned version
    #   - Pass a major version (for example "10") only to build a sandbox for a specific channel
    [string]$DotnetVersion,

    # G4 Hub base URI.
    #
    # Notes:
    #   - Used by bots/services to communicate with the hub
    #   - Should be reachable from the runtime environment
    [string]$HubUri = "http://localhost:9944",
    
    # Target operating system.
    #
    # Notes:
    #   - Drives platform-specific artifact selection across the pipeline
    #   - Must match supported ValidateSet values
    [ValidateSet("Linux", "MacOs", "Windows")]
    [string]$OperatingSystem = "Windows",
    
    # Output directory for the assembled sandbox/package.
    #
    # Notes:
    #   - Relative paths are resolved from the current working directory
    #   - Will typically contain the final staged G4 bundle
    #
    # The build staging root is derived from this directory (see below), so a
    # platform-appropriate default avoids placing the multi-gigabyte stage on a
    # small /tmp or drive root when no explicit output directory is supplied.
    [string]$OutputDirectory = $(if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        'C:\g4-sandbox'
    }
    else {
        '/opt/g4-sandbox'
    }),
    
    # When specified, performs a clean rebuild.
    #
    # Behavior:
    #   - Downstream steps may remove existing directories
    #   - Ensures deterministic build output
    [switch]$Clean,

    # When specified, skips the portable LiteLLM subsystem deployment.
    #
    # Notes:
    #   - The sandbox is published without the 'litellm' box
    #   - start-litellm.cmd / start-litellm.sh remain in the sandbox root but
    #     will report that the subsystem is missing
    [switch]$SkipLiteLLM,

    # When specified, skips the source-control server subsystem deployment.
    #
    # Notes:
    #   - The sandbox is published without the source-control 'box' for the
    #     target OS (gitea on Windows, forgejo on Linux)
    #   - start-gitea.cmd / stop-gitea.cmd (Windows) or start-forgejo.sh /
    #     stop-forgejo.sh (Linux) remain in the sandbox root but will report
    #     that the subsystem is missing
    #   - macOS has no source-control box yet; deployment is always skipped and
    #     downloading the portable runtime (Windows only) is unaffected
    [switch]$SkipScm,

    # When specified, does not download Microsoft's vsdbg debugger for the
    # C# Dev Tools extension.
    #
    # Notes:
    #   - The debugger is Microsoft's software; its license allows use with VS
    #     Code on your own machines but not sharing it, so build with this
    #     switch (or run remove-debugger.cmd / remove-debugger.sh in the sandbox
    #     root) before a sandbox leaves your machines
    #   - Without the debugger the extension downloads it on first start when
    #     internet access is available; without internet, C# debugging is
    #     unavailable and everything else works
    [switch]$SkipDebugger
)

# Enable strict mode for safer scripting.
#
# Notes:
#   - Latest enforces:
#       * No use of uninitialized variables
#       * No referencing non-existent properties
#       * Stricter function semantics
Set-StrictMode -Version Latest

# Fail fast on all non-terminating errors.
#
# Notes:
#   - Converts many recoverable errors into terminating ones
#   - Ensures CI/CD pipelines fail deterministically
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Orchestration
#
# Every deployment block below delegates to a standalone, self-contained
# script under 'scripts-artifacts'. Each script owns its own parameters and
# duplicates any shared helper functions it needs; this script only calls
# them with the relevant parameters.
# ---------------------------------------------------------------------------

# Directory holding the extracted standalone deployment scripts.
$scriptsArtifactsDirectory = Join-Path $PSScriptRoot "scripts-artifacts"

# Resolve an optional GitHub token from the environment so the GitHub-facing
# scripts can access private repositories and raise the unauthenticated rate
# limit. The token is forwarded only when it is actually available.
$githubToken = [System.Environment]::GetEnvironmentVariable('GITHUB_TOKEN', 'Process')
if ([string]::IsNullOrWhiteSpace($githubToken)) {
    $githubToken = [System.Environment]::GetEnvironmentVariable('GH_TOKEN', 'Process')
}

# Splatting table used to forward the optional token to GitHub-facing scripts.
$tokenParameters = @{ }
if (-not [string]::IsNullOrWhiteSpace($githubToken)) {
    $tokenParameters['Token'] = $githubToken
}

# Resolve the user to run Linux subsystem deploys as. Under "curl | sudo bash"
# the whole publish runs as root, but PostgreSQL's initdb and server refuse to
# run as root, so those builds are delegated to the invoking (non-root) user.
function Get-LinuxSubsystemRunAsUser {
    [CmdletBinding()]
    param()

    $candidate = $null

    $sudoUser = [string]$env:SUDO_USER
    if (-not [string]::IsNullOrWhiteSpace($sudoUser)) {
        $candidate = $sudoUser.Trim()
    }

    if ([string]::IsNullOrWhiteSpace($candidate)) {
        $idOutput = (& id -un 2>$null)
        if ($null -ne $idOutput -and -not [string]::IsNullOrWhiteSpace([string]$idOutput)) {
            $candidate = [string]$idOutput.Trim()
        }
    }

    # 'sudo bash' sets SUDO_USER; a genuine root/console login has none, and
    # there is no non-root user to delegate to.
    if ([string]::IsNullOrWhiteSpace($candidate) -or "$candidate".Trim() -eq 'root') {
        return $null
    }

    return [string]$candidate
}

# Staging root: kept on the same volume as the final output so the build cannot
# exhaust a small /tmp or %TEMP% (the classic "No space left on device" failure).
# It is derived from the output directory, not from the repo checkout location,
# and is removed again when publish finishes.
$baseDirectory = [System.IO.Path]::GetFullPath(($OutputDirectory.TrimEnd('\', '/')) + '-bootstrap')

# Base GitHub API URL for all g4-api repositories.
#
# Notes:
#   - TrimEnd ensures no double slash when appending repository names
$baseGithubUrl = "https://api.github.com/repos/g4-api".TrimEnd("/")

# Resolve the latest release tag for the g4-services repository.
#
# Notes:
#   - Returns values like: v1.2.3 or 1.2.3
#   - Used to version the sandbox output folder
#   - May return $null if the GitHub call fails
$sandboxVersion = & (Join-Path $scriptsArtifactsDirectory "github\Resolve-G4ArtifactLatestVersion.ps1") `
    -GitHubRepository "$($baseGithubUrl)/g4-services" `
    @tokenParameters

# Build the versioned sandbox output directory.
#
# Example result:
#   <OutputDirectory>\g4-sandbox-v1.2.3
#
# Notes:
#   - Embeds the resolved version into the folder name
#   - Caller should ensure $sandboxVersion is not null if strict behavior is required
$sandboxDirectory = Join-Path "$($OutputDirectory)" "g4-sandbox-$($sandboxVersion)"

# Source directory (current script location).
#
# Notes:
#   - Used for copying local assets (docker, k8s, cli, etc.)
$sourceDirectory = [System.IO.Path]::Combine($PSScriptRoot)

# Staging and working directories.
#
# Notes:
#   - "a" acts as the final assembled stage
#   - "_work" stores temporary archives during download/extraction
$stageDirectory = Join-Path $baseDirectory "a"
$workDirectory  = Join-Path $baseDirectory "_work"

# Structured stage subdirectories.
#
# Notes:
#   - Browsers: Chrome binaries
#   - Drivers: WebDriver binaries
#   - runtime: dotnet/jdk/nodejs
#   - utilities: supporting tools (VS Code, curl, trackers, etc.)
$browsersDirectory  = Join-Path $stageDirectory "browsers"
$driversDirectory   = Join-Path $stageDirectory "drivers"
$runtimeDirectory   = Join-Path $stageDirectory "runtime"
$utilitiesDirectory = Join-Path $stageDirectory "bot-utilities"

# macOS publishes a reduced sandbox: utilities without a working macOS build (standalone Chrome for Testing and
# ChromeDriver, VS Code portable, MinGit, the LiteLLM and source-control subsystems, Test Wright, Windows-only
# tools) are omitted rather than shipped broken.
$isMacOsTarget = $OperatingSystem -eq 'MacOs'

# Resolve the Chromium recorder package from the same operating-system selection that drives Chrome and .NET.
# Windows retains compatibility with legacy generic x64 releases while preferring the explicit platform suffix.
# macOS takes the Intel build to match the bundled x64 .NET runtime that runs it (Rosetta 2 on Apple Silicon).
$chromiumRecorderAssetPattern = switch ($OperatingSystem.ToLower()) {
    "windows" { "chromium-recorder\..*-(win-)?x64\.zip" }
    "linux"   { "chromium-recorder\..*-linux-x64\.tar\.gz" }
    "macos"   { "chromium-recorder\..*-osx-x64\.tar\.gz" }
    default   { "chromium-recorder\..*-x64\.zip" }
}

# Resolve the Android recorder package the same way: it is a portable .NET host with the recorder APK inside, and
# talks to devices through the adb of the Android SDK platform-tools, which the sandbox ships in 'runtime\android'
# (the launchers point ANDROID_HOME at it through add-runtime, which the recorder reads first).
$androidRecorderAssetPattern = switch ($OperatingSystem.ToLower()) {
    "windows" { "android-recorder\..*-win-x64\.zip" }
    "linux"   { "android-recorder\..*-linux-x64\.tar\.gz" }
    "macos"   { "android-recorder\..*-osx-x64\.tar\.gz" }
    default   { "android-recorder\..*-x64\.zip" }
}

# Resolve the Swing driver, inspector and recorder packages the same way. Java Swing runs on every system, so they exist
# for all of them. macOS takes the Intel builds here too, because the sandbox brings the x64 .NET runtime there.
# The digit after the driver name keeps its pattern off the Inspector and Simulator assets, which share the prefix.
$swingPlatformPattern = switch ($OperatingSystem.ToLower()) {
    "linux"   { "-linux-x64\.tar\.gz" }
    "macos"   { "-osx-x64\.tar\.gz" }
    default   { "-win-x64\.zip" }
}
$swingDriverAssetPattern    = "Swing\.DriverServer\.\d.*$($swingPlatformPattern)"
$swingInspectorAssetPattern = "Swing\.DriverServer\.Inspector\..*$($swingPlatformPattern)"
$swingRecorderAssetPattern  = "swing-recorder\..*$($swingPlatformPattern)"

# Tool definitions to download from GitHub releases.
#
# Notes:
#   - AssetPattern: Regex to match release asset
#   - DestinationDirectory: Where artifact will be extracted/copied
#   - DestinationFile: Optional rename of downloaded asset
#   - GitHubRepository: GitHub API endpoint for releases
#   - WindowsOnly: Skip tool when not running on Windows
$tools = @(
    @{
        AssetPattern         = $null
        DestinationDirectory = (Join-Path $utilitiesDirectory "ocr-inspector-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/ocr-inspector"
        WindowsOnly          = $true
    },
    @{
        AssetPattern         = $null
        DestinationDirectory = (Join-Path $stageDirectory "g4-hub")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-services"
        WindowsOnly          = $false
    },
    @{
        AssetPattern         = "selenium-server-.*\.jar"
        DestinationDirectory = (Join-Path $stageDirectory "selenium-grid")
        DestinationFile      = "selenium-server.jar"
        GitHubRepository     = "https://api.github.com/repos/SeleniumHQ/selenium"
        WindowsOnly          = $false
    },
    @{
        AssetPattern         = $null
        DestinationDirectory = (Join-Path $utilitiesDirectory "simple-encryptor-decryptor")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/simple-encryptor-decryptor"
        WindowsOnly          = $true
    },
    @{
        AssetPattern         = "Uia\.DriverServer.*-emgu\.zip"
        DestinationDirectory = [System.IO.Path]::Combine($driversDirectory, "uia-driver-server")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/uia-driver-server"
        WindowsOnly          = $true
    },
    @{
        AssetPattern         = "AccessibilityInsightsPortable.*\.zip"
        DestinationDirectory = (Join-Path $utilitiesDirectory "accessibility-insights-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/uia-driver-server"
        WindowsOnly          = $true
    },
    @{
        AssetPattern         = "uia-recorder\..*-win-x64\.zip"
        DestinationDirectory = (Join-Path $utilitiesDirectory "uia-recorder-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $true
    },
    @{
        AssetPattern         = "uia-path-finder\..*-win-x64\.zip"
        DestinationDirectory = (Join-Path $utilitiesDirectory "uia-path-finder-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $true
    },
    @{
        # SAP GUI Scripting recorder; SAP GUI exists only on Windows, so the release ships win-x64 only.
        AssetPattern         = "sap-recorder\..*-win-x64\.zip"
        DestinationDirectory = (Join-Path $utilitiesDirectory "sap-recorder-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $true
    },
    @{
        # SAP GUI Scripting WebDriver server; it sits beside the UIA driver server because both are drivers.
        # The digit after the name keeps the pattern off the Inspector asset, which shares the same prefix.
        AssetPattern         = "Sap\.DriverServer\.\d.*-win-x64\.zip"
        DestinationDirectory = (Join-Path $driversDirectory "sap-driver-server")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/sap-driver-server"
        WindowsOnly          = $true
    },
    @{
        # SAP GUI element inspector; the UIA counterpart (Accessibility Insights) is a utility, so this one is too.
        AssetPattern         = "Sap\.DriverServer\.Inspector\..*-win-x64\.zip"
        DestinationDirectory = (Join-Path $utilitiesDirectory "sap-inspector-win-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/sap-driver-server"
        WindowsOnly          = $true
    },
    @{
        # Java Swing WebDriver server; it sits beside the other driver servers.
        AssetPattern         = $swingDriverAssetPattern
        DestinationDirectory = (Join-Path $driversDirectory "swing-driver-server")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/swing-driver-server"
        WindowsOnly          = $false
    },
    @{
        # Java Swing element inspector; a utility, like the SAP inspector. It brings its own .NET and Electron.
        AssetPattern         = $swingInspectorAssetPattern
        DestinationDirectory = (Join-Path $utilitiesDirectory "swing-inspector-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/swing-driver-server"
        WindowsOnly          = $false
    },
    @{
        # Java Swing recorder; it brings the agent and the small Java runtime that loads it into an application.
        AssetPattern         = $swingRecorderAssetPattern
        DestinationDirectory = (Join-Path $utilitiesDirectory "swing-recorder-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $false
    },
    @{
        AssetPattern         = $chromiumRecorderAssetPattern
        DestinationDirectory = (Join-Path $utilitiesDirectory "chromium-recorder-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $false
    },
    @{
        AssetPattern         = $androidRecorderAssetPattern
        DestinationDirectory = (Join-Path $utilitiesDirectory "android-recorder-x64")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-recorders"
        WindowsOnly          = $false
    }
)

# G4 Test Wright (portable test workbench). The release ships an OS-specific x64
# archive (win-x64.zip / linux-x64.tar.gz); macOS is not bundled here. The entry
# intentionally floats to the latest matching GitHub release asset and is added
# conditionally so a null pattern (e.g. MacOs) never falls through to the
# "first asset" selection in Get-G4Artifact.
$testWrightAssetPattern = switch ($OperatingSystem.ToLower()) {
    "windows" { "g4-test-wright-.*-win-x64\.zip" }
    "linux"   { "g4-test-wright-.*-linux-x64\.tar\.gz" }
    default   { $null }
}

if ($testWrightAssetPattern) {
    $tools += @{
        AssetPattern         = $testWrightAssetPattern
        DestinationDirectory = (Join-Path $utilitiesDirectory "g4-test-wright")
        DestinationFile      = $null
        GitHubRepository     = "$($baseGithubUrl)/g4-test-wright"
        WindowsOnly          = $false
    }
}

# Branch-archive sources to download from GitHub. This single mechanism serves
# both the source archive (g4-pytest-wrapper) and the repository working-tree
# snapshots for the published sandbox: each entry is downloaded as a GitHub
# branch source zip, extracted, and flattened into its destination directory.
#
# Notes:
#   - Repository: GitHub '<owner>/<repo>'
#   - Branch: branch head to archive (e.g. "main")
#   - DestinationDirectory: where the flattened source will land
#   - WindowsOnly: skip archive when not running on Windows
$archives = @(
    @{
        Repository           = "g4-api/g4-pytest-wrapper"
        Branch               = "main"
        DestinationDirectory = (Join-Path $utilitiesDirectory "g4-pytest-wrapper")
        WindowsOnly          = $false
    },
    @{
        Repository           = "g4-api/uia-driver-server"
        Branch               = "main"
        DestinationDirectory = ([System.IO.Path]::Combine($stageDirectory, "repos", "uia-driver-server"))
        WindowsOnly          = $false
    },
    @{
        Repository           = "g4-api/g4-vscode-extension"
        Branch               = "main"
        DestinationDirectory = ([System.IO.Path]::Combine($stageDirectory, "repos", "g4-vscode-extension"))
        WindowsOnly          = $false
    },
    @{
        Repository           = "g4-api/g4-recorders"
        Branch               = "main"
        DestinationDirectory = ([System.IO.Path]::Combine($stageDirectory, "repos", "g4-recorders"))
        WindowsOnly          = $false
    },
    @{
        Repository           = "g4-api/g4-services"
        Branch               = "main"
        DestinationDirectory = ([System.IO.Path]::Combine($stageDirectory, "repos", "g4-services"))
        WindowsOnly          = $false
    },
    @{
        Repository           = "g4-api/g4-plugins"
        Branch               = "main"
        DestinationDirectory = ([System.IO.Path]::Combine($stageDirectory, "repos", "g4-plugins"))
        WindowsOnly          = $false
    }
)

# VS Code extensions to pre-download as VSIX packages.
#
# Notes:
#   - These are stored offline under bot-utilities/vsixs
#   - Enables fully portable/offline dev environments
$vscodeExtensions = @(
    'echoapi.echoapi-for-vscode',
    "g4-api.g4-engine-client",
    "g4-api.g4-test-wright",
    "github.copilot-chat",
    "jakubkozera.csharp-dev-tools",
    "jakubkozera.ms-sql-manager",
    "ms-python.autopep8",
    "ms-python.black-formatter",
    "ms-python.debugpy",
    "ms-python.flake8",
    "ms-python.isort",
    "ms-python.pylint",
    "ms-python.python",
    "ms-python.vscode-pylance",
    "ms-python.vscode-python-envs",
    "ms-vscode.powershell",
    "ms-vscode-remote.remote-wsl",
    "sonarsource.sonarlint-vscode",
    "vscode-icons-team.vscode-icons"
)

# Node.js global dependencies to install into the bundled runtime.
#
# Notes:
#   - Installed globally into runtime/nodejs via the bundled npm
#   - Entries may be bare ("allure") or version-pinned ("allure@2.32.0")
#   - appium is the server for G4 Android sessions; its UiAutomator2 driver is installed into the sandbox's
#     appium-home after this list, and start-appium.cmd / start-appium.sh start it
$nodejsDependencies = @(
    "allure",
    "appium"
)

# Package OpenCode as a fully boxed runtime for the G4 agent partition (g4-explorer). Ripgrep is a required part of the
# unit: OpenCode's glob and grep tools both resolve rg from PATH and would otherwise download it on first use.
& (Join-Path $scriptsArtifactsDirectory "ai-agents\Publish-PortableOpenCode.ps1") `
    -OperatingSystem $OperatingSystem `
    -ArchiveDirectory $workDirectory `
    -StageDirectory $stageDirectory

# Download Chrome + ChromeDriver.
#
# Notes:
#   - Artifacts are stored under browsers/<os>/chrome and drivers/<os>/chrome
#   - -Clean ensures deterministic rebuilds
#   - macOS is omitted: Chrome for Testing ships there as an .app bundle whose framework links do not survive the
#     archive extraction, and nothing in the sandbox resolves its bundle path; macOS uses the installed Chrome
if ($isMacOsTarget) {
    Write-Host "Skipping standalone Chrome for Testing and ChromeDriver (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    & (Join-Path $scriptsArtifactsDirectory "browsers\Get-ChromeArtifacts.ps1") `
        -Version                    $ChromeVersion `
        -OperatingSystem            $OperatingSystem `
        -ArchiveDirectory           $workDirectory `
        -ChromeDestinationDirectory ([System.IO.Path]::Combine($browsersDirectory, "chrome")) `
        -DriverDestinationDirectory ([System.IO.Path]::Combine($driversDirectory, "chrome")) `
        -Clean

    $chromeExecutableName = if ($OperatingSystem -eq "Windows") { "chrome.exe" } else { "chrome" }
    $driverExecutableName = if ($OperatingSystem -eq "Windows") { "chromedriver.exe" } else { "chromedriver" }
    $chromeExecutablePath = [System.IO.Path]::Combine($browsersDirectory, "chrome", $chromeExecutableName)
    $driverExecutablePath = [System.IO.Path]::Combine($driversDirectory, "chrome", $driverExecutableName)

    if (-not (Test-Path -LiteralPath $chromeExecutablePath -PathType Leaf)) {
        throw "Chrome deployment failed: '$($chromeExecutablePath)' was not created."
    }

    if (-not (Test-Path -LiteralPath $driverExecutablePath -PathType Leaf)) {
        throw "ChromeDriver deployment failed: '$($driverExecutablePath)' was not created."
    }
}

# Download portable .NET runtime.
& (Join-Path $scriptsArtifactsDirectory "runtimes\Get-Dotnet.ps1") `
    -Version              $DotnetVersion `
    -OperatingSystem      $OperatingSystem `
    -ArchiveDirectory     $workDirectory `
    -DestinationDirectory (Join-Path $runtimeDirectory "dotnet") `
    -Clean

# Download OpenJDK binaries.
#
# Notes:
#   - macOS is omitted: current OpenJDK releases no longer ship a macOS x64 build, and the macOS archive is a
#     .jdk bundle (Contents/Home) that does not match the runtime/jdk/bin/java layout the launchers use
if ($isMacOsTarget) {
    Write-Host "Skipping OpenJDK (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    & (Join-Path $scriptsArtifactsDirectory "runtimes\Get-OpenJdkBinaries.ps1") `
        -OperatingSystem      $OperatingSystem `
        -ArchiveDirectory     $workDirectory `
        -DestinationDirectory (Join-Path $runtimeDirectory "jdk") `
        -Clean
}

# Download Node.js runtime.
& (Join-Path $scriptsArtifactsDirectory "runtimes\Get-NodeJs.ps1") `
    -OperatingSystem      $OperatingSystem `
    -ArchiveDirectory     $workDirectory `
    -DestinationDirectory (Join-Path $runtimeDirectory "nodejs") `
    -Clean

# Download the Android SDK platform-tools and build-tools into '<sandbox>/runtime/android'.
#
# Notes:
#   - adb (platform-tools) serves the Android recorder and the Appium UiAutomator2 driver; apksigner and aapt2
#     (build-tools) let the driver install and check its server packages on the device
#   - It sits beside the other runtimes, and add-runtime.cmd / add-runtime.sh point ANDROID_HOME and ANDROID_SDK_ROOT
#     at it for every launcher, so the recorder and Appium find it without any search
#   - The SDK is optional for every other workload, so a failed download only warns and the sandbox ships without it
try {
    $androidSdkParameters = @{
        OperatingSystem      = $OperatingSystem
        ArchiveDirectory     = $workDirectory
        DestinationDirectory = (Join-Path $runtimeDirectory "android")
        Clean                = $true
    }
    & (Join-Path $scriptsArtifactsDirectory "runtimes\Get-AndroidSdk.ps1") @androidSdkParameters | Out-Null
}
catch {
    Write-Warning "The Android SDK was not added to the sandbox: $($_.Exception.Message)"
}

# Download the portable Git for Windows runtime (Windows target only).
#
# Notes:
#   - MinGit supplies git.exe to the source-control box and any tool that needs
#     a bundled Git; the Linux/macOS provider script has not been added yet and
#     the resolver warns and skips for those targets
#   - Staged under 'runtime\git' so the published box can prepend its cmd\ folder
#   - macOS is omitted: there is no provider, and the host's git (Xcode Command Line Tools) is used
if ($isMacOsTarget) {
    Write-Host "Skipping MinGit (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    & (Join-Path $scriptsArtifactsDirectory "runtimes\Get-MinGit.ps1") `
        -OperatingSystem      $OperatingSystem `
        -ArchiveDirectory     $workDirectory `
        -DestinationDirectory (Join-Path $runtimeDirectory "git") `
        -Clean
}

# Download VS Code portable build.
#
# Notes:
#   - macOS is omitted: VS Code ships there as an .app bundle whose framework links do not survive the archive
#     extraction, and portable mode works differently for it
if ($isMacOsTarget) {
    Write-Host "Skipping VS Code portable (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    & (Join-Path $scriptsArtifactsDirectory "ide\Get-VSCode.ps1") `
        -OperatingSystem      $OperatingSystem `
        -ArchiveDirectory     $workDirectory `
        -DestinationDirectory (Join-Path $utilitiesDirectory "vs-code") `
        -Clean
}

# Download the portable Windows Terminal build (Windows target only).
#
# Notes:
#   - Windows Terminal is a Windows-only application; skipped for Linux/MacOs
#   - Staged in portable mode so the bundle stays self-contained
#   - Used by the generated start-opencode.cmd launchers to host the OpenCode TUI
if ($OperatingSystem -eq "Windows") {
    & (Join-Path $scriptsArtifactsDirectory "ide\Get-WindowsTerminal.ps1") `
        -ArchiveDirectory     $workDirectory `
        -DestinationDirectory (Join-Path $utilitiesDirectory "windows-terminal") `
        -Clean
}

# Download + extract Powershell Core.
& (Join-Path $scriptsArtifactsDirectory "runtimes\Get-PowershellCore.ps1") `
    -OperatingSystem      $OperatingSystem `
    -ArchiveDirectory     $workDirectory `
    -DestinationDirectory (Join-Path $utilitiesDirectory "powershell")

# Download a portable, statically linked curl into 'bot-utilities/curl'.
#
# Notes:
#   - The curl project publishes only source archives, so the build takes the static builds of the
#     'stunnel/static-curl' project (one x86_64 build per operating system, SHA-256 verified)
#   - start-vscode and start-terminal put the folder first on PATH, so bots and terminals get the bundled curl
#   - curl is a convenience for every workload, so a failed download only warns and the sandbox ships without it
try {
    $curlParameters = @{
        OperatingSystem      = $OperatingSystem
        ArchiveDirectory     = $workDirectory
        DestinationDirectory = (Join-Path $utilitiesDirectory "curl")
        Clean                = $true
    }
    & (Join-Path $scriptsArtifactsDirectory "runtimes\Get-Curl.ps1") @curlParameters | Out-Null
}
catch {
    Write-Warning "curl was not added to the sandbox: $($_.Exception.Message)"
}

# Download the Python offline installer (Windows/macOS only).
& (Join-Path $scriptsArtifactsDirectory "runtimes\Get-Python.ps1") `
    -OperatingSystem      $OperatingSystem `
    -DestinationDirectory (Join-Path $utilitiesDirectory "python-installer") `
    -Clean

# GitHub Release Tools
#
# Notes:
#   - Delegated to scripts-artifacts/github/Get-G4Artifact.ps1, which accepts
#     the whole $tools array and loops internally; AssetPattern filters the
#     correct release asset and DestinationFile optionally renames it
& (Join-Path $scriptsArtifactsDirectory "github\Get-G4Artifact.ps1") `
    -Tools                $tools `
    -ArchiveDirectory     $workDirectory `
    -OperatingSystem      $OperatingSystem `
    @tokenParameters

# GitHub Branch Archives and Repository Snapshots
#
# Notes:
#   - Both the plain source archives and the repository working-tree snapshots
#     are downloaded as GitHub branch source zips by
#     scripts-artifacts/github/Get-GitHubBranchArchive.ps1, which accepts the
#     whole $archives array and loops internally
& (Join-Path $scriptsArtifactsDirectory "github\Get-GitHubBranchArchive.ps1") `
    -Archives             $archives `
    -ArchiveDirectory     $workDirectory `
    -OperatingSystem      $OperatingSystem `
    @tokenParameters

# VSIX Extensions (Offline Packaging)
#
# Notes:
#   - Delegated to scripts-artifacts/ide/Get-VSCodeVsix.ps1, which accepts the
#     whole $vscodeExtensions array, loops internally, and retries each
#     extension download up to 3 times (non-fatal on final failure)
& (Join-Path $scriptsArtifactsDirectory "ide\Get-VSCodeVsix.ps1") `
    -Plugins              $vscodeExtensions `
    -DestinationDirectory (Join-Path $utilitiesDirectory "vsixs")

# C# Dev Tools language server (offline packaging).
#
# Notes:
#   - The extension downloads its language server from GitHub on first activation, which cannot work in an
#     air-gapped environment; Get-CSharpDevToolsLsp.ps1 does that download now, at the version the bundled VSIX
#     declares, and extracts it where the extension looks first (VS Code data\user-data\User\globalStorage)
#   - Skipped on macOS, which has no VS Code portable; a failed download only warns, and the extension then
#     downloads the server itself on first use, as before
if (-not $isMacOsTarget) {
    try {
        $csharpDevToolsLspParameters = @{
            ArchiveDirectory    = $workDirectory
            OperatingSystem     = $OperatingSystem
            VsCodeDataDirectory = (Join-Path $utilitiesDirectory "vs-code\data")
            VsixDirectory       = (Join-Path $utilitiesDirectory "vsixs")
        }
        & (Join-Path $scriptsArtifactsDirectory "ide\Get-CSharpDevToolsLsp.ps1") @csharpDevToolsLspParameters @tokenParameters | Out-Null
    }
    catch {
        Write-Warning "The C# Dev Tools language server was not pre-installed: $($_.Exception.Message)"
    }
}

# C# Dev Tools debugger (offline packaging, for the machine that builds the sandbox).
#
# Notes:
#   - Inside VS Code the extension debugs with Microsoft's vsdbg and downloads it on first start; Get-VsDbg.ps1 does
#     that same download now, straight from Microsoft, into the sandbox's home mirror, which start-vscode links to the
#     profile folder the extension uses
#   - The license of vsdbg does not allow sharing it, so a built sandbox that holds it must not be passed on;
#     -SkipDebugger skips the download and remove-debugger.cmd / remove-debugger.sh delete it again
#   - Skipped on macOS (no VS Code portable); a failed download only warns
if ($SkipDebugger) {
    Write-Host "Skipping the vsdbg debugger download (-SkipDebugger)." -ForegroundColor DarkGray
}
elseif (-not $isMacOsTarget) {
    try {
        $vsDbgParameters = @{
            ArchiveDirectory    = $workDirectory
            OperatingSystem     = $OperatingSystem
            VsCodeDataDirectory = (Join-Path $utilitiesDirectory "vs-code\data")
        }
        & (Join-Path $scriptsArtifactsDirectory "ide\Get-VsDbg.ps1") @vsDbgParameters | Out-Null
    }
    catch {
        Write-Warning "The vsdbg debugger was not downloaded: $($_.Exception.Message)"
    }
}

# Select OS-specific startup scripts folder.
#   - Windows      -> scripts-windows (.cmd)
#   - Linux/MacOs  -> scripts-linux  (.sh)
$scriptsFolderName = if ($OperatingSystem -eq "Windows") { "scripts-windows" } else { "scripts-linux" }

# Define all sandbox copy operations in a single collection.
#
# Each entry contains:
#   Path        -> Source path (supports wildcards when copying contents)
#   Destination -> Target directory that will be ensured before copy
#
# Notes:
# - Wildcard (*) means "copy contents of folder"
# - No wildcard means "copy the folder itself"
# - Using a table-driven approach keeps the logic clean and scalable
$sandboxSources = @(
    @{
        # Copy OS-specific startup scripts into the stage root so they land
        # directly in the sandbox root (beside g4-hub/, runtime/, etc.)
        Path        = (Join-Path $sourceDirectory "$scriptsFolderName\*")
        Destination = $stageDirectory
    },
    @{
        # Copy g4-cli contents into bot-root
        Path        = (Join-Path $sourceDirectory "g4-cli\*")
        Destination = (Join-Path $stageDirectory "bot-root")
    },
    @{
        # Copy selenium grid configuration files
        Path        = (Join-Path $sourceDirectory "selenium-grid\*")
        Destination = ([System.IO.Path]::Combine($stageDirectory, "selenium-grid", "configurations"))
    },
    @{
        # Copy the entire docker folder (no wildcard = include folder root)
        Path        = (Join-Path $sourceDirectory "docker")
        Destination = $stageDirectory
    },
    @{
        # Copy docker-compose files
        Path        = (Join-Path $sourceDirectory "docker-compose\*")
        Destination = (Join-Path $stageDirectory "docker-compose")
    },
    @{
        # Copy the entire k8s folder
        Path        = (Join-Path $sourceDirectory "k8s")
        Destination = $stageDirectory
    },
    @{
        # Copy utilities scripts into utilities/scripts
        Path        = (Join-Path $sourceDirectory "utilities\*")
        Destination = (Join-Path $utilitiesDirectory "scripts")
    }
)

# Iterate through each copy definition and execute safely
foreach ($sandboxSource in $sandboxSources) {

    # ---------------------------------------------------------------------
    # Ensure destination directory exists BEFORE copy.
    # This prevents the classic PowerShell issue where:
    #   - Single file copy -> destination treated as file
    #   - Multiple files   -> destination treated as directory
    #
    # -Force makes this idempotent and CI-safe.
    # ---------------------------------------------------------------------
    New-Item `
        -ItemType Directory `
        -Path     $sandboxSource.Destination `
        -Force `
    | Out-Null

    # ---------------------------------------------------------------------
    # Perform recursive copy.
    #
    # Behavior:
    # -Recurse -> include subfolders
    # -Force   -> overwrite existing files and bypass read-only
    #
    # Because we pre-created the directory, this is now deterministic
    # for 0 / 1 / many files.
    # ---------------------------------------------------------------------
    Copy-Item `
        -Path        $sandboxSource.Path `
        -Destination $sandboxSource.Destination `
        -Recurse `
        -Force
}

# macOS shares the Linux startup scripts; drop the ones whose subsystem or utility is omitted on macOS so the
# sandbox root only offers launchers that can work there. start-dev-environment.sh is dropped as well: it needs
# VS Code portable and a Linux terminal emulator.
if ($isMacOsTarget) {
    $unsupportedMacOsLaunchers = @(
        'add-chrome-node.sh',
        'start-chrome-node.sh',
        'start-dev-environment.sh',
        'start-forgejo.sh',
        'start-grid-hub.sh',
        'stop-forgejo.sh',
        'start-litellm.sh',
        'stop-litellm.sh',
        'start-test-wright.sh',
        'remove-debugger.sh',
        'start-vscode.sh'
    )

    foreach ($launcherName in $unsupportedMacOsLaunchers) {
        $launcherPath = Join-Path $stageDirectory $launcherName

        if (Test-Path -LiteralPath $launcherPath -PathType Leaf) {
            Write-Host "Omitting launcher '$($launcherName)' (not supported on macOS)." -ForegroundColor DarkGray
            Remove-Item -LiteralPath $launcherPath -Force
        }
    }
}

# Install Node.js global dependencies into the bundled runtime.
#
# Notes:
#   - This is the last staging step before files are copied into the sandbox,
#     so the installed modules are included in the final bundle.
#   - Uses the bundled (staged) npm only. If the staged node/npm cannot be
#     located (e.g. building a Linux bundle on a Windows host), the phase is
#     skipped with a warning rather than aborting the build.
#   - Packages are installed globally with --prefix pointing at runtime/nodejs
#     (Windows' default global prefix is %APPDATA%\npm, not the node dir).
if ($nodejsDependencies -and $nodejsDependencies.Count -gt 0) {

    $nodejsRuntimeDirectory = Join-Path $runtimeDirectory "nodejs"

    # Resolve the staged node binary and npm CLI entry point per target OS.
    if ($OperatingSystem -eq "Windows") {
        $nodeExecutable = Join-Path $nodejsRuntimeDirectory "node.exe"
        $npmCli = [System.IO.Path]::Combine($nodejsRuntimeDirectory, "node_modules", "npm", "bin", "npm-cli.js")
    }
    else {
        $nodeExecutable = [System.IO.Path]::Combine($nodejsRuntimeDirectory, "bin", "node")
        $npmCli = [System.IO.Path]::Combine($nodejsRuntimeDirectory, "lib", "node_modules", "npm", "bin", "npm-cli.js")
    }

    if (-not (Test-Path -Path $nodeExecutable) -or -not (Test-Path -Path $npmCli)) {
        Write-Warning "Bundled Node.js runtime not found (node: '$($nodeExecutable)', npm: '$($npmCli)'). Skipping Node.js dependency installation."
    }
    else {
        foreach ($dependency in $nodejsDependencies) {

            Write-Host "Installing Node.js dependency (global): '$($dependency)'" -ForegroundColor DarkGray

            # Invoke the bundled node against npm-cli.js to avoid relying on
            # shell shims or PATH. --prefix forces the install into the bundle.
            # A bundled node built for another platform (cross-platform build)
            # cannot start at all; that is a skip, like a missing runtime.
            try {
                & $nodeExecutable $npmCli install --global $dependency --prefix $nodejsRuntimeDirectory
            }
            catch {
                Write-Warning "Bundled Node.js runtime cannot run on this host ($($_.Exception.Message)). Skipping Node.js dependency installation."
                break
            }

            if ($LASTEXITCODE -ne 0) {
                Write-Warning "Failed to install Node.js dependency: '$($dependency)' (exit code: $($LASTEXITCODE))."
            }
            else {
                Write-Host "Installed Node.js dependency: '$($dependency)'" -ForegroundColor Cyan
            }
        }
    }
}

# Install the Appium UiAutomator2 driver into the sandbox's own Appium home.
#
# Notes:
#   - Appium keeps its drivers in APPIUM_HOME (default: ~/.appium). The stage gets an 'appium-home' folder, so the
#     driver travels with the sandbox and nothing is written to the user profile; start-appium.cmd and
#     start-appium.sh set the same APPIUM_HOME when they start the server.
#   - Appium installs a driver with npm, so the bundled Node.js folder is put first on PATH for this process only
#     and PATH is restored afterwards.
#   - The latest driver that fits the installed Appium is installed; nothing is pinned.
#   - Skipped with a warning when Appium is missing or the bundled node cannot run on this host (cross-platform
#     build); a failed install only warns.
$appiumNodeDirectory = Join-Path $runtimeDirectory "nodejs"

if ($OperatingSystem -eq "Windows") {
    $appiumNodeExecutable = Join-Path $appiumNodeDirectory "node.exe"
    $appiumNodeBinDirectory = $appiumNodeDirectory
    $appiumMainScript = [System.IO.Path]::Combine($appiumNodeDirectory, "node_modules", "appium", "index.js")
}
else {
    $appiumNodeExecutable = [System.IO.Path]::Combine($appiumNodeDirectory, "bin", "node")
    $appiumNodeBinDirectory = Join-Path $appiumNodeDirectory "bin"
    $appiumMainScript = [System.IO.Path]::Combine($appiumNodeDirectory, "lib", "node_modules", "appium", "index.js")
}

if (-not (Test-Path -LiteralPath $appiumNodeExecutable) -or -not (Test-Path -LiteralPath $appiumMainScript)) {
    Write-Warning "Appium was not installed into the bundled Node.js runtime ('$($appiumMainScript)'). Skipping the UiAutomator2 driver."
}
else {
    $appiumHomeDirectory = Join-Path $stageDirectory "appium-home"
    New-Item -ItemType Directory -Path $appiumHomeDirectory -Force | Out-Null

    # Capture the process environment that the install changes, so the rest of the publish keeps the caller's.
    $originalAppiumHome = [System.Environment]::GetEnvironmentVariable('APPIUM_HOME', 'Process')
    $originalPath = [System.Environment]::GetEnvironmentVariable('PATH', 'Process')

    try {
        [System.Environment]::SetEnvironmentVariable('APPIUM_HOME', $appiumHomeDirectory, 'Process')
        [System.Environment]::SetEnvironmentVariable('PATH', ($appiumNodeBinDirectory + [System.IO.Path]::PathSeparator + $originalPath), 'Process')

        Write-Host "Installing the Appium UiAutomator2 driver into '$($appiumHomeDirectory)'..." -ForegroundColor DarkGray
        $appiumArguments = @($appiumMainScript, 'driver', 'install', 'uiautomator2')
        & $appiumNodeExecutable @appiumArguments
        $appiumExitCode = $LASTEXITCODE

        if ($appiumExitCode -ne 0) {
            Write-Warning "Failed to install the Appium UiAutomator2 driver (exit code: $($appiumExitCode))."
        }
        else {
            Write-Host "Installed the Appium UiAutomator2 driver." -ForegroundColor Cyan

            # Remove the two absolute staging paths the install wrote into appium-home: the 'appium' package link in
            # each extension's node_modules and the manifest's installPath. The published sandbox then holds no path
            # outside itself, and start-appium.cmd / start-appium.sh re-create both for the folder they run from.
            $appiumExtensionsDirectory = Join-Path $appiumHomeDirectory "node_modules"
            $appiumExtensionFolders = @(Get-ChildItem -LiteralPath $appiumExtensionsDirectory -Directory)

            foreach ($appiumExtensionFolder in $appiumExtensionFolders) {
                # Read the link with Get-Item, because Test-Path reports a link to the gone staging folder as missing;
                # an extension without the link is expected and skipped.
                $appiumLinkPath = [System.IO.Path]::Combine($appiumExtensionFolder.FullName, "node_modules", "appium")
                $appiumLink = Get-Item -LiteralPath $appiumLinkPath -Force -ErrorAction SilentlyContinue
                $isAppiumLink = $null -ne $appiumLink -and ($appiumLink.Attributes -band [System.IO.FileAttributes]::ReparsePoint)

                # Delete only the link itself; a real folder is left alone.
                if ($isAppiumLink) {
                    $appiumLink.Delete()
                }
            }

            $appiumManifestPath = [System.IO.Path]::Combine($appiumExtensionsDirectory, ".cache", "appium", "extensions.yaml")

            if (Test-Path -LiteralPath $appiumManifestPath -PathType Leaf) {
                Remove-Item -LiteralPath $appiumManifestPath -Force
            }
        }
    }
    catch {
        Write-Warning "Bundled Node.js runtime cannot run Appium on this host ($($_.Exception.Message)). Skipping the UiAutomator2 driver."
    }
    finally {
        # Restore the caller's environment for the remaining publish steps.
        [System.Environment]::SetEnvironmentVariable('APPIUM_HOME', $originalAppiumHome, 'Process')
        [System.Environment]::SetEnvironmentVariable('PATH', $originalPath, 'Process')
    }
}

# Deploy the portable LiteLLM subsystem into the stage.
#
# Notes:
#   - Runs after every download and after the sandbox file copies, so the box
#     is the last thing added before the stage is copied into the sandbox.
#   - Windows and Linux targets each get their own deployment script in
#     'scripts-subsystems'; any other platform is skipped as unsupported.
#   - Failures are non-fatal and only warn.
if ($SkipLiteLLM) {
    Write-Host "Skipping the LiteLLM subsystem deployment (-SkipLiteLLM)." -ForegroundColor DarkGray
}
elseif ($isMacOsTarget) {
    Write-Host "Skipping the LiteLLM subsystem deployment (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    $deployScriptName = switch ($OperatingSystem.ToLowerInvariant()) {
        'windows' { 'deploy-litellm-win.ps1' }
        'linux'   { 'deploy-litellm-linux.ps1' }
        default   { $null }
    }

    # Unsupported platforms (for example MacOs) are skipped, not failed.
    if ([string]::IsNullOrWhiteSpace($deployScriptName)) {
        Write-Warning "LiteLLM subsystem: unsupported operating system '$($OperatingSystem)'. Skipping deployment."
    }
    else {
        $deployScriptPath = Join-Path (Join-Path $sourceDirectory "scripts-subsystems") $deployScriptName

        # The deployment scripts are part of the repository; a missing file is a
        # packaging problem, but must not abort an otherwise valid publish.
        if (-not (Test-Path -LiteralPath $deployScriptPath)) {
            Write-Warning "LiteLLM subsystem: deployment script '$($deployScriptPath)' was not found. Skipping deployment."
        }
        else {
            # The LiteLLM box lives in the sandbox root so the generated
            # start-litellm.cmd / start-litellm.sh sit beside the root launchers.
            $containerRoot = Join-Path $stageDirectory 'litellm'
            New-Item -ItemType Directory -Path $containerRoot -Force | Out-Null

            Write-Host "Deploying the portable LiteLLM subsystem into '$($containerRoot)'..." -ForegroundColor DarkGray

            # The deployment scripts are standalone programs with their own error
            # handling and are not written against StrictMode 'Latest'. Relax both
            # settings for the duration of the call, then restore them so the
            # remainder of this script keeps its strict behavior.
            $previousErrorActionPreference = $ErrorActionPreference
            $litellmLogPath = $null
            try {
                Set-StrictMode -Off
                $ErrorActionPreference = 'Continue'

                # Build the box (downloads uv, CPython, LiteLLM, Prisma and
                # PostgreSQL, initializes the database and verifies the runtime).
                #
                # Linux: PostgreSQL's initdb and the server refuse to run as
                # root, so when the publish runs as root (for example via
                # "sudo bash install-g4-sandbox.sh") the deploy is delegated to
                # the invoking non-root user. Windows deploys in-process.
                $isLinuxVariable = Get-Variable -Name IsLinux -ErrorAction SilentlyContinue
                $isLinuxHost = ($null -ne $isLinuxVariable -and [bool]$isLinuxVariable.Value)
                # 'id' is a Unix command; on Windows it exists only when Git's
                # usr\bin happens to be on PATH, so it is queried on Linux only.
                $isRoot = $false
                if ($isLinuxHost) {
                    $currentUid = (& id -u 2>$null)
                    $isRoot = ($null -ne $currentUid -and "$currentUid".Trim() -eq '0')
                }

                if (-not $isRoot) {
                    & $deployScriptPath -Action Deploy -ContainerRoot $containerRoot
                }
                else {
                    $deployUser = Get-LinuxSubsystemRunAsUser
                    if ([string]::IsNullOrWhiteSpace($deployUser)) {
                        throw [System.InvalidOperationException]::new(
                            'A non-root user is required to build the Linux LiteLLM box (PostgreSQL refuses to run as root), but none could be determined.')
                    }

                    $pwshPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
                    if ([string]::IsNullOrWhiteSpace($pwshPath)) {
                        $pwshPath = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
                    }
                    if ([string]::IsNullOrWhiteSpace($pwshPath)) {
                        throw [System.InvalidOperationException]::new(
                            'Could not resolve the PowerShell executable needed to run the LiteLLM deploy as a non-root user.')
                    }

                    $tokenForwarding = @()
                    foreach ($tokenVar in @('GITHUB_TOKEN', 'GH_TOKEN')) {
                        $tokenValue = [System.Environment]::GetEnvironmentVariable($tokenVar, 'Process')
                        if (-not [string]::IsNullOrWhiteSpace($tokenValue)) {
                            $tokenForwarding += "$tokenVar=$tokenValue"
                        }
                    }

                    # The box directory is created by root above; hand it to the
                    # deploy user so downloads and the PostgreSQL cluster can be
                    # written there.
                    & chown -R "${deployUser}:${deployUser}" $containerRoot

                    $deployInvocation = @('sudo', '-u', $deployUser, 'env') + $tokenForwarding +
                        @($pwshPath, '-NoLogo', '-NoProfile', '-File', $deployScriptPath,
                          '-Action', 'Deploy', '-ContainerRoot', $containerRoot)

                    # The call operator does not splat arrays, so the command is
                    # taken from element [0] and the rest is splatted explicitly.
                    #
                    # Capture the deploy output so a later failure can point at
                    # the exact failing step instead of only the box validation.
                    $litellmDeployOutput = & $deployInvocation[0] @($deployInvocation[1..($deployInvocation.Length - 1)]) 2>&1
                    if ($null -ne $litellmDeployOutput) {
                        $litellmLogPath = Join-Path $workDirectory 'litellm-deploy.log'
                        New-Item -ItemType Directory -Path $workDirectory -Force | Out-Null
                        $litellmDeployOutput | Out-File -LiteralPath $litellmLogPath -Encoding utf8
                    }
                }

                if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) {
                    throw [System.InvalidOperationException]::new(
                        "'$($deployScriptName)' exited with code $($LASTEXITCODE).")
                }

                # Stop the detached PostgreSQL server so the staged box can be
                # safely copied to the final sandbox location.
                if (-not $isRoot) {
                    & $deployScriptPath -Action Stop -ContainerRoot $containerRoot
                }
                else {
                    & sudo -u $deployUser $pwshPath -NoLogo -NoProfile -File $deployScriptPath -Action Stop -ContainerRoot $containerRoot
                }

                Write-Host "LiteLLM subsystem deployed successfully." -ForegroundColor Green
            }
            catch {
                $litellmLogHint = ''
                if ($null -ne $litellmLogPath -and (Test-Path -LiteralPath $litellmLogPath)) {
                    $litellmLogHint = " Deploy log: $litellmLogPath"
                }
                Write-Warning "LiteLLM subsystem deployment failed: $($_.Exception.Message). Continuing without LiteLLM.$litellmLogHint"
            }
            finally {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = $previousErrorActionPreference
            }
        }
    }
}

# Deploy the portable source-control subsystem into the stage.
#
# Notes:
#   - The target box is selected from the publish OS: gitea on Windows, forgejo
#     on Linux; any other platform is skipped as unsupported.
#   - Windows Git for the Gitea box is provided by the bundled MinGit runtime;
#     the Forgejo box bundles its own Git binary and has no runtime dependency.
#   - Failures are non-fatal and only warn.
if ($SkipScm) {
    Write-Host "Skipping the source-control subsystem deployment (-SkipScm)." -ForegroundColor DarkGray
}
elseif ($isMacOsTarget) {
    Write-Host "Skipping the source-control subsystem deployment (not supported on macOS)." -ForegroundColor DarkGray
}
else {
    switch ($OperatingSystem.ToLowerInvariant()) {
        'windows' {
            $scmBoxName = 'gitea'
            $deployScriptName = 'deploy-gitea-win.ps1'
        }
        'linux' {
            $scmBoxName = 'forgejo'
            $deployScriptName = 'deploy-forgejo-linux.sh'
        }
        default {
            $scmBoxName = $null
            $deployScriptName = $null
        }
    }

    # Unsupported platforms (for example MacOs) are skipped, not failed.
    if ([string]::IsNullOrWhiteSpace($deployScriptName)) {
        Write-Warning "Source-control subsystem: unsupported operating system '$($OperatingSystem)'. Skipping deployment."
    }
    else {
        $deployScriptPath = Join-Path (Join-Path $sourceDirectory "scripts-subsystems") $deployScriptName

        # The deployment scripts are part of the repository; a missing file is a
        # packaging problem, but must not abort an otherwise valid publish.
        if (-not (Test-Path -LiteralPath $deployScriptPath)) {
            Write-Warning "Source-control subsystem: deployment script '$($deployScriptPath)' was not found. Skipping deployment."
        }
        else {
            # The source-control box lives in the sandbox root so the generated
            # start/stop launchers sit beside the root launchers.
            $boxRoot = Join-Path $stageDirectory $scmBoxName
            New-Item -ItemType Directory -Path $boxRoot -Force | Out-Null

            Write-Host "Deploying the portable source-control box '$scmBoxName' into '$($boxRoot)'..." -ForegroundColor DarkGray

            # As with the LiteLLM box the deployment scripts are standalone
            # programs with their own error handling. Relax both settings for
            # the duration of the call, then restore them.
            $previousErrorActionPreference = $ErrorActionPreference
            try {
                Set-StrictMode -Off
                $ErrorActionPreference = 'Continue'

                if ($scmBoxName -eq 'gitea') {
                    # Git is mandatory for Gitea; git.exe is resolved from the
                    # bundled MinGit runtime (staged under runtime\git), then from
                    # the host PATH as a fallback.
                    $gitRoot = Join-Path $runtimeDirectory 'git'
                    & $deployScriptPath -InstallRoot $boxRoot -GitRoot $gitRoot
                }
                else {
                    # Forgejo is deployed by a bash script. FORGEJO_ROOT directs
                    # it into the stage; FORGEJO_IP is fixed to the loopback so
                    # the relocated sandbox works unchanged on any host.
                    $isRoot = ((& id -u 2>$null) -eq 0)
                    $deployArgs = @('env')

                    # Pin the runtime user explicitly so a root (sudo) publish
                    # does not depend on SUDO_USER reaching the installer env.
                    $forgejoRunAsUser = Get-LinuxSubsystemRunAsUser
                    if (-not [string]::IsNullOrWhiteSpace($forgejoRunAsUser)) {
                        $deployArgs += "FORGEJO_USER=$forgejoRunAsUser"
                    }

                    $deployArgs += @("FORGEJO_ROOT=$boxRoot", 'FORGEJO_IP=127.0.0.1', 'bash', $deployScriptPath)

                    # The call operator does not splat arrays; the proven working
                    # form is a literal command plus an explicit '@' splat. Root's
                    # sudo requires no password, so one path covers both.
                    #
                    # Capture the deploy output so a later failure can point at
                    # the exact failing step instead of only the box validation.
                    $forgejoDeployOutput = & 'sudo' @$deployArgs 2>&1
                    if ($null -ne $forgejoDeployOutput) {
                        $forgejoLogPath = Join-Path $workDirectory 'forgejo-deploy.log'
                        New-Item -ItemType Directory -Path $workDirectory -Force | Out-Null
                        $forgejoDeployOutput | Out-File -LiteralPath $forgejoLogPath -Encoding utf8
                    }
                }

                # Validate the deployed box before trusting the stage copy.
                #
                # Notes:
                #   - The Windows scripts run in-process, so $LASTEXITCODE is not
                #     a reliable success signal there (native calls are checked
                #     via the generated stop launcher below instead).
                #   - File checks below remain valid on both platforms.
                $expectedBoxFiles = if ($scmBoxName -eq 'gitea') {
                    @('gitea.exe', 'data/gitea.db', 'start-gitea.cmd', 'stop-gitea.cmd')
                }
                else {
                    @('bin/forgejo', 'data/forgejo.db', 'start-forgejo.sh', 'stop-forgejo.sh')
                }

                $missingBoxFile = $expectedBoxFiles |
                    Where-Object { -not (Test-Path -LiteralPath (Join-Path $boxRoot $_)) } |
                    Select-Object -First 1

                if ($missingBoxFile) {
                    throw "'$scmBoxName' box validation failed: '$missingBoxFile' was not created."
                }

                # Stop the detached server and runner so the staged box can be
                # safely copied to the final sandbox location.
                if ($scmBoxName -eq 'gitea') {
                    & (Join-Path $boxRoot 'stop-gitea.ps1')
                }
                else {
                    if ($isRoot) {
                        & bash (Join-Path $boxRoot 'stop-forgejo.sh')
                    }
                    else {
                        & sudo bash (Join-Path $boxRoot 'stop-forgejo.sh')
                    }
                    if ($LASTEXITCODE -ne 0) {
                        throw "'stop-forgejo.sh' exited with code $($LASTEXITCODE)."
                    }
                }

                Write-Host "Source-control box '$scmBoxName' deployed successfully." -ForegroundColor Green
            }
            catch {
                # Drop the half-built box from the stage. The copy step below
                # mirrors the stage tree wholesale, so a partially deployed box
                # (binaries and data but no generated launcher) would otherwise be
                # published and only fail much later, at sandbox runtime, as a
                # confusing "box was not found" error.
                $partialBoxRemoved = $false
                if (Test-Path -LiteralPath $boxRoot) {
                    try {
                        Remove-Item `
                            -LiteralPath $boxRoot `
                            -Recurse `
                            -Force `
                            -ErrorAction Stop
                        $partialBoxRemoved = $true
                    }
                    catch {
                        $partialBoxRemoved = $false
                    }
                }

                $forgejoLogHint = ''
                if ($null -ne $forgejoLogPath -and (Test-Path -LiteralPath $forgejoLogPath)) {
                    $forgejoLogHint = " Deploy log: $forgejoLogPath"
                }

                $partialBoxHint = ''
                if ($partialBoxRemoved) {
                    $partialBoxHint = " The partially built '$scmBoxName' box was removed from the stage."
                }

                Write-Warning "Source-control subsystem deployment failed: $($_.Exception.Message). Continuing without $scmBoxName.$forgejoLogHint$partialBoxHint"
            }
            finally {
                Set-StrictMode -Version Latest
                $ErrorActionPreference = $previousErrorActionPreference
            }
        }
    }
}

# Remove existing sandbox directory if requested.
#
# Notes:
#   - SilentlyContinue avoids noise if the directory does not exist.
#   - LiteralPath avoids wildcard interpretation.
if ($Clean) {
    $ProgressPreference = 'SilentlyContinue'
    Remove-Item `
        -LiteralPath $sandboxDirectory `
        -Recurse `
        -Force `
        -ErrorAction SilentlyContinue
    $ProgressPreference = 'Continue'
}

# Ensure the sandbox root directory exists.
New-Item -ItemType Directory -Path $sandboxDirectory -Force | Out-Null

# Preflight: confirm the output volume can hold the staged sandbox so low-disk
# conditions fail with a clear message instead of a mid-copy "No space left on
# device" or a mis-staged box.
$stageSize = (Get-ChildItem -LiteralPath $stageDirectory -Recurse -Force -File |
    Measure-Object -Property Length -Sum).Sum
if ($null -eq $stageSize) { $stageSize = 0 }
$outputDrive = [System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($sandboxDirectory))
$stageSizeText = '{0:N1} GiB' -f ($stageSize / 1GB)
$freeSpaceText = '{0:N1} GiB' -f ($outputDrive.AvailableFreeSpace / 1GB)
if ($outputDrive.AvailableFreeSpace -lt $stageSize) {
    throw "Not enough free space on '$($outputDrive.Name)': the staged sandbox is $stageSizeText but the output volume only has $freeSpaceText."
}

# Resolve and normalize the stage root ONCE (important for performance).
#
# Notes:
#   - TrimEnd ensures consistent substring math later.
$stageRoot = (Resolve-Path $stageDirectory).Path.TrimEnd('\', '/')

# Copy directories before files so required empty runtime directories, such as
# PostgreSQL's pg_notify, survive publication.
$directories = Get-ChildItem -Path $stageDirectory -Recurse -Force -Directory

foreach ($directory in $directories) {
    $fullPath = (Resolve-Path $directory.FullName).Path

    if (-not $fullPath.StartsWith($stageRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Warning "Directory path is not under stage directory: $($fullPath)"
        continue
    }

    $relativePath = $fullPath.Substring($stageRoot.Length).TrimStart('\', '/')
    $destinationPath = Join-Path $sandboxDirectory $relativePath
    New-Item -ItemType Directory -Path $destinationPath -Force | Out-Null
}

# Get all FILES to copy (not directories), so progress can reach 100%.
#
# Notes:
#   - Using "*" ensures contents of the directory, not the directory itself.
#   - -File ensures we count/copy only files (no folders).
#   - -Force includes hidden/system files.
$items = Get-ChildItem -Path $stageDirectory -Recurse -Force -File
$total = $items.Count
$index = 0
$lastIndex = -1

foreach ($item in $items) {

    # Resolve full normalized path of the current file.
    # (Resolve-Path can be slower; keep it if you want canonical paths.)
    $fullPath = (Resolve-Path $item.FullName).Path

    # Safety check: ensure we only copy from inside stageRoot.
    if (-not $fullPath.StartsWith($stageRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Warning "Item path is not under stage directory: $($fullPath)"
        continue
    }

    # Build destination path while preserving the stageRoot-relative structure.
    $relativePath = $fullPath.Substring($stageRoot.Length).TrimStart('\', '/')
    $destinationPath = Join-Path $sandboxDirectory $relativePath

    # Ensure destination directory exists.
    $destDir = Split-Path $destinationPath -Parent
    if (-not (Test-Path $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }

    # Copy the file, then increment progress counter.
    Copy-Item -Path $item.FullName -Destination $destinationPath -Force
    $index++

    # Compute percent based on FILES completed.
    $percent = if ($total -gt 0) { [int](($index / $total) * 100) } else { 100 }

    # Update progress only when counter changes (cheap throttle).
    if ($index -ne $lastIndex) {
        Write-Progress `
            -Activity        "Copying files to sandbox" `
            -Status          "$($percent)% complete ($index/$total)" `
            -PercentComplete $percent
        $lastIndex = $index
    }
}

# Force a final 100% update so the UI always completes cleanly.
Write-Progress `
    -Activity        "Copying files to sandbox" `
    -Status          "100% complete ($total/$total)" `
    -PercentComplete 100 `
    -Completed

# Copy the macOS programs once more, each as one whole folder.
#
# Notes:
#   - A macOS program is a folder with symbolic links inside. The copy above works file by file and turns a link to a
#     folder into an empty folder, so the program cannot start and its signature is broken.
#   - 'cp -a' keeps the links. Programs inside another program travel with it.
if ($isMacOsTarget) {
    $copyCommand = Get-Command cp -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $macPrograms = @(
        Get-ChildItem -Path $stageRoot -Recurse -Force -Directory -Filter '*.app' |
            Where-Object { $_.Parent.FullName -notmatch '\.app([\\/]|$)' }
    )

    foreach ($macProgram in $macPrograms) {
        # Fail the publish rather than ship a program that cannot start.
        if ($null -eq $copyCommand) {
            throw "Copying '$($macProgram.Name)' failed: the 'cp' command was not found on PATH."
        }

        $relativePath = $macProgram.FullName.Substring($stageRoot.Length).TrimStart('\', '/')
        $destinationPath = Join-Path $sandboxDirectory $relativePath

        # Remove the broken copy first, because 'cp' otherwise puts the program inside it.
        Remove-Item -LiteralPath $destinationPath -Recurse -Force
        & $copyCommand.Source -a $macProgram.FullName $destinationPath

        if ($LASTEXITCODE -ne 0) {
            throw "Copying '$($macProgram.Name)' failed (exit code $($LASTEXITCODE))."
        }
    }
}

# Let Chrome's sandboxed processes read the published Chrome on Windows. Chrome
# runs its network service in an app sandbox (AppContainer) that can read only
# files granted to ALL APPLICATION PACKAGES (S-1-15-2-1) and ALL RESTRICTED
# APPLICATION PACKAGES (S-1-15-2-2). Chrome's own installer grants both, but
# Copy-Item above gives every file the permissions of its new parent folder, so
# without this grant the network service cannot start and Chrome 156 and later
# open every page blank. SIDs are used so the grant works in any Windows
# language; (OI)(CI) makes files added later inherit it.
if ($OperatingSystem -eq 'Windows') {
    $publishedChromeDirectory = [System.IO.Path]::Combine($sandboxDirectory, "browsers", "chrome")

    if (Test-Path -LiteralPath $publishedChromeDirectory -PathType Container) {
        Write-Host "Granting Chrome sandbox read access to '$($publishedChromeDirectory)'..." -ForegroundColor DarkGray

        $icaclsArguments = @(
            $publishedChromeDirectory,
            '/grant',
            '*S-1-15-2-1:(OI)(CI)(RX)',
            '*S-1-15-2-2:(OI)(CI)(RX)',
            '/T',
            '/C',
            '/Q'
        )
        & icacls @icaclsArguments | Out-Null

        # Fail the publish rather than ship a Chrome that cannot load any page.
        if ($LASTEXITCODE -ne 0) {
            throw "Chrome deployment failed: icacls could not grant sandbox read access to '$($publishedChromeDirectory)' (exit code $($LASTEXITCODE))."
        }
    }
}

# Allow the published sandbox's programs through Windows Firewall on a Windows host.
#
# Notes:
#   - Every sandbox version lives in its own folder, so without rules Windows asks to allow each program the first
#     time it listens, and an unanswered prompt covers the screen that UI automation drives.
#   - Set-SandboxFirewallRule.ps1 (published in bot-utilities/scripts) adds exact-path rules for the programs that
#     open ports, replaces the earlier rules of this folder and of the staging Gitea, and removes the rules of
#     sandbox folders that no longer exist.
#   - Changing firewall rules needs administrator rights; a publish that is not elevated starts the script
#     elevated, so Windows asks for one User Account Control consent.
#   - A declined consent or a failure only warns; set-firewall-rules.cmd in the sandbox root repeats the step.
$isWindowsHost = $env:OS -eq 'Windows_NT'

if ($OperatingSystem -eq 'Windows' -and $isWindowsHost) {
    $firewallScriptPath = [System.IO.Path]::Combine($sandboxDirectory, "bot-utilities", "scripts", "Set-SandboxFirewallRule.ps1")

    Write-Host "Adding Windows Firewall rules for the sandbox programs (Windows asks for administrator consent once)..." -ForegroundColor DarkGray

    try {
        $firewallSummary = & $firewallScriptPath -SandboxDirectory $sandboxDirectory -StageDirectory $stageDirectory
        $firewallProgramCount = @($firewallSummary.AddedPrograms).Count
        Write-Host "Windows Firewall: $($firewallProgramCount) program rules in '$($firewallSummary.Group)'; $($firewallSummary.RemovedRuleCount) earlier rules removed." -ForegroundColor Cyan
    }
    catch {
        Write-Warning "Windows Firewall rules were not added: $($_.Exception.Message)"
        Write-Warning "Windows may ask to allow sandbox programs. Run set-firewall-rules.cmd in '$($sandboxDirectory)' to add the rules."
    }
}

# Restore Linux ownership on the published sandbox. The subsystem boxes are
# built as the invoking non-root user (PostgreSQL refuses to run as root), but
# Copy-Item above does not preserve owners, so the copied tree would be owned
# by the (root) publisher and unusable at runtime by that user. Hand it back.
if ($OperatingSystem -ne 'Windows') {
    $idCommand = Get-Command id -CommandType Application -ErrorAction SilentlyContinue
    $isRootPublish = ($null -ne $idCommand)
    if ($isRootPublish) {
        $currentUid = (& id -u 2>$null)
        $isRootPublish = ($null -ne $currentUid -and "$currentUid".Trim() -eq '0')
    }

    if ($isRootPublish) {
        $sandboxOwner = Get-LinuxSubsystemRunAsUser
        if (-not [string]::IsNullOrWhiteSpace($sandboxOwner)) {
            Write-Host "Setting sandbox ownership for '$sandboxOwner'..." -ForegroundColor DarkGray
            & chown -R "${sandboxOwner}:${sandboxOwner}" $sandboxDirectory
        }
    }
}

# PostgreSQL requires its data directory to be 0700 (or 0750). initdb creates
# it 0700, but the copy above synthesizes directories with umask-derived modes
# (0755), and the ownership pass does not touch modes - so restore them. Files
# become 0600, directories 0700.
if ($OperatingSystem -ne 'Windows') {
    $chmodCommand = Get-Command chmod -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $publishedPostgresDataRoot = [System.IO.Path]::Combine(
        $sandboxDirectory,
        "litellm",
        "data",
        "postgresql"
    )
    if (
        $null -ne $chmodCommand -and
        (Test-Path -LiteralPath $publishedPostgresDataRoot -PathType Container)
    ) {
        Write-Host "Restoring PostgreSQL data directory permissions..." -ForegroundColor DarkGray
        & $chmodCommand -R 'u=rwX,go=' $publishedPostgresDataRoot
    }
}

# A staged PostgreSQL cluster is valid only if its required empty directories
# also reached the published sandbox.
$stagedPostgresData = [System.IO.Path]::Combine($stageDirectory, "litellm", "data", "postgresql")
$publishedPostgresData = [System.IO.Path]::Combine($sandboxDirectory, "litellm", "data", "postgresql")

if (Test-Path -LiteralPath (Join-Path $stagedPostgresData "PG_VERSION")) {
    $requiredPostgresDirectories = @(
        "pg_commit_ts",
        "pg_dynshmem",
        "pg_notify",
        "pg_replslot",
        "pg_serial",
        "pg_snapshots",
        "pg_stat_tmp",
        "pg_tblspc",
        "pg_twophase"
    )

    $missingPostgresDirectories = @(
        $requiredPostgresDirectories |
            Where-Object { -not (Test-Path -LiteralPath (Join-Path $publishedPostgresData $_) -PathType Container) }
    )

    if ($missingPostgresDirectories.Count -gt 0) {
        throw "Published PostgreSQL cluster is incomplete. Missing directories: $($missingPostgresDirectories -join ', ')."
    }
}

# A staged LiteLLM box is published only if its generated launcher reached the
# sandbox; a root-declined or otherwise failed build would otherwise ship an
# empty box that the root launcher cannot start.
$litellmLauncherName = if ($OperatingSystem -eq 'Windows') { 'start-litellm.cmd' } else { 'start-litellm.sh' }
$missingLiteLLMBoxFile = if (Test-Path -LiteralPath (Join-Path $sandboxDirectory 'litellm') -PathType Container) {
    @($litellmLauncherName) |
        Where-Object { -not (Test-Path -LiteralPath (Join-Path (Join-Path $sandboxDirectory 'litellm') $_) -PathType Leaf) } |
        Select-Object -First 1
}
if ($missingLiteLLMBoxFile) {
    throw "Published LiteLLM box is incomplete: 'litellm/$missingLiteLLMBoxFile' was not created. The box build likely failed."
}

$publishedRuntimeStatePath = [System.IO.Path]::Combine(
    $sandboxDirectory,
    "litellm",
    "state",
    "active-runtime.json")
if (Test-Path -LiteralPath $publishedRuntimeStatePath) {
    try {
        $publishedRuntimeState = Get-Content -LiteralPath $publishedRuntimeStatePath -Raw | ConvertFrom-Json
    }
    catch {
        throw "Published LiteLLM runtime state is invalid: $($_.Exception.Message)"
    }

    if ([string]::IsNullOrWhiteSpace([string]$publishedRuntimeState.active)) {
        throw "Published LiteLLM runtime state does not identify an active runtime."
    }

    $queryEngineName = if ($OperatingSystem -eq "Windows") { "query-engine.exe" } else { "query-engine" }
    $publishedQueryEnginePath = [System.IO.Path]::Combine(
        $sandboxDirectory,
        "litellm",
        "runtimes",
        [string]$publishedRuntimeState.active,
        "prisma",
        $queryEngineName)

    if (-not (Test-Path -LiteralPath $publishedQueryEnginePath -PathType Leaf)) {
        throw "Published LiteLLM Prisma query engine is missing: $publishedQueryEnginePath"
    }
}

# Ensure startup scripts are executable on Unix-like targets.
#
# Notes:
#   - Only relevant for Linux/MacOs bundles (.sh scripts in the sandbox root)
#   - Guarded so building a Linux sandbox on a Windows host does not hard-fail
if ($OperatingSystem -ne "Windows") {
    $chmod = Get-Command chmod -ErrorAction SilentlyContinue
    if ($chmod) {
        Get-ChildItem -Path $sandboxDirectory -Filter "*.sh" -Recurse -File | ForEach-Object {
            Write-Host "Setting execute permissions on script: '$($_.FullName)'" -ForegroundColor DarkGray
            chmod +x $_.FullName
        }

        Get-ChildItem -Path (Join-Path $sandboxDirectory "ai-agents/partitions") -Recurse -File |
            Where-Object { $_.Name -eq "opencode" -or $_.Name -eq "rg" } |
            ForEach-Object { chmod +x $_.FullName }
    }
    else {
        Write-Warning "chmod not found on PATH; skipping execute-permission step for .sh scripts."
    }
}

# Remove directory recursively.
#
# Notes:
#   - Suppresses noisy internal progress ("Removing X items") in PS7+.
#   - Uses -LiteralPath to avoid wildcard interpretation.
#   - -ErrorAction Stop ensures failures are caught by try/catch.
$ProgressPreference = 'SilentlyContinue'

try {
    Write-Host "Removing sandbox directory..." -ForegroundColor DarkGray
    Write-Host "Target: $baseDirectory" -ForegroundColor DarkGray

    Remove-Item `
        -LiteralPath $baseDirectory `
        -Recurse `
        -Force `
        -ErrorAction Stop

    # Success message
    Write-Host "Directory removed successfully." -ForegroundColor DarkGray
}
catch {
    # Provide meaningful warning with context.
    Write-Warning "Failed to remove directory: $($baseDirectory)"
    Write-Warning "Reason: $($_.Exception.Message)"
}
finally {
    # Always restore progress behavior to avoid global side effects.
    $ProgressPreference = 'Continue'
}

# Create or overwrite .env
$envFile = @"
G4_HUB_URI=$($HubUri)
G4_LICENSE_TOKEN=
G4_REGISTRATION_TIMEOUT=60
G4_WATCHDOG_INTERVAL=60

BOT_NAME=
BOT_VOLUME=$($BotVolume)

DRIVER_BINARIES=

# Bots only write output/ and errors/ files when these are True
SAVE_RESPONSE=True
SAVE_ERRORS=True
"@

$envFile | Set-Content -Path (Join-Path $sandboxDirectory ".env") -Encoding UTF8

# Mark progress as completed.
Write-Progress -Activity "Copying files to sandbox" -Completed

Write-Host ""
Write-Host "============================================================" -ForegroundColor DarkGray
Write-Host "   G4 Sandbox creation completed successfully"                -ForegroundColor Green
Write-Host "   Location: $($sandboxDirectory)"                            -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor DarkGray
Write-Host ""