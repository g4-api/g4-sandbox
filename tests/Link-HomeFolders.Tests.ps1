# Pester tests for src/scripts-windows/link-home-folders.cmd and src/scripts-linux/link-home-folders.sh. They run in
# Windows PowerShell 5.1 with Pester 3.4 and later: assertions throw, because the legacy and the current Should syntax
# have no form in common. Each test builds a fixture sandbox and a fixture user profile under TestDrive, runs a probe
# that sets USERPROFILE (or HOME) to the fixture profile and calls the helper the way start-vscode does, and then
# inspects the links. The .sh tests run only when a Git for Windows bash is found next to git and can create symbolic
# links (Windows needs developer mode for that).

Describe 'link-home-folders' {
    BeforeAll {
        $sourceFolder = Join-Path -Path $PSScriptRoot -ChildPath '..\src'
        $cmdScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-windows\link-home-folders.cmd')).Path
        $shScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-linux\link-home-folders.sh')).Path
        $folderName = '.vscode-csharp-dev-tools'

        # Fails the current test with a message that names the expected and the actual value.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -ne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Creates a fixture sandbox (with or without the VS Code data folder) and an empty fixture profile. The
        # sandbox folder name holds a space and parentheses, like 'C:\Program Files (x86)\...'.
        function Initialize-FixtureHome {
            param([string]$Name, [switch]$WithoutVsCode)

            $root = Join-Path -Path $TestDrive -ChildPath $Name
            $sandboxPath = Join-Path -Path $root -ChildPath 'box (x86)'
            $profilePath = Join-Path -Path $root -ChildPath 'profile'
            New-Item -ItemType Directory -Path $sandboxPath, $profilePath -Force | Out-Null

            if (-not $WithoutVsCode) {
                New-Item -ItemType Directory -Path (Join-Path $sandboxPath 'bot-utilities\vs-code\data') -Force | Out-Null
            }

            return [pscustomobject]@{
                LinkPath = Join-Path -Path $profilePath -ChildPath $folderName
                ProfilePath = $profilePath
                SandboxPath = $sandboxPath
                TargetPath = Join-Path -Path $sandboxPath -ChildPath "bot-utilities\vs-code\data\home\$folderName"
            }
        }

        # Tells whether a path is a junction or symbolic link.
        function Test-LinkPath {
            param([string]$Path)

            if (-not (Test-Path -LiteralPath $Path)) {
                return $false
            }

            return [bool]((Get-Item -LiteralPath $Path -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        }

        # Removes a link without touching what it points at.
        function Clear-LinkPath {
            param([string]$Path)

            if (Test-LinkPath -Path $Path) {
                & cmd.exe /c rmdir "`"$Path`"" | Out-Null
            }
        }

        # Runs link-home-folders.cmd from a probe that points USERPROFILE at the fixture profile.
        function Invoke-CmdProbe {
            param($Fixture)

            Copy-Item -LiteralPath $cmdScriptPath -Destination (Join-Path -Path $Fixture.SandboxPath -ChildPath 'link-home-folders.cmd')
            $probeLines = @(
                '@echo off',
                'setlocal',
                "set `"USERPROFILE=$($Fixture.ProfilePath)`"",
                'call "%~dp0link-home-folders.cmd"',
                'echo LEAK=[%G4_LINK%][%G4_TARGET%][%G4_HOME_LINK_ROOT%][%G4_CURRENT%]'
            )
            $probePath = Join-Path -Path $Fixture.SandboxPath -ChildPath 'probe.cmd'
            [System.IO.File]::WriteAllText($probePath, (($probeLines -join "`r`n") + "`r`n"))

            return @(& cmd.exe /c "`"$probePath`"")
        }

        # Finds the bash that ships with Git for Windows, and nothing else, so a WSL launcher is never picked up.
        $gitCommand = Get-Command -Name git -ErrorAction SilentlyContinue
        $gitBashPath = $null

        if ($gitCommand) {
            $candidate = Join-Path -Path (Split-Path -Path (Split-Path -Path $gitCommand.Source -Parent) -Parent) -ChildPath 'bin\bash.exe'

            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $gitBashPath = $candidate
            }
        }

        # Runs link-home-folders.sh from a probe that points HOME at the fixture profile; returns $null when this
        # machine cannot create symbolic links, so the test can stop quietly.
        function Invoke-ShProbe {
            param($Fixture)

            Copy-Item -LiteralPath $shScriptPath -Destination (Join-Path -Path $Fixture.SandboxPath -ChildPath 'link-home-folders.sh')
            $probeLines = @(
                '#!/usr/bin/env bash',
                'set -euo pipefail',
                'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"',
                "export HOME='$($Fixture.ProfilePath -replace '\\', '/')'",
                'source "$SCRIPT_DIR/link-home-folders.sh"',
                'echo "HELPERS=$(declare -F | grep -c link_home || true)"'
            )
            $probePath = Join-Path -Path $Fixture.SandboxPath -ChildPath 'probe.sh'
            [System.IO.File]::WriteAllText($probePath, (($probeLines -join "`n") + "`n"))

            $previousMsys = $env:MSYS
            $env:MSYS = 'winsymlinks:nativestrict'

            try {
                return @(& $gitBashPath ($probePath -replace '\\', '/') 2>&1)
            }
            finally {
                $env:MSYS = $previousMsys
            }
        }
    }

    Context 'link-home-folders.cmd' {
        It 'links the profile folder into the sandbox and what is written through the link lands there' {
            # Arrange
            $fixture = Initialize-FixtureHome -Name 'cmd-create'

            # Act
            $output = Invoke-CmdProbe -Fixture $fixture
            Set-Content -LiteralPath (Join-Path $fixture.LinkPath 'written.txt') -Value 'x'

            # Assert
            Assert-Equal $true (Test-LinkPath -Path $fixture.LinkPath) 'The profile folder is a link.'
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $fixture.TargetPath 'written.txt')) 'The file landed in the sandbox.'
            Assert-Equal 'LEAK=[][][][]' ($output | Select-Object -Last 1) 'The helper clears its variables.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'moves the content of a real profile folder into the sandbox and links it' {
            # Arrange: a debugger installed by an earlier online run.
            $fixture = Initialize-FixtureHome -Name 'cmd-migrate'
            New-Item -ItemType Directory -Path (Join-Path $fixture.LinkPath 'debuggers\vscode') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $fixture.LinkPath 'debuggers\vscode\clrdbg.exe') -Value 'debugger'

            # Act
            Invoke-CmdProbe -Fixture $fixture | Out-Null

            # Assert
            Assert-Equal $true (Test-LinkPath -Path $fixture.LinkPath) 'The profile folder is now a link.'
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $fixture.TargetPath 'debuggers\vscode\clrdbg.exe')) 'The debugger moved into the sandbox.'
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $fixture.LinkPath 'debuggers\vscode\clrdbg.exe')) 'The debugger is still reachable at its old path.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'points a link to another sandbox at this one and leaves the other sandbox alone' {
            # Arrange
            $fixture = Initialize-FixtureHome -Name 'cmd-retarget'
            $otherPath = Join-Path -Path $fixture.ProfilePath -ChildPath 'other-sandbox'
            New-Item -ItemType Directory -Path $otherPath | Out-Null
            Set-Content -LiteralPath (Join-Path $otherPath 'keep.txt') -Value 'x'
            & cmd.exe /c mklink /J "`"$($fixture.LinkPath)`"" "`"$otherPath`"" | Out-Null

            # Act
            Invoke-CmdProbe -Fixture $fixture | Out-Null

            # Assert
            Assert-Equal $fixture.TargetPath (Get-Item -LiteralPath $fixture.LinkPath -Force).Target 'The link points at this sandbox.'
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $otherPath 'keep.txt')) 'The other sandbox keeps its files.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'leaves a link that already points at the sandbox untouched' {
            # Arrange
            $fixture = Initialize-FixtureHome -Name 'cmd-idempotent'
            Invoke-CmdProbe -Fixture $fixture | Out-Null
            $created = (Get-Item -LiteralPath $fixture.LinkPath -Force).CreationTimeUtc
            Start-Sleep -Milliseconds 1100

            # Act
            Invoke-CmdProbe -Fixture $fixture | Out-Null

            # Assert
            Assert-Equal $created (Get-Item -LiteralPath $fixture.LinkPath -Force).CreationTimeUtc 'The link was not re-created.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'does nothing for a sandbox published without VS Code' {
            # Arrange
            $fixture = Initialize-FixtureHome -Name 'cmd-no-vscode' -WithoutVsCode

            # Act
            Invoke-CmdProbe -Fixture $fixture | Out-Null

            # Assert
            Assert-Equal $false (Test-Path -LiteralPath $fixture.LinkPath) 'No link and no folder are created.'
        }
    }

    Context 'link-home-folders.sh' {
        It 'links the home folder into the sandbox and leaves no helper behind' {
            if (-not $gitBashPath) { return }

            # Arrange
            $fixture = Initialize-FixtureHome -Name 'sh-create'

            # Act
            $output = Invoke-ShProbe -Fixture $fixture

            # Assert: stop quietly when this machine cannot create symbolic links.
            if (-not (Test-LinkPath -Path $fixture.LinkPath)) { return }

            Assert-Equal $true (Test-Path -LiteralPath $fixture.TargetPath) 'The sandbox side exists.'
            Assert-Equal 'HELPERS=0' ($output | Select-Object -Last 1) 'No helper function stays defined.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'moves the content of a real home folder into the sandbox and links it' {
            if (-not $gitBashPath) { return }

            # Arrange
            $fixture = Initialize-FixtureHome -Name 'sh-migrate'
            New-Item -ItemType Directory -Path (Join-Path $fixture.LinkPath 'debuggers\vscode') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $fixture.LinkPath 'debuggers\vscode\clrdbg') -Value 'debugger'
            Set-Content -LiteralPath (Join-Path $fixture.LinkPath '.hidden') -Value 'x'

            # Act
            Invoke-ShProbe -Fixture $fixture | Out-Null

            # Assert: stop quietly when this machine cannot create symbolic links.
            if (-not (Test-LinkPath -Path $fixture.LinkPath)) { return }

            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $fixture.TargetPath 'debuggers\vscode\clrdbg')) 'The debugger moved into the sandbox.'
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $fixture.TargetPath '.hidden')) 'A hidden entry moved too.'
            Clear-LinkPath -Path $fixture.LinkPath
        }

        It 'does nothing for a sandbox published without VS Code' {
            if (-not $gitBashPath) { return }

            # Arrange
            $fixture = Initialize-FixtureHome -Name 'sh-no-vscode' -WithoutVsCode

            # Act
            Invoke-ShProbe -Fixture $fixture | Out-Null

            # Assert
            Assert-Equal $false (Test-Path -LiteralPath $fixture.LinkPath) 'No link and no folder are created.'
        }

        It 'refuses to run as a command' {
            if (-not $gitBashPath) { return }

            # Arrange and Act
            & $gitBashPath ($shScriptPath -replace '\\', '/') 2>&1 | Out-Null

            # Assert
            Assert-Equal 2 $LASTEXITCODE 'Running the library directly exits with 2.'
        }
    }
}
