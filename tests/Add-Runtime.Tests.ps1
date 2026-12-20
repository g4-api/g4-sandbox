# Pester tests for src/scripts-windows/add-runtime.cmd and src/scripts-linux/add-runtime.sh. They run in Windows
# PowerShell 5.1 with Pester 3.4 and later: assertions throw, because the legacy and the current Should syntax have no
# form in common. Each test builds a fixture sandbox with stub runtimes under TestDrive, runs a probe launcher that
# calls add-runtime the way the real launchers do, and reads back the environment the probe printed. The .sh tests run
# only when a Git for Windows bash is found next to git.

Describe 'add-runtime' {
    BeforeAll {
        $sourceFolder = Join-Path -Path $PSScriptRoot -ChildPath '..\src'
        $cmdScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-windows\add-runtime.cmd')).Path
        $shScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-linux\add-runtime.sh')).Path

        # Fails the current test with a message that names the expected and the actual value.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -ne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Creates a fixture sandbox whose folder name holds a space and parentheses, like 'C:\Program Files (x86)\...'.
        # Every stub starts with a shebang so a Git for Windows bash treats it as an executable file.
        function New-FixtureSandbox {
            param([string]$Name, [string[]]$StubFiles)

            $root = Join-Path -Path $TestDrive -ChildPath $Name
            New-Item -ItemType Directory -Path $root -Force | Out-Null

            foreach ($stubFile in $StubFiles) {
                $stubPath = Join-Path -Path $root -ChildPath $stubFile
                New-Item -ItemType Directory -Path (Split-Path -Path $stubPath -Parent) -Force | Out-Null
                [System.IO.File]::WriteAllText($stubPath, "#!/bin/sh`n")
            }

            return $root
        }

        # Reads 'NAME=value' lines printed by a probe into a hashtable.
        function ConvertTo-Environment {
            param([string[]]$Lines)

            $environment = @{}

            foreach ($line in $Lines) {
                $separator = $line.IndexOf('=')

                if ($separator -gt 0) {
                    $environment[$line.Substring(0, $separator)] = $line.Substring($separator + 1)
                }
            }

            return $environment
        }

        $windowsStubFiles = @(
            'runtime\jdk\bin\java.exe',
            'runtime\dotnet\dotnet.exe',
            'runtime\nodejs\node.exe',
            'runtime\git\cmd\git.exe',
            'runtime\android\platform-tools\adb.exe',
            'runtime\android\build-tools\37.0.0\aapt2.exe',
            'bot-utilities\curl\curl.exe'
        )

        # Runs add-runtime.cmd from a probe launcher that first sets stale values, like a machine with old SDKs.
        function Invoke-CmdProbe {
            param([string]$Root, [int]$CallCount = 1)

            Copy-Item -LiteralPath $cmdScriptPath -Destination (Join-Path -Path $Root -ChildPath 'add-runtime.cmd')
            $probeLines = @(
                '@echo off',
                'setlocal',
                'set "JAVA_HOME=E:\Binaries\jdk-21"',
                'set "ANDROID_HOME=D:\stale-sdk"',
                'set "PATH=C:\existing-tools;%PATH%"'
            )
            $probeLines += (1..$CallCount | ForEach-Object { 'call "%~dp0add-runtime.cmd"' })
            $probeLines += @(
                'echo JAVA_HOME=%JAVA_HOME%',
                'echo DOTNET_ROOT=%DOTNET_ROOT%',
                'echo ANDROID_HOME=%ANDROID_HOME%',
                'echo ANDROID_SDK_ROOT=%ANDROID_SDK_ROOT%',
                'echo PATH=%PATH%'
            )
            $probePath = Join-Path -Path $Root -ChildPath 'probe.cmd'
            [System.IO.File]::WriteAllText($probePath, (($probeLines -join "`r`n") + "`r`n"))

            return ConvertTo-Environment -Lines @(& cmd.exe /c "`"$probePath`"")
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
    }

    Context 'add-runtime.cmd' {
        It 'replaces stale values with the sandbox runtimes' {
            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) one' -StubFiles $windowsStubFiles

            # Act
            $environment = Invoke-CmdProbe -Root $root

            # Assert
            Assert-Equal "$root\runtime\jdk" $environment['JAVA_HOME'] 'JAVA_HOME names the sandbox JDK, not the stale one.'
            Assert-Equal "$root\runtime\dotnet" $environment['DOTNET_ROOT'] 'DOTNET_ROOT names the sandbox .NET.'
            Assert-Equal "$root\runtime\android" $environment['ANDROID_HOME'] 'ANDROID_HOME names the sandbox SDK, not the stale one.'
            Assert-Equal "$root\runtime\android" $environment['ANDROID_SDK_ROOT'] 'ANDROID_SDK_ROOT follows ANDROID_HOME.'
        }

        It 'puts the runtime folders at the front of PATH, in order, ahead of the caller folders' {
            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) two' -StubFiles $windowsStubFiles

            # Act
            $environment = Invoke-CmdProbe -Root $root
            $pathEntries = @($environment['PATH'] -split ';')

            # Assert
            $expectedFront = @(
                "$root\runtime\jdk\bin",
                "$root\runtime\dotnet",
                "$root\runtime\nodejs",
                "$root\runtime\git\cmd",
                "$root\runtime\android\platform-tools",
                "$root\runtime\android\build-tools\37.0.0",
                "$root\bot-utilities\curl",
                'C:\existing-tools'
            )

            for ($index = 0; $index -lt $expectedFront.Count; $index++) {
                Assert-Equal $expectedFront[$index] $pathEntries[$index] "PATH entry $index."
            }
        }

        It 'adds no duplicate PATH entries when called twice' {
            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) three' -StubFiles $windowsStubFiles

            # Act
            $environment = Invoke-CmdProbe -Root $root -CallCount 2
            $runtimeEntries = @(($environment['PATH'] -split ';') | Where-Object { $_ -like "$root*" })

            # Assert
            Assert-Equal 7 $runtimeEntries.Count 'Each sandbox folder appears once.'
        }

        It 'leaves the caller value alone for a runtime the sandbox does not ship' {
            # Arrange: a sandbox without the Android SDK and the JDK.
            $root = New-FixtureSandbox -Name 'box (x86) four' -StubFiles @('runtime\dotnet\dotnet.exe')

            # Act
            $environment = Invoke-CmdProbe -Root $root

            # Assert
            Assert-Equal 'E:\Binaries\jdk-21' $environment['JAVA_HOME'] 'No sandbox JDK, so the caller value stays.'
            Assert-Equal 'D:\stale-sdk' $environment['ANDROID_HOME'] 'No sandbox SDK, so the caller value stays.'
            Assert-Equal "$root\runtime\dotnet" $environment['DOTNET_ROOT'] 'The shipped runtime is still applied.'
        }

        It 'leaves the caller shell untouched when the caller uses setlocal' {
            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) five' -StubFiles $windowsStubFiles
            $before = $env:JAVA_HOME

            # Act
            Invoke-CmdProbe -Root $root | Out-Null

            # Assert
            Assert-Equal $before $env:JAVA_HOME 'The probe ran in its own process, so this session is unchanged.'
        }
    }

    Context 'add-runtime.sh' {
        $unixStubFiles = @(
            'runtime/jdk/bin/java',
            'runtime/dotnet/dotnet',
            'runtime/nodejs/bin/node',
            'runtime/android/platform-tools/adb',
            'runtime/android/build-tools/37.0.0/aapt2',
            'bot-utilities/curl/curl'
        )

        # Runs add-runtime.sh from a strict-mode probe, like the launchers do, with stale values set first.
        function Invoke-ShProbe {
            param([string]$Root, [int]$SourceCount = 1)

            Copy-Item -LiteralPath $shScriptPath -Destination (Join-Path -Path $Root -ChildPath 'add-runtime.sh')
            $probeLines = @(
                '#!/usr/bin/env bash',
                'set -euo pipefail',
                'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"',
                'export JAVA_HOME=/stale/jdk ANDROID_HOME=/stale/sdk',
                'export PATH="/existing-tools:$PATH"'
            )
            $probeLines += (1..$SourceCount | ForEach-Object { 'source "$SCRIPT_DIR/add-runtime.sh"' })
            $probeLines += @(
                'echo "JAVA_HOME=$JAVA_HOME"',
                'echo "DOTNET_ROOT=${DOTNET_ROOT-}"',
                'echo "ANDROID_HOME=$ANDROID_HOME"',
                'echo "ANDROID_SDK_ROOT=${ANDROID_SDK_ROOT-}"',
                'echo "PATH=$PATH"',
                'echo "LEAKED=$(declare -F | grep -c add_runtime || true)"'
            )
            $probePath = Join-Path -Path $Root -ChildPath 'probe.sh'
            [System.IO.File]::WriteAllText($probePath, (($probeLines -join "`n") + "`n"))

            return ConvertTo-Environment -Lines @(& $gitBashPath ($probePath -replace '\\', '/'))
        }

        It 'replaces stale values with the sandbox runtimes and leaves no helper behind' {
            if (-not $gitBashPath) { return }

            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) six' -StubFiles $unixStubFiles

            # Act
            $environment = Invoke-ShProbe -Root $root
            $suffix = $environment['JAVA_HOME']

            # Assert: the sandbox root is printed in the bash path form, so only the runtime part is compared.
            Assert-Equal $true ($environment['JAVA_HOME'] -like '*/runtime/jdk') 'JAVA_HOME names the sandbox JDK.'
            Assert-Equal $true ($environment['DOTNET_ROOT'] -like '*/runtime/dotnet') 'DOTNET_ROOT names the sandbox .NET.'
            Assert-Equal $true ($environment['ANDROID_HOME'] -like '*/runtime/android') 'ANDROID_HOME names the sandbox SDK.'
            Assert-Equal $environment['ANDROID_HOME'] $environment['ANDROID_SDK_ROOT'] 'ANDROID_SDK_ROOT follows ANDROID_HOME.'
            Assert-Equal '0' $environment['LEAKED'] "No add_runtime helper stays defined ($suffix)."
        }

        It 'puts the runtime folders at the front of PATH without duplicates when sourced twice' {
            if (-not $gitBashPath) { return }

            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) seven' -StubFiles $unixStubFiles

            # Act
            $environment = Invoke-ShProbe -Root $root -SourceCount 2
            $pathEntries = @($environment['PATH'] -split ':')

            # Assert
            $expectedTails = @('/runtime/jdk/bin', '/runtime/dotnet', '/runtime/nodejs/bin', '/runtime/android/platform-tools', '/runtime/android/build-tools/37.0.0', '/bot-utilities/curl')

            for ($index = 0; $index -lt $expectedTails.Count; $index++) {
                Assert-Equal $true ($pathEntries[$index] -like "*$($expectedTails[$index])") "PATH entry $index ends with $($expectedTails[$index])."
            }

            Assert-Equal '/existing-tools' $pathEntries[$expectedTails.Count] 'The caller folders follow the runtime folders.'
            Assert-Equal 1 @($pathEntries | Where-Object { $_ -like '*/runtime/jdk/bin' }).Count 'The JDK folder appears once.'
        }

        It 'leaves the caller value alone for a runtime the sandbox does not ship' {
            if (-not $gitBashPath) { return }

            # Arrange
            $root = New-FixtureSandbox -Name 'box (x86) eight' -StubFiles @('runtime/dotnet/dotnet')

            # Act
            $environment = Invoke-ShProbe -Root $root

            # Assert
            Assert-Equal '/stale/jdk' $environment['JAVA_HOME'] 'No sandbox JDK, so the caller value stays.'
            Assert-Equal '/stale/sdk' $environment['ANDROID_HOME'] 'No sandbox SDK, so the caller value stays.'
        }

        It 'refuses to run as a command' {
            if (-not $gitBashPath) { return }

            # Arrange / Act
            $output = @(& $gitBashPath ($shScriptPath -replace '\\', '/') 2>&1)
            $exitCode = $LASTEXITCODE

            # Assert
            Assert-Equal 2 $exitCode 'Running the library directly exits with 2.'
        }
    }
}
