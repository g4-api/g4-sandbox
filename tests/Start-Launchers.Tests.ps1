# Pester tests for the start launchers in src/scripts-linux. They run in Windows PowerShell 5.1 with Pester 3.4 and
# later: assertions throw, because the legacy and the current Should syntax have no form in common. Each test copies the
# launchers into a fixture sandbox under TestDrive, whose programs are stubs that print how they were started. The tests
# need the bash of Git for Windows and fail without it, so a run that checked nothing never looks like a success.
# The programs that open windows, VS Code and the terminals, are stubs too.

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

        # Creates an extension package like the ones the sandbox ships. Its package.json is one line and also holds the
        # name and the version of something else, which a launcher must not mistake for the ones of the extension.
        function Write-ExtensionPackage {
            param([string]$FolderPath, [string]$Name, [string]$Version)

            Add-Type -AssemblyName System.IO.Compression.FileSystem
            New-Item -ItemType Directory -Path $FolderPath -Force | Out-Null

            $identity = "<Identity Language=`"en-US`" Id=`"$Name`" Version=`"$Version`" Publisher=`"acme`" />"
            $nestedPart = '"contributes":{"views":[{"name":"wrong","version":"0.0.1"}]}'
            $ownPart = "`"name`":`"$Name`",`"version`":`"$Version`",`"publisher`":`"acme`""
            $entries = @{
                'extension.vsixmanifest' = "<PackageManifest><Metadata>$identity</Metadata></PackageManifest>"
                'extension/package.json' = "{$ownPart,$nestedPart}"
            }
            $packagePath = Join-Path -Path $FolderPath -ChildPath "acme.$Name.vsix"
            $archive = [System.IO.Compression.ZipFile]::Open($packagePath, 'Create')

            # Close the archive also after an error, because an open one keeps the fixture from being deleted.
            try {
                foreach ($entryName in $entries.Keys) {
                    $stream = $archive.CreateEntry($entryName).Open()
                    $writer = New-Object -TypeName System.IO.StreamWriter -ArgumentList $stream
                    $writer.Write($entries[$entryName])
                    $writer.Dispose()
                }
            }
            finally {
                $archive.Dispose()
            }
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
            param([string]$SandboxPath, [string]$Name, [string[]]$ArgumentList = @(), [hashtable]$Environment = @{})

            $launcherPath = (Join-Path -Path $SandboxPath -ChildPath $Name).Replace('\', '/')
            $errorPath = Join-Path -Path $SandboxPath -ChildPath "error-$([guid]::NewGuid().ToString('N')).txt"

            # Let bash write the errors to a file, because Windows PowerShell turns them into error records.
            $command = '"$0" "$@" 2>"$ERROR_FILE"'
            $variables = @{ ERROR_FILE = $errorPath.Replace('\', '/') }

            # Give the launcher a stale value, which every launcher that loads add-runtime.sh has to replace.
            $variables.DOTNET_ROOT = "$TestDrive"

            # Give it the fixture as home folder, so no launcher can ever reach the one of the caller.
            $variables.HOME = $SandboxPath

            # Take the values of the test last, so a test can replace each of them.
            foreach ($variableName in $Environment.Keys) {
                $variables[$variableName] = $Environment[$variableName]
            }

            # Remember the values of the caller before they change, so the test leaves no trace.
            $previousVariables = @{}

            foreach ($variableName in $variables.Keys) {
                $previousVariables[$variableName] = [Environment]::GetEnvironmentVariable($variableName)
            }

            # Windows PowerShell 5.1 passes quotes to a program without escaping them, so escape them here.
            $escapedCommand = $command.Replace('"', '\"')

            try {
                foreach ($variableName in $variables.Keys) {
                    [Environment]::SetEnvironmentVariable($variableName, $variables[$variableName])
                }

                $output = & $script:gitBashPath -c $escapedCommand $launcherPath @ArgumentList
                $exitCode = $LASTEXITCODE
            }
            finally {
                foreach ($variableName in $previousVariables.Keys) {
                    [Environment]::SetEnvironmentVariable($variableName, $previousVariables[$variableName])
                }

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

        # Assert: the value with the space is still one argument. The Forgejo and LiteLLM launchers do not load
        # add-runtime.sh, so only Appium gets the .NET runtime of the sandbox.
        $hasSandboxRuntime = $result.Output.Contains('|my box/runtime/dotnet|')
        $areArgumentsKept = $result.Output.EndsWith('|--port|4724|--log|my log.txt')
        Assert-Equal 1 $missingResult.ExitCode 'A missing program is an error of the launcher.'
        Assert-Equal $true $missingResult.Error.StartsWith('[ERROR]') 'The launcher says what is missing.'
        Assert-Equal 7 $result.ExitCode 'The exit code belongs to the program.'
        Assert-Equal $IsRuntimeUsed $hasSandboxRuntime 'Only Appium runs with the sandbox runtime.'
        Assert-Equal $true $areArgumentsKept "The program receives the arguments; it got '$($result.Output)'."
    }

    It 'rejects the arguments "<ArgumentText>" of <Launcher> before anything starts' -TestCases @(
        @{
            Launcher = 'start-chrome-node.sh'
            ArgumentText = 'http://h:1 port'
        }
        @{
            Launcher = 'start-grid-hub.sh'
            ArgumentText = 'myhost 4545 surplus'
        }
    ) {
        param([string]$Launcher, [string]$ArgumentText)

        # Arrange: a sandbox with every part that the launchers check, so only the arguments are wrong.
        $sandboxPath = Initialize-FixtureSandbox -Name "arguments-$Launcher"
        $settingsPath = Join-Path -Path $sandboxPath -ChildPath 'selenium-grid\configurations\chrome-node.toml'
        $driverPath = Join-Path -Path $sandboxPath -ChildPath 'drivers\chrome\chromedriver'
        Add-SeleniumStub -SandboxPath $sandboxPath -JavaProgram $script:stubProgram
        Write-ShellScript -Path $settingsPath -Content ''
        Write-ShellScript -Path $driverPath -Content $script:stubProgram

        # Act: start it with the wrong arguments.
        $argumentList = $ArgumentText.Split(' ')
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name $Launcher -ArgumentList $argumentList

        # Assert: the launcher stops with the usage code and starts nothing.
        Assert-Equal 2 $result.ExitCode 'Wrong arguments are a usage error.'
        Assert-Equal $true $result.Error.StartsWith('[ERROR]') 'The launcher names the mistake.'
        Assert-Equal '' $result.Output 'No program ran.'
    }

    It 'names the missing part of an incomplete Forgejo box' {
        # Arrange: a box that has its launcher, but not its database.
        $sandboxPath = Initialize-FixtureSandbox -Name 'forgejo-incomplete'
        $boxPath = Join-Path -Path $sandboxPath -ChildPath 'forgejo'
        Write-ShellScript -Path (Join-Path -Path $boxPath -ChildPath 'start-forgejo.sh') -Content $script:stubProgram
        Write-ShellScript -Path (Join-Path -Path $boxPath -ChildPath 'bin\forgejo') -Content ''

        # Act: start it.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-forgejo.sh'

        # Assert: the box did not run, and the message names the first missing file.
        Assert-Equal 1 $result.ExitCode 'An incomplete box is an error of the launcher.'
        Assert-Equal $true $result.Error.Contains('"data/forgejo.db" is missing') 'The launcher names the file.'
        Assert-Equal '' $result.Output 'The box did not run.'
    }

    It 'runs the Hub <Title>, and then starts VS Code' -TestCases @(
        @{
            Title = 'in the background without a desktop'
            Display = ''
            FailingTerminals = @()
            ExpectedTerminals = ''
        }
        @{
            Title = 'in the first terminal that opens'
            Display = ':0'
            FailingTerminals = @()
            ExpectedTerminals = 'gnome-terminal'
        }
        @{
            Title = 'in a window that a service opens after its terminal ended'
            Display = ':0'
            FailingTerminals = @()
            IsHandedOver = $true
            ExpectedTerminals = 'gnome-terminal'
        }
        @{
            Title = 'in the next terminal when some cannot open'
            Display = ':0'
            FailingTerminals = @('gnome-terminal', 'konsole', 'xterm')
            ExpectedTerminals = 'gnome-terminal konsole xterm x-terminal-emulator'
        }
        @{
            Title = 'in the background when no terminal can open'
            Display = ':0'
            FailingTerminals = @('gnome-terminal', 'konsole', 'xterm', 'x-terminal-emulator')
            ExpectedTerminals = 'gnome-terminal konsole xterm x-terminal-emulator gnome-terminal'
        }
        @{
            Title = 'in the background when the temporary folder is lost'
            Display = ':0'
            FailingTerminals = @('gnome-terminal', 'konsole', 'xterm', 'x-terminal-emulator')
            IsFolderLost = $true
            ExpectedTerminals = 'gnome-terminal konsole xterm x-terminal-emulator gnome-terminal'
        }
    ) {
        param(
            [string]$Title,
            [string]$Display,
            [string[]]$FailingTerminals,
            [bool]$IsHandedOver,
            [bool]$IsFolderLost,
            [string]$ExpectedTerminals
        )

        # Arrange: launchers of the Hub and VS Code that only leave a file, in place of the real ones.
        $sandboxPath = Initialize-FixtureSandbox -Name $Title
        $terminalFolder = Join-Path -Path $sandboxPath -ChildPath 'terminals'
        $temporaryFolder = Join-Path -Path $sandboxPath -ChildPath 'temporary'
        New-Item -ItemType Directory -Path $temporaryFolder | Out-Null

        foreach ($program in @('hub', 'vscode')) {
            $content = "#!/usr/bin/env bash`nprintf 'started ' >> `"`$HOME/$program.txt`"`n"
            Write-ShellScript -Path (Join-Path -Path $sandboxPath -ChildPath "start-$program.sh") -Content $content
        }

        # Arrange: terminals that note their name. A working one runs the command after "--" or "-e", and then ends with
        # an error, which must not start the Hub again. GNOME Terminal fails late, because it waits for a service. The
        # failing x-terminal-emulator starts it once more, as the one of Ubuntu does. The others fail at once.
        $workingLine = 'while [[ "$1" != -- && "$1" != -e ]]; do shift; done; shift; "$@"; exit 1'
        if ($IsHandedOver) {
            # End with success first, and open the window a second later.
            $workingLine = $workingLine.Replace('"$@"; exit 1', '(sleep 1; "$@") & exit 0')
        }

        $failingLines = @{
            'gnome-terminal' = 'sleep 5; exit 1'
            'konsole' = 'exit 1'
            'xterm' = 'exit 1'
            'x-terminal-emulator' = 'exec gnome-terminal "$@"'
        }

        if ($IsFolderLost) {
            # Empty the temporary folder of the launcher before failing, as a cleanup of the system does.
            $failingLines['gnome-terminal'] = 'rm -rf "${TMPDIR:?}"/*; exit 1'
        }

        foreach ($terminal in $failingLines.Keys) {
            $lastLine = $workingLine

            if ($FailingTerminals -contains $terminal) {
                $lastLine = $failingLines[$terminal]
            }

            $content = "#!/usr/bin/env bash`nprintf '%s ' `"`${0##*/}`" >> `"`$HOME/terminals.txt`"`n$lastLine`n"
            Write-ShellScript -Path (Join-Path -Path $terminalFolder -ChildPath $terminal) -Content $content
        }

        # Act: start the environment with these terminals in front of the search path of the caller.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-dev-environment.sh' -Environment @{
            DISPLAY = $Display
            PATH = "$terminalFolder;$env:PATH"
            TMPDIR = $temporaryFolder.Replace('\', '/')
            WAYLAND_DISPLAY = ''
        }

        # Assert: the terminals were tried in order, up to the first one that opened.
        $terminalNotes = Join-Path -Path $sandboxPath -ChildPath 'terminals.txt'
        $triedTerminals = ''

        if (Test-Path -LiteralPath $terminalNotes) {
            $triedTerminals = (Read-ReleasedText -Path $terminalNotes).Trim()
        }

        Assert-Equal $ExpectedTerminals $triedTerminals 'The terminals are tried in order.'

        # Assert: whatever the terminals did, the Hub and VS Code started once.
        $hubNotes = Read-ReleasedText -Path (Join-Path -Path $sandboxPath -ChildPath 'hub.txt')
        $codeNotes = Read-ReleasedText -Path (Join-Path -Path $sandboxPath -ChildPath 'vscode.txt')
        Assert-Equal 0 $result.ExitCode "The environment started; the errors were '$($result.Error)'."
        Assert-Equal 'started ' $hubNotes 'The Hub started once.'
        Assert-Equal 'started ' $codeNotes 'VS Code started once.'

        # Assert: a message tells the user when the Hub has no window.
        $isMessageExpected = -not $Display -or $FailingTerminals.Count -eq 4
        $isMessageShown = $result.Error.Contains('No terminal window could be opened')
        Assert-Equal $isMessageExpected $isMessageShown 'The message appears only without a window.'
    }

    It 'starts neither the Hub nor VS Code when it is stopped while a slow window opens' {
        # Arrange: a terminal that stops its launcher, and opens its window two seconds later.
        $sandboxPath = Initialize-FixtureSandbox -Name 'stopped'
        $terminalFolder = Join-Path -Path $sandboxPath -ChildPath 'terminals'
        $temporaryFolder = Join-Path -Path $sandboxPath -ChildPath 'temporary'
        New-Item -ItemType Directory -Path $temporaryFolder | Out-Null
        $terminalProgram = @'
#!/usr/bin/env bash
while [[ "$1" != -- ]]; do shift; done
shift
kill -TERM "$PPID"
sleep 2
"$@"
printf 'opened' > "$HOME/window.txt"
'@
        Write-ShellScript -Path (Join-Path -Path $terminalFolder -ChildPath 'gnome-terminal') -Content $terminalProgram

        foreach ($program in @('hub', 'vscode')) {
            $content = "#!/usr/bin/env bash`nprintf 'started ' >> `"`$HOME/$program.txt`"`n"
            Write-ShellScript -Path (Join-Path -Path $sandboxPath -ChildPath "start-$program.sh") -Content $content
        }

        # Act: start the environment, and wait at most ten seconds until the late window has done its work.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-dev-environment.sh' -Environment @{
            DISPLAY = ':0'
            PATH = "$terminalFolder;$env:PATH"
            TMPDIR = $temporaryFolder.Replace('\', '/')
        }
        $windowNotes = Join-Path -Path $sandboxPath -ChildPath 'window.txt'
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

        while (-not (Test-Path -LiteralPath $windowNotes) -and $stopwatch.Elapsed.TotalSeconds -lt 10) {
            Start-Sleep -Milliseconds 100
        }

        # Assert: the window opened, but found nothing to start, and no temporary folder is left.
        $startedPrograms = @(Get-ChildItem -LiteralPath $sandboxPath -File |
            Where-Object { @('hub.txt', 'vscode.txt') -contains $_.Name })
        $temporaryItems = @(Get-ChildItem -LiteralPath $temporaryFolder)
        Assert-Equal 143 $result.ExitCode "The launcher was stopped; the errors were '$($result.Error)'."
        Assert-Equal $true (Test-Path -LiteralPath $windowNotes) 'The late window opened.'
        Assert-Equal 0 $startedPrograms.Count 'Neither the Hub nor VS Code started.'
        Assert-Equal 0 $temporaryItems.Count 'The temporary folder was removed.'
    }

    It 'installs new and newer extensions only, and then starts VS Code' {
        # Arrange: a VS Code that lists three extensions, notes every installation, and leaves a file when it starts.
        $sandboxPath = Initialize-FixtureSandbox -Name 'vscode'
        $codeFolder = Join-Path -Path $sandboxPath -ChildPath 'bot-utilities\vs-code'
        $commandLine = @'
#!/usr/bin/env bash
if [[ "$1" == --list-extensions ]]; then
    printf 'acme.older@1.9.0\nacme.same@2.0.0\nacme.newer@3.0.0\n'
else
    printf '%s %s\n' "$1" "${2##*/}" >> "$HOME/installed.txt"
fi
'@
        $program = "#!/usr/bin/env bash`nprintf 'started' > `"`$HOME/vscode.txt`"`n"
        Write-ShellScript -Path (Join-Path -Path $codeFolder -ChildPath 'bin\code') -Content $commandLine
        Write-ShellScript -Path (Join-Path -Path $codeFolder -ChildPath 'code') -Content $program

        # Arrange: one package for each case. 1.10.0 is newer than 1.9.0, although it is the smaller text.
        $packageFolder = Join-Path -Path $sandboxPath -ChildPath 'bot-utilities\vsixs'
        Write-ExtensionPackage -FolderPath $packageFolder -Name 'fresh' -Version '1.0.0'
        Write-ExtensionPackage -FolderPath $packageFolder -Name 'newer' -Version '2.9.0'
        Write-ExtensionPackage -FolderPath $packageFolder -Name 'older' -Version '1.10.0'
        Write-ExtensionPackage -FolderPath $packageFolder -Name 'same' -Version '2.0.0'

        # Act: start VS Code.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-vscode.sh'

        # Assert: only the unknown extension and the outdated one are installed, and VS Code starts.
        $expectedNotes = "--install-extension acme.fresh.vsix`n--install-extension acme.older.vsix`n"
        $installNotes = Read-ReleasedText -Path (Join-Path -Path $sandboxPath -ChildPath 'installed.txt')
        $startNotes = Read-ReleasedText -Path (Join-Path -Path $sandboxPath -ChildPath 'vscode.txt')
        Assert-Equal 0 $result.ExitCode "VS Code started; the errors were '$($result.Error)'."
        Assert-Equal $expectedNotes $installNotes 'Only new and newer extensions are installed.'
        Assert-Equal 'started' $startNotes 'VS Code started.'
    }

    It 'reports a sandbox without VS Code' {
        # Arrange: a sandbox that was published without VS Code.
        $sandboxPath = Initialize-FixtureSandbox -Name 'vscode-missing'

        # Act: start VS Code.
        $result = Invoke-Launcher -SandboxPath $sandboxPath -Name 'start-vscode.sh'

        # Assert: the launcher fails and says what is missing.
        Assert-Equal 1 $result.ExitCode 'A missing VS Code is an error of the launcher.'
        Assert-Equal $true $result.Error.Contains('executable was not found') 'The launcher says what is missing.'
    }
}
