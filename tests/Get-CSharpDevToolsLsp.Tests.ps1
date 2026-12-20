# Pester tests for src/scripts-artifacts/ide/Get-CSharpDevToolsLsp.ps1. They run in Windows PowerShell 5.1 with Pester
# 3.4 and later: assertions throw, because the legacy and the current Should syntax have no form in common.
# The script's main flow downloads from GitHub and has mandatory parameters, so the tests load only its helper
# functions through the parser and never run the main flow.

Describe 'Get-CSharpDevToolsLsp' {
    BeforeAll {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        # Arrange: load the script's helper functions, which sit before the main flow, into this scope.
        $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\src\scripts-artifacts\ide\Get-CSharpDevToolsLsp.ps1'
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
    }

    Context 'Get-LspVersion' {
        It 'reads lspVersion from the extension package.json inside the VSIX' {
            # Arrange
            $folder = Join-Path -Path $TestDrive -ChildPath 'vsixs-valid'
            New-Item -ItemType Directory -Path $folder | Out-Null
            Write-TestZip -Path (Join-Path $folder 'jakubkozera.csharp-dev-tools.1.19.0.vsix') -Entries @{ 'extension/package.json' = '{"version":"1.19.0","lspVersion":"1.17.0"}' }

            # Act
            $version = Get-LspVersion -Directory $folder -PackagePattern 'jakubkozera.csharp-dev-tools.*.vsix'

            # Assert
            Assert-Equal '1.17.0' $version 'The server version comes from the package, not from the extension version.'
        }

        It 'rejects a version that could name a path outside the lsp folder' {
            # Arrange
            $folder = Join-Path -Path $TestDrive -ChildPath 'vsixs-unsafe'
            New-Item -ItemType Directory -Path $folder | Out-Null
            Write-TestZip -Path (Join-Path $folder 'jakubkozera.csharp-dev-tools.1.0.0.vsix') -Entries @{ 'extension/package.json' = '{"lspVersion":"..\\..\\evil"}' }

            # Act and Assert
            Assert-Failure -Action { Get-LspVersion -Directory $folder -PackagePattern 'jakubkozera.csharp-dev-tools.*.vsix' } -MessageFragment 'valid lspVersion'
        }

        It 'fails when the package declares no lspVersion' {
            # Arrange
            $folder = Join-Path -Path $TestDrive -ChildPath 'vsixs-missing'
            New-Item -ItemType Directory -Path $folder | Out-Null
            Write-TestZip -Path (Join-Path $folder 'jakubkozera.csharp-dev-tools.1.0.0.vsix') -Entries @{ 'extension/package.json' = '{"version":"1.0.0"}' }

            # Act and Assert
            Assert-Failure -Action { Get-LspVersion -Directory $folder -PackagePattern 'jakubkozera.csharp-dev-tools.*.vsix' } -MessageFragment 'valid lspVersion'
        }

        It 'fails when the folder holds no matching package' {
            # Arrange
            $folder = Join-Path -Path $TestDrive -ChildPath 'vsixs-empty'
            New-Item -ItemType Directory -Path $folder | Out-Null

            # Act and Assert
            Assert-Failure -Action { Get-LspVersion -Directory $folder -PackagePattern 'jakubkozera.csharp-dev-tools.*.vsix' } -MessageFragment 'No '
        }
    }

    Context 'Assert-PathWithinRoot' {
        It 'accepts a path inside the root' {
            Assert-PathWithinRoot -Path 'C:\box\data\user-data\lsp\1.0.0' -RootPath 'C:\box\data'
        }

        It 'rejects a sibling folder whose name starts with the root name' {
            Assert-Failure -Action { Assert-PathWithinRoot -Path 'C:\box\data-old\lsp' -RootPath 'C:\box\data' } -MessageFragment 'outside'
        }

        It 'rejects the root itself' {
            Assert-Failure -Action { Assert-PathWithinRoot -Path 'C:\box\data' -RootPath 'C:\box\data' } -MessageFragment 'outside'
        }
    }

    Context 'Expand-LspArchive' {
        It 'extracts a clean archive' {
            # Arrange
            $zipPath = Join-Path -Path $TestDrive -ChildPath 'clean.zip'
            Write-TestZip -Path $zipPath -Entries @{ 'LanguageServer/CsharpDevTools.dll' = 'x' }
            $destination = Join-Path -Path $TestDrive -ChildPath 'extracted-clean'

            # Act
            Expand-LspArchive -ArchivePath $zipPath -DestinationPath $destination

            # Assert
            Assert-Equal $true (Test-Path -LiteralPath (Join-Path $destination 'LanguageServer\CsharpDevTools.dll')) 'The entry is extracted.'
        }

        It 'rejects an entry that climbs out of the destination and extracts nothing' {
            # Arrange
            $zipPath = Join-Path -Path $TestDrive -ChildPath 'unsafe.zip'
            Write-TestZip -Path $zipPath -Entries @{ '../outside.txt' = 'x' }
            $destination = Join-Path -Path $TestDrive -ChildPath 'extracted-unsafe'

            # Act and Assert
            Assert-Failure -Action { Expand-LspArchive -ArchivePath $zipPath -DestinationPath $destination } -MessageFragment 'unsafe entry'
            Assert-Equal $false (Test-Path -LiteralPath $destination) 'Nothing is created for a rejected archive.'
        }
    }
}
