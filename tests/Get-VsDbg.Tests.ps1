# Pester tests for src/scripts-artifacts/ide/Get-VsDbg.ps1. They run in Windows PowerShell 5.1 with Pester 3.4 and
# later: assertions throw, because the legacy and the current Should syntax have no form in common.
# The script's main flow downloads from Microsoft and has mandatory parameters, so the tests load only its helper
# functions through the parser and never run the main flow.

Describe 'Get-VsDbg' {
    BeforeAll {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        # Arrange: load the script's helper functions, which sit before the main flow, into this scope.
        $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\src\scripts-artifacts\ide\Get-VsDbg.ps1'
        $parseErrors = $null
        $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $scriptPath).Path, [ref]$null, [ref]$parseErrors)

        if (@($parseErrors).Count -gt 0) {
            throw "The script does not parse: $($parseErrors[0].Message)"
        }

        $functionAsts = @($scriptAst.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] })

        foreach ($functionAst in $functionAsts) {
            . ([scriptblock]::Create($functionAst.Extent.Text))
        }

        # Fails the current test with a message that names the expected and the actual value.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -ne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Fails the current test when the script block does not throw an error that contains the text.
        function Assert-Failure {
            param([scriptblock]$Action, [string]$MessageFragment)

            $message = $null

            try {
                & $Action
            }
            catch {
                $message = $_.Exception.Message
            }

            if ($null -eq $message -or $message -notlike "*$MessageFragment*") {
                throw "Expected an error containing '$MessageFragment' but found '$message'."
            }
        }

        # Writes a zip whose entries are the given name and content pairs.
        function Write-TestZip {
            param([string]$Path, [hashtable]$Entries)

            $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Create)
            $archive = New-Object -TypeName System.IO.Compression.ZipArchive -ArgumentList $stream, ([System.IO.Compression.ZipArchiveMode]::Create)

            try {
                foreach ($name in $Entries.Keys) {
                    $entry = $archive.CreateEntry($name)
                    $writer = New-Object -TypeName System.IO.StreamWriter -ArgumentList $entry.Open()
                    $writer.Write($Entries[$name])
                    $writer.Dispose()
                }
            }
            finally {
                $archive.Dispose()
                $stream.Dispose()
            }
        }

        # The shape of the runtimeDependencies of the vscode-csharp package that the script reads.
        $script:dependencies = @(
            [pscustomobject]@{ id = 'OmniSharp'; platforms = @('win32'); architectures = @('x86_64'); url = 'https://example.test/omnisharp.zip' },
            [pscustomobject]@{ id = 'Debugger'; platforms = @('win32'); architectures = @('x86_64', 'arm64'); url = 'https://download.visualstudio.microsoft.com/win-x64.zip' },
            [pscustomobject]@{ id = 'Debugger'; platforms = @('win32'); architectures = @('arm64'); url = 'https://download.visualstudio.microsoft.com/win-arm64.zip' },
            [pscustomobject]@{ id = 'Debugger'; platforms = @('linux'); architectures = @('x86_64'); url = 'https://download.visualstudio.microsoft.com/linux-x64.zip' },
            [pscustomobject]@{ id = 'Debugger'; platforms = @('linux'); architectures = @('arm64'); url = 'https://download.visualstudio.microsoft.com/linux-arm64.zip' }
        )
    }

    Context 'Select-DebuggerEntry' {
        It 'picks the Windows x64 debugger and ignores other dependencies and architectures' {
            $entry = Select-DebuggerEntry -RuntimeDependency $script:dependencies -Platform 'win32' -Architecture 'x86_64'

            Assert-Equal 'https://download.visualstudio.microsoft.com/win-x64.zip' $entry.url 'The x64 build wins over arm64 and OmniSharp.'
        }

        It 'picks the Linux x64 debugger' {
            $entry = Select-DebuggerEntry -RuntimeDependency $script:dependencies -Platform 'linux' -Architecture 'x86_64'

            Assert-Equal 'https://download.visualstudio.microsoft.com/linux-x64.zip' $entry.url 'The Linux x64 build is chosen.'
        }

        It 'fails when the package lists no debugger for the platform' {
            Assert-Failure -Action { Select-DebuggerEntry -RuntimeDependency $script:dependencies -Platform 'darwin' -Architecture 'x86_64' } -MessageFragment 'No debugger download'
        }

        It 'fails when the package has no runtime dependencies' {
            Assert-Failure -Action { Select-DebuggerEntry -RuntimeDependency @() -Platform 'win32' -Architecture 'x86_64' } -MessageFragment 'No debugger download'
        }
    }

    Context 'Assert-MicrosoftDownloadUrl' {
        It 'accepts https on the Microsoft download host' {
            Assert-MicrosoftDownloadUrl -Url 'https://download.visualstudio.microsoft.com/download/pr/x/debug.zip' -AllowedHost 'download.visualstudio.microsoft.com'
        }

        It 'rejects another host, a lookalike host and plain http' {
            foreach ($url in @('https://evil.test/debug.zip', 'https://download.visualstudio.microsoft.com.evil.test/debug.zip', 'http://download.visualstudio.microsoft.com/debug.zip', 'not a url')) {
                Assert-Failure -Action { Assert-MicrosoftDownloadUrl -Url $url -AllowedHost 'download.visualstudio.microsoft.com' } -MessageFragment 'Refusing to download'
            }
        }
    }

    Context 'Assert-PathWithinRoot' {
        It 'accepts a path inside the root' {
            Assert-PathWithinRoot -Path 'C:\box\data\home\debuggers\vscode' -RootPath 'C:\box\data'
        }

        It 'rejects a sibling folder whose name starts with the root name and the root itself' {
            Assert-Failure -Action { Assert-PathWithinRoot -Path 'C:\box\data-old\x' -RootPath 'C:\box\data' } -MessageFragment 'outside'
            Assert-Failure -Action { Assert-PathWithinRoot -Path 'C:\box\data' -RootPath 'C:\box\data' } -MessageFragment 'outside'
        }
    }

    Context 'Expand-DebuggerArchive' {
        It 'extracts a clean archive' {
            $zipPath = Join-Path -Path $TestDrive -ChildPath 'clean.zip'
            Write-TestZip -Path $zipPath -Entries @{ 'vsdbg-ui.exe' = 'x' }
            $destination = Join-Path -Path $TestDrive -ChildPath 'extracted-clean'

            Expand-DebuggerArchive -ArchivePath $zipPath -DestinationPath $destination

            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $destination 'vsdbg-ui.exe')) 'The entry is extracted.'
        }

        It 'rejects an entry that climbs out of the destination and extracts nothing' {
            $zipPath = Join-Path -Path $TestDrive -ChildPath 'unsafe.zip'
            Write-TestZip -Path $zipPath -Entries @{ '../outside.txt' = 'x' }
            $destination = Join-Path -Path $TestDrive -ChildPath 'extracted-unsafe'

            Assert-Failure -Action { Expand-DebuggerArchive -ArchivePath $zipPath -DestinationPath $destination } -MessageFragment 'unsafe entry'
            Assert-Equal $false (Test-Path -LiteralPath $destination) 'Nothing is created for a rejected archive.'
        }
    }
}
