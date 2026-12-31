# Pester tests for the start launchers in src/scripts-linux. They run in Windows PowerShell 5.1 with Pester 3.4 and
# later: assertions throw, because the legacy and the current Should syntax have no form in common. Each test copies the
# launchers into a fixture sandbox under TestDrive, whose programs are stubs that print how they were started. The tests
# need the bash of Git for Windows and fail without it, so a run that checked nothing never looks like a success.
# start-dev-environment.sh and start-vscode.sh open windows, so only their help and their argument check are covered.

Describe 'start launchers for Linux and macOS' {
    BeforeAll {
        $sourcePath = Join-Path -Path $PSScriptRoot -ChildPath '..\src\scripts-linux'
        $script:launcherFolder = (Resolve-Path -LiteralPath $sourcePath).Path

        # A program that prints its name, its folder, the .NET folder it was given and each argument, and ends with 7.
        # The .NET folder is cut to its last three parts, which name the fixture sandbox and not the caller's machine.
        $script:stubProgram = @'
#!/usr/bin/env bash
shared_runtime=$(cd "${DOTNET_ROOT:-/}" && pwd)
sandbox_folder=${shared_runtime%/runtime/dotnet}
printf '%s|%s|%s' "${0##*/}" "${PWD##*/}" "${sandbox_folder##*/}${shared_runtime#"$sandbox_folder"}"
printf '|%s' "$@"
exit 7
'@

        # The programs of the Chrome node. The hub and ChromeDriver note their arguments in a file, and run for three
        # seconds; they leave a second file only when nobody stops them before. The node waits until both have started,
        # prints what it was given, and ends with 9.
        $script:nodeProgram = @'
#!/usr/bin/env bash
if [[ " $* " == *' node '* ]]; then
    for _ in {1..100}; do
        [[ -s started.txt && -s ../drivers/chrome/started.txt ]] && break
        sleep 0.1
    done
    printf '%s|%s' "${PWD##*/}" "${DOTNET_ROOT:-}"
    printf '|%s' "$@"
    exit 9
fi
printf '%s' "$*" > started.txt
sleep 3
printf 'done' > finished.txt
'@

        # Fails the current test with a message that names the expected and the actual value. The comparison respects
        # upper and lower case, because file names on Linux do too.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -cne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Writes a script that bash can run: UTF-8 without a byte order mark, and LF line endings.
        function Write-ShellScript {
            param([string]$Path, [string]$Content)

            New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force | Out-Null
            [System.IO.File]::WriteAllText($Path, $Content.Replace("`r`n", "`n"))
        }

        # Creates a fixture sandbox whose folder name holds a space, with every launcher and a stub .NET runtime.
        function Initialize-FixtureSandbox {
            param([string]$Name)

            $sandboxPath = Join-Path -Path $TestDrive -ChildPath "$Name\my box"

            # Copy with LF line endings, because a Windows checkout can hold CRLF, which bash cannot run.
            foreach ($launcher in Get-ChildItem -LiteralPath $script:launcherFolder -Filter '*.sh') {
                $launcherPath = Join-Path -Path $sandboxPath -ChildPath $launcher.Name
                Write-ShellScript -Path $launcherPath -Content ([System.IO.File]::ReadAllText($launcher.FullName))
            }

            # Add the runtime that the launchers look for, so only the program itself is still missing.
            $runtimePath = Join-Path -Path $sandboxPath -ChildPath 'runtime\dotnet\dotnet'
            Write-ShellScript -Path $runtimePath -Content $script:stubProgram

            return $sandboxPath
        }

        # Adds a stub Java runtime and the file of the Selenium server to a fixture sandbox.
        function Add-SeleniumStub {
            param([string]$SandboxPath, [string]$JavaProgram)

            # Provide both files that the launchers check before they start Selenium.
            $javaPath = Join-Path -Path $SandboxPath -ChildPath 'runtime\jdk\bin\java'
            $serverPath = Join-Path -Path $SandboxPath -ChildPath 'selenium-grid\selenium-server.jar'
            Write-ShellScript -Path $javaPath -Content $JavaProgram
            Write-ShellScript -Path $serverPath -Content ''
        }

        # Reads a text file that a process has just written. Windows can hold such a file for a moment after the process
        # has ended, so a locked file is tried again for at most five seconds, and then fails the test.
        function Read-ReleasedText {
            param([string]$Path)

            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

            while ($true) {
                try {
                    return [System.IO.File]::ReadAllText($Path)
                }
                catch [System.IO.IOException] {
                    if ($stopwatch.Elapsed.TotalSeconds -ge 5) {
                        throw
                    }

                    Start-Sleep -Milliseconds 50
                }
            }
        }

        # Runs one launcher with bash, and returns its output and its errors as texts beside its exit code.
        function Invoke-Launcher {
            param([string]$SandboxPath, [string]$Name, [string[]]$ArgumentList = @())

            $launcherPath = (Join-Path -Path $SandboxPath -ChildPath $Name).Replace('\', '/')
            $errorPath = Join-Path -Path $SandboxPath -ChildPath "error-$([guid]::NewGuid().ToString('N')).txt"

            # Let bash write the errors to a file, because Windows PowerShell turns them into error records.
            $command = '"$0" "$@" 2>"$ERROR_FILE"'
            $previousErrorFile = $env:ERROR_FILE
            $env:ERROR_FILE = $errorPath.Replace('\', '/')

            # Give the launcher a stale value, which every launcher that loads add-runtime.sh has to replace.
            $previousRuntime = $env:DOTNET_ROOT
            $env:DOTNET_ROOT = $TestDrive

            # Give it the fixture as home folder, so no launcher can ever reach the one of the caller.
            $previousHome = $env:HOME
            $env:HOME = $SandboxPath

            # Windows PowerShell 5.1 passes quotes to a program without escaping them, so escape them here.
            $escapedCommand = $command.Replace('"', '\"')

            try {
                $output = & $script:gitBashPath -c $escapedCommand $launcherPath @ArgumentList
                $exitCode = $LASTEXITCODE
            }
            finally {
                $env:ERROR_FILE = $previousErrorFile
                $env:DOTNET_ROOT = $previousRuntime
                $env:HOME = $previousHome

                # The stubs end with 7 on purpose, so keep that code from becoming the result of the whole run.
                $global:LASTEXITCODE = 0
            }

            return [pscustomobject]@{
                Error = Read-ReleasedText -Path $errorPath
                ExitCode = $exitCode
                Output = $output -join "`n"
            }
        }

        # Finds the bash that ships with Git for Windows, and nothing else, so a WSL launcher is never picked up. Walk up
        # from git, because its folder differs: cmd, bin or ucrt64\bin, depending on who started PowerShell.
        $gitCommand = Get-Command -Name git -ErrorAction SilentlyContinue
        $script:gitBashPath = $null
        $searchFolder = ''

        if ($gitCommand) {
            $searchFolder = Split-Path -Path $gitCommand.Source -Parent
        }

        while ($searchFolder -and -not $script:gitBashPath) {
            $candidate = Join-Path -Path $searchFolder -ChildPath 'bin\bash.exe'

            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $script:gitBashPath = $candidate
            }

            $searchFolder = Split-Path -Path $searchFolder -Parent
        }

        if (-not $script:gitBashPath) {
            throw 'The bash of Git for Windows was not found, so the launchers cannot be tested.'
        }
    }

    It 'answers --help in every launcher without starting anything' {
        # Arrange: read the folder instead of a list, so a new launcher is covered from its first day.
        $sandboxPath = Initialize-FixtureSandbox -Name 'help'
        $launchers = @(Get-ChildItem -LiteralPath $sandboxPath -Filter 'start-*.sh')

        foreach ($launcher in $launchers) {
            # Act: ask for the help.
            $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $launcher.Name -ArgumentList '--help'

            # Assert: the usage is the first output, so no program ran before it.
            $isUsageShown = $result.Output.StartsWith("Usage: ./$($launcher.Name)")
            Assert-Equal 0 $result.ExitCode "$($launcher.Name) --help succeeds."
            Assert-Equal $true $isUsageShown "$($launcher.Name) shows its usage."
        }

        # Assert: the folder held launchers, so the loop checked something.
        Assert-Equal $true ($launchers.Count -gt 0) 'The fixture holds launchers.'
    }

    It 'rejects an unknown option in every launcher that does not forward its arguments' {
        # Arrange: leave out the launchers whose arguments belong to the program they start.
        $sandboxPath = Initialize-FixtureSandbox -Name 'unknown'
        $forwardingLaunchers = @('start-appium.sh', 'start-forgejo.sh', 'start-litellm.sh')
        $launchers = @(Get-ChildItem -LiteralPath $sandboxPath -Filter 'start-*.sh' |
            Where-Object { $forwardingLaunchers -notcontains $_.Name })

        foreach ($launcher in $launchers) {
            # Act: pass an option that no launcher knows.
            $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $launcher.Name -ArgumentList '--bogus'

            # Assert: the launcher names the mistake and stops with the usage code.
            Assert-Equal 2 $result.ExitCode "$($launcher.Name) reports a usage error."
            Assert-Equal $true $result.Error.Contains('--bogus') "$($launcher.Name) names the option."
        }

        # Assert: the folder held launchers, so the loop checked something.
        Assert-Equal $true ($launchers.Count -gt 0) 'The fixture holds launchers.'
    }

    It 'starts <Program> from its folder, returns its exit code, and reports a missing part' -TestCases @(
        @{
            Launcher = 'start-android-recorder.sh'
            Folder = 'bot-utilities\android-recorder-x64'
            Program = 'G4.Recorders.Android.dll'
        }
        @{
            Launcher = 'start-chromium-recorder.sh'
            Folder = 'bot-utilities\chromium-recorder-x64'
            Program = 'G4.Recorders.Chromium.dll'
        }
        @{
            Launcher = 'start-hub.sh'
            Folder = 'g4-hub'
            Program = 'G4.Services.Hub.dll'
        }
        @{
            Launcher = 'start-swing-driver-server.sh'
            Folder = 'drivers\swing-driver-server'
            Program = 'Swing.DriverServer.dll'
        }
        @{
            Launcher = 'start-swing-recorder.sh'
            Folder = 'bot-utilities\swing-recorder-x64'
            Program = 'G4.Recorders.Swing.dll'
        }
    ) {
        param([string]$Launcher, [string]$Folder, [string]$Program)

        # Arrange: a sandbox that has the runtime, but not the program yet.
        $sandboxPath = Initialize-FixtureSandbox -Name $Launcher
        $programPath = Join-Path -Path $sandboxPath -ChildPath "$Folder\$Program"

        # Act: start it without the program, then with it, then without the runtime.
        $missingResult = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher
        Write-ShellScript -Path $programPath -Content ''
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher
        Remove-Item -LiteralPath (Join-Path -Path $sandboxPath -ChildPath 'runtime\dotnet\dotnet')
        $noRuntimeResult = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher

        # Assert: the launcher reports a missing part itself, and otherwise hands over completely.
        $expectedOutput = "dotnet|$(Split-Path -Path $Folder -Leaf)|my box/runtime/dotnet|$Program"
        Assert-Equal 1 $missingResult.ExitCode 'A missing program is an error of the launcher.'
        Assert-Equal $true $missingResult.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 1 $noRuntimeResult.ExitCode 'A missing runtime is an error of the launcher.'
        Assert-Equal $true $noRuntimeResult.Error.StartsWith('[ERROR]') 'The launcher names the missing runtime.'
        Assert-Equal 7 $result.ExitCode 'The exit code belongs to the program.'
        Assert-Equal $expectedOutput $result.Output 'The program runs from its own folder with the sandbox runtime.'
    }

    It 'starts the <Title>, returns its exit code, and reports a missing program' -TestCases @(
        @{
            Title = 'Swing Inspector on Linux'
            Launcher = 'start-swing-inspector.sh'
            Folder = 'swing-inspector-x64'
            Program = 'g4-swing-inspector'
        }
        @{
            Title = 'Swing Inspector on macOS'
            Launcher = 'start-swing-inspector.sh'
            Folder = 'swing-inspector-x64'
            Program = 'G4 Swing Inspector.app\Contents\MacOS\G4 Swing Inspector'
        }
        @{
            Title = 'Test Wright application'
            Launcher = 'start-test-wright.sh'
            Folder = 'g4-test-wright'
            Program = 'g4-test-wright'
        }
    ) {
        param([string]$Title, [string]$Launcher, [string]$Folder, [string]$Program)

        # Arrange: a sandbox without the program.
        $sandboxPath = Initialize-FixtureSandbox -Name $Title
        $programPath = Join-Path -Path $sandboxPath -ChildPath "bot-utilities\$Folder\$Program"

        # Act: start it without the program, then with it.
        $missingResult = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher
        Write-ShellScript -Path $programPath -Content $script:stubProgram
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher

        # Assert: every layout runs from the folder of its program.
        $expectedOutput = "$(Split-Path -Path $Program -Leaf)|$Folder|my box/runtime/dotnet|"
        Assert-Equal 1 $missingResult.ExitCode 'A missing program is an error of the launcher.'
        Assert-Equal $true $missingResult.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 7 $result.ExitCode 'The exit code belongs to the program.'
        Assert-Equal $expectedOutput $result.Output 'The program runs from its own folder with the sandbox runtime.'
    }

    It 'starts the Selenium hub on the given address, and reports a missing server' {
        # Arrange: a sandbox without Selenium.
        $sandboxPath = Initialize-FixtureSandbox -Name 'grid'

        # Act: start it without Selenium, then with it.
        $missingResult = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-grid-hub.sh'
        Add-SeleniumStub -SandboxPath $sandboxPath -JavaProgram $script:stubProgram
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-grid-hub.sh' -ArgumentList @('myhost', '4545')

        # Assert: Selenium receives the address, and its exit code comes back.
        $isStartedInFolder = $result.Output.StartsWith('java|selenium-grid|my box/runtime/dotnet|')
        $isAddressUsed = $result.Output.EndsWith('selenium-server.jar|hub|--host|myhost|--port|4545')
        Assert-Equal 1 $missingResult.ExitCode 'A missing Selenium is an error of the launcher.'
        Assert-Equal $true $missingResult.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 7 $result.ExitCode 'The exit code belongs to the hub.'
        Assert-Equal $true $isStartedInFolder 'Selenium runs from its folder with the sandbox runtime.'
        Assert-Equal $true $isAddressUsed "The hub listens on the given address; it got '$($result.Output)'."
    }

    It 'starts nothing when the settings of the Chrome node are missing' {
        # Arrange: Selenium and ChromeDriver, but not the settings of the node.
        $sandboxPath = Initialize-FixtureSandbox -Name 'node-settings'
        $driverPath = Join-Path -Path $sandboxPath -ChildPath 'drivers\chrome\chromedriver'
        Add-SeleniumStub -SandboxPath $sandboxPath -JavaProgram $script:nodeProgram
        Write-ShellScript -Path $driverPath -Content $script:nodeProgram

        # Act: start it.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-chrome-node.sh'

        # Assert: the launcher reports the problem, and no program left the file that it writes first.
        $startedFiles = @(Get-ChildItem -LiteralPath $sandboxPath -Filter 'started.txt' -Recurse)
        Assert-Equal 1 $result.ExitCode 'Missing settings are an error of the launcher.'
        Assert-Equal $true $result.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 0 $startedFiles.Count 'Nothing was started.'
    }

    It 'starts the hub, ChromeDriver and the Chrome node, and stops the others when the node ends' {
        # Arrange: a sandbox with all parts.
        $sandboxPath = Initialize-FixtureSandbox -Name 'node'
        $hubFolder = Join-Path -Path $sandboxPath -ChildPath 'selenium-grid'
        $driverFolder = Join-Path -Path $sandboxPath -ChildPath 'drivers\chrome'
        Add-SeleniumStub -SandboxPath $sandboxPath -JavaProgram $script:nodeProgram
        Write-ShellScript -Path (Join-Path -Path $hubFolder -ChildPath 'configurations\chrome-node.toml') -Content ''
        Write-ShellScript -Path (Join-Path -Path $driverFolder -ChildPath 'chromedriver') -Content $script:nodeProgram

        # Act: start it, then wait longer than the hub and ChromeDriver run, so a file of a program that was left behind
        # has time to appear.
        $argumentList = @('http://h:1', '5999')
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-chrome-node.sh' -ArgumentList $argumentList
        Start-Sleep -Seconds 4

        # Assert: both background programs started with their arguments, each in its own folder.
        $hubArguments = Read-ReleasedText -Path (Join-Path -Path $hubFolder -ChildPath 'started.txt')
        $driverArguments = Read-ReleasedText -Path (Join-Path -Path $driverFolder -ChildPath 'started.txt')
        $isHubCorrect = $hubArguments.EndsWith('/selenium-server.jar hub --session-request-timeout 42300')
        Assert-Equal $true $isHubCorrect "The hub gets its arguments; it got '$hubArguments'."
        Assert-Equal '--port=9513' $driverArguments 'ChromeDriver listens on the port that the settings name.'

        # Assert: the node gets the sandbox runtime, the given hub and port, and its settings.
        $nodePattern = '^selenium-grid\|[^|]*/my box/runtime/dotnet\|-jar\|[^|]*/selenium-server\.jar\|node' +
            '\|--hub\|http://h:1\|--config\|[^|]*/configurations/chrome-node\.toml\|--port\|5999$'
        Assert-Equal $true ($result.Output -cmatch $nodePattern) "The node is complete; it got '$($result.Output)'."

        # Assert: the node decides the exit code, and nothing runs on after it.
        $finishedFiles = @(Get-ChildItem -LiteralPath $sandboxPath -Filter 'finished.txt' -Recurse)
        Assert-Equal 9 $result.ExitCode 'The exit code belongs to the node.'
        Assert-Equal 0 $finishedFiles.Count 'The hub and ChromeDriver were stopped with the node.'
    }

    It 'passes every argument of <Launcher> on unchanged, and reports a missing program' -TestCases @(
        @{
            Launcher = 'start-appium.sh'
            IsRuntimeUsed = $true
            Program = 'runtime\nodejs\bin\node'
            Files = @('runtime\nodejs\lib\node_modules\appium\index.js')
        }
        @{
            Launcher = 'start-forgejo.sh'
            IsRuntimeUsed = $false
            Program = 'forgejo\start-forgejo.sh'
            Files = @(
                'forgejo\bin\forgejo'
                'forgejo\custom\conf\app.ini'
                'forgejo\data\forgejo.db'
                'forgejo\runner\forgejo-runner'
            )
        }
        @{
            Launcher = 'start-litellm.sh'
            IsRuntimeUsed = $false
            Program = 'litellm\start-litellm.sh'
            Files = @()
        }
    ) {
        param([string]$Launcher, [bool]$IsRuntimeUsed, [string]$Program, [string[]]$Files)

        # Arrange: a sandbox without the program.
        $sandboxPath = Initialize-FixtureSandbox -Name $Launcher
        $argumentList = @('--port', '4724', '--log', 'my log.txt')

        # Act: start it without the program, then with it and with a value that holds a space.
        $missingResult = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher -ArgumentList $argumentList
        Write-ShellScript -Path (Join-Path -Path $sandboxPath -ChildPath $Program) -Content $script:stubProgram

        foreach ($file in $Files) {
            Write-ShellScript -Path (Join-Path -Path $sandboxPath -ChildPath $file) -Content ''
        }

        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher -ArgumentList $argumentList

        # Assert: the value with the space is still one argument. The Forgejo and LiteLLM boxes bring their own programs,
        # so only Appium gets the runtime of the sandbox.
        $hasSandboxRuntime = $result.Output.Contains('|my box/runtime/dotnet|')
        $areArgumentsKept = $result.Output.EndsWith('|--port|4724|--log|my log.txt')
        Assert-Equal 1 $missingResult.ExitCode 'A missing program is an error of the launcher.'
        Assert-Equal $true $missingResult.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 7 $result.ExitCode 'The exit code belongs to the program.'
        Assert-Equal $IsRuntimeUsed $hasSandboxRuntime 'Only Appium runs with the sandbox runtime.'
        Assert-Equal $true $areArgumentsKept "The program receives the arguments; it got '$($result.Output)'."
    }
}
