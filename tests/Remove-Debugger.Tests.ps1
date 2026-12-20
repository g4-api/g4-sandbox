# Pester tests for src/scripts-windows/remove-debugger.cmd and src/scripts-linux/remove-debugger.sh. They run in
# Windows PowerShell 5.1 with Pester 3.4 and later: assertions throw, because the legacy and the current Should syntax
# have no form in common. Each test builds a fixture sandbox with a stub debugger and the user's own diagrams under
# TestDrive, runs the helper from it, and checks what is left. The .sh tests run only when a Git for Windows bash is
# found next to git.

Describe 'remove-debugger' {
    BeforeAll {
        $sourceFolder = Join-Path -Path $PSScriptRoot -ChildPath '..\src'
        $script:cmdScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-windows\remove-debugger.cmd')).Path
        $script:shScriptPath = (Resolve-Path -LiteralPath (Join-Path -Path $sourceFolder -ChildPath 'scripts-linux\remove-debugger.sh')).Path

        # Fails the current test with a message that names the expected and the actual value.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -ne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Creates a fixture sandbox whose folder name holds a space and parentheses, with a stub debugger and a
        # diagram of the user inside the home mirror of the C# Dev Tools extension.
        function Initialize-FixtureSandbox {
            param([string]$Name, [switch]$WithoutDebugger)

            $sandboxPath = Join-Path -Path $TestDrive -ChildPath "$Name\box (x86)"
            $extensionHome = Join-Path -Path $sandboxPath -ChildPath 'bot-utilities\vs-code\data\home\.vscode-csharp-dev-tools'
            New-Item -ItemType Directory -Path (Join-Path $extensionHome 'diagrams') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $extensionHome 'diagrams\mine.puml') -Value 'diagram'

            if (-not $WithoutDebugger) {
                New-Item -ItemType Directory -Path (Join-Path $extensionHome 'debuggers\vscode') -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $extensionHome 'debuggers\vscode\clrdbg.exe') -Value 'debugger'
            }

            return [pscustomobject]@{
                DebuggerPath = Join-Path -Path $extensionHome -ChildPath 'debuggers'
                DiagramPath = Join-Path -Path $extensionHome -ChildPath 'diagrams\mine.puml'
                SandboxPath = $sandboxPath
            }
        }

        # Finds the bash that ships with Git for Windows, and nothing else, so a WSL launcher is never picked up.
        $gitCommand = Get-Command -Name git -ErrorAction SilentlyContinue
        $script:gitBashPath = $null

        if ($gitCommand) {
            $candidate = Join-Path -Path (Split-Path -Path (Split-Path -Path $gitCommand.Source -Parent) -Parent) -ChildPath 'bin\bash.exe'

            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                $script:gitBashPath = $candidate
            }
        }
    }

    Context 'remove-debugger.cmd' {
        It 'deletes the debugger and keeps the diagrams of the user' {
            $fixture = Initialize-FixtureSandbox -Name 'cmd-remove'
            Copy-Item -LiteralPath $script:cmdScriptPath -Destination $fixture.SandboxPath

            & cmd.exe /c "`"$(Join-Path $fixture.SandboxPath 'remove-debugger.cmd')`"" | Out-Null

            Assert-Equal 0 $LASTEXITCODE 'The script succeeds.'
            Assert-Equal $false (Test-Path -LiteralPath $fixture.DebuggerPath) 'The debugger folder is gone.'
            Assert-Equal $true (Test-Path -LiteralPath $fixture.DiagramPath) 'The diagram of the user stays.'
        }

        It 'succeeds when the sandbox holds no debugger' {
            $fixture = Initialize-FixtureSandbox -Name 'cmd-none' -WithoutDebugger
            Copy-Item -LiteralPath $script:cmdScriptPath -Destination $fixture.SandboxPath

            & cmd.exe /c "`"$(Join-Path $fixture.SandboxPath 'remove-debugger.cmd')`"" | Out-Null

            Assert-Equal 0 $LASTEXITCODE 'Nothing to remove is not an error.'
            Assert-Equal $true (Test-Path -LiteralPath $fixture.DiagramPath) 'The diagram of the user stays.'
        }
    }

    Context 'remove-debugger.sh' {
        It 'deletes the debugger and keeps the diagrams of the user' {
            if (-not $script:gitBashPath) { return }

            $fixture = Initialize-FixtureSandbox -Name 'sh-remove'
            Copy-Item -LiteralPath $script:shScriptPath -Destination $fixture.SandboxPath

            & $script:gitBashPath ((Join-Path $fixture.SandboxPath 'remove-debugger.sh') -replace '\\', '/') 2>&1 | Out-Null

            Assert-Equal 0 $LASTEXITCODE 'The script succeeds.'
            Assert-Equal $false (Test-Path -LiteralPath $fixture.DebuggerPath) 'The debugger folder is gone.'
            Assert-Equal $true (Test-Path -LiteralPath $fixture.DiagramPath) 'The diagram of the user stays.'
        }

        It 'succeeds when the sandbox holds no debugger' {
            if (-not $script:gitBashPath) { return }

            $fixture = Initialize-FixtureSandbox -Name 'sh-none' -WithoutDebugger
            Copy-Item -LiteralPath $script:shScriptPath -Destination $fixture.SandboxPath

            & $script:gitBashPath ((Join-Path $fixture.SandboxPath 'remove-debugger.sh') -replace '\\', '/') 2>&1 | Out-Null

            Assert-Equal 0 $LASTEXITCODE 'Nothing to remove is not an error.'
        }

        It 'rejects an unknown argument and answers --help without deleting' {
            if (-not $script:gitBashPath) { return }

            $fixture = Initialize-FixtureSandbox -Name 'sh-args'
            Copy-Item -LiteralPath $script:shScriptPath -Destination $fixture.SandboxPath
            $scriptPath = (Join-Path $fixture.SandboxPath 'remove-debugger.sh') -replace '\\', '/'

            & $script:gitBashPath $scriptPath --bogus 2>&1 | Out-Null
            Assert-Equal 2 $LASTEXITCODE 'An unknown argument is a usage error.'

            & $script:gitBashPath $scriptPath --help 2>&1 | Out-Null
            Assert-Equal 0 $LASTEXITCODE 'Help succeeds.'
            Assert-Equal $true (Test-Path -LiteralPath $fixture.DebuggerPath) 'Neither call deleted anything.'
        }
    }
}
