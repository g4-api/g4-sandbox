# Pester tests for src/scripts-artifacts/runtimes/Get-Curl.ps1. They run in Windows PowerShell 5.1 with Pester 3.4 and
# later: assertions throw, because the legacy and the current Should syntax have no form in common.
# The script's main flow downloads from GitHub, so the tests load only its data and functions through the parser,
# mock the network calls, and never run the main flow.

Describe 'Get-Curl' {
    BeforeAll {
        # Arrange: load the script's data and helper functions, which sit before the main flow, into this scope.
        $scriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\src\scripts-artifacts\runtimes\Get-Curl.ps1'
        $parseErrors = $null
        $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $scriptPath).Path, [ref]$null, [ref]$parseErrors)

        if (@($parseErrors).Count -gt 0) {
            throw "The curl script does not parse: $($parseErrors[0].Message)"
        }

        $statements = @($scriptAst.EndBlock.Statements)
        $lastFunction = @($statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] })[-1]
        $definitions = @($statements | Where-Object {
            $isBeforeMainFlow = $_.Extent.EndOffset -le $lastFunction.Extent.EndOffset
            $isDefinition = $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -or $_ -is [System.Management.Automation.Language.AssignmentStatementAst]
            $isBeforeMainFlow -and $isDefinition -and $_.Extent.Text -notlike '$ErrorActionPreference*'
        })

        foreach ($definition in $definitions) {
            . ([scriptblock]::Create($definition.Extent.Text))
        }

        # A valid SHA-256 digest in the 'sha256:<hex>' form GitHub publishes.
        $script:validDigest = 'sha256:' + ('a' * 64)

        # Fails the current test with a message that names the expected and the actual value.
        function Assert-Equal {
            param($Expected, $Actual, [string]$Because)

            if ($Expected -ne $Actual) {
                throw "Expected '$Expected' but found '$Actual': $Because"
            }
        }

        # Fails the current test unless the script block throws a message that matches the pattern.
        function Assert-Throw {
            param([scriptblock]$ScriptBlock, [string]$MessagePattern)

            try {
                & $ScriptBlock
            }
            catch {
                if ($_.Exception.Message -notmatch $MessagePattern) {
                    throw "Expected an error matching '$MessagePattern' but got '$($_.Exception.Message)'."
                }

                return
            }

            throw "Expected an error matching '$MessagePattern' but nothing was thrown."
        }

        # Returns release metadata shaped like the GitHub API response for tag 8.24.0.
        function Get-ReleaseFixture {
            param([object]$Digest)

            $assets = foreach ($name in @('curl-linux-x86_64-musl-8.24.0.tar.xz', 'curl-macos-x86_64-8.24.0.tar.xz', 'curl-windows-x86_64-8.24.0.tar.xz')) {
                [pscustomobject]@{
                    browser_download_url = "https://example.invalid/$name"
                    digest = $Digest
                    name = $name
                }
            }

            return [pscustomobject]@{
                assets = @($assets)
                tag_name = '8.24.0'
            }
        }
    }

    Context 'Asset selection' {
        It 'resolves the x86_64 asset of every target operating system' {
            # Arrange: answer the release API with a release that carries all three builds.
            Mock Invoke-RestMethod { Get-ReleaseFixture -Digest $script:validDigest }

            foreach ($operatingSystem in @('Linux', 'MacOs', 'Windows')) {
                # Act: resolve the asset for this target.
                $asset = Resolve-VerifiedGitHubAsset -Repository $curlRepository -AssetNameTemplate $assetNameTemplates[$operatingSystem]

                # Assert: the name carries the target and the version parsed from the tag, and the digest is bare hex.
                Assert-Equal -Expected ($assetNameTemplates[$operatingSystem] -f '8.24.0') -Actual $asset.AssetName -Because "the $operatingSystem build is picked"
                Assert-Equal -Expected ('a' * 64) -Actual $asset.Sha256 -Because 'the sha256: prefix is removed'
            }
        }

        It 'rejects an asset without a published digest' {
            # Arrange: answer with a release whose assets publish no digest.
            Mock Invoke-RestMethod { Get-ReleaseFixture -Digest $null }

            # Act and Assert: the resolution stops before any download.
            Assert-Throw -ScriptBlock { Resolve-VerifiedGitHubAsset -Repository $curlRepository -AssetNameTemplate $assetNameTemplates['Linux'] } -MessagePattern 'does not publish a SHA-256 digest'
        }

        It 'rejects an asset with a malformed digest' {
            # Arrange: answer with a digest that is not 64 hex characters.
            Mock Invoke-RestMethod { Get-ReleaseFixture -Digest 'sha256:xyz' }

            # Act and Assert: the malformed digest is refused.
            Assert-Throw -ScriptBlock { Resolve-VerifiedGitHubAsset -Repository $curlRepository -AssetNameTemplate $assetNameTemplates['Windows'] } -MessagePattern 'invalid SHA-256 digest'
        }

        It 'fails when the release lacks the asset of the target' {
            # Arrange: answer with a release that carries a different version than its tag.
            Mock Invoke-RestMethod {
                $release = Get-ReleaseFixture -Digest $script:validDigest
                $release.tag_name = '9.0.0'

                return $release
            }

            # Act and Assert: the missing asset is reported by name.
            Assert-Throw -ScriptBlock { Resolve-VerifiedGitHubAsset -Repository $curlRepository -AssetNameTemplate $assetNameTemplates['MacOs'] } -MessagePattern 'curl-macos-x86_64-9\.0\.0\.tar\.xz.*was not found'
        }
    }

    Context 'Download verification' {
        It 'removes the download and fails when the digest does not match' {
            # Arrange: a download that writes content whose hash differs from the published digest.
            Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'not curl' }
            $asset = [pscustomobject]@{
                AssetName = 'curl-linux-x86_64-musl-8.24.0.tar.xz'
                DownloadUrl = 'https://example.invalid/curl.tar.xz'
                Headers = @{}
                Sha256 = 'a' * 64
                Version = '8.24.0'
            }
            $archiveDirectory = Join-Path -Path $TestDrive -ChildPath 'archives'

            # Act and Assert: the mismatch is refused.
            Assert-Throw -ScriptBlock { Receive-VerifiedGitHubAsset -Asset $asset -ArchiveDirectory $archiveDirectory } -MessagePattern 'SHA-256 mismatch'

            # Assert: the rejected payload does not stay behind.
            $isLeftBehind = Test-Path -LiteralPath (Join-Path -Path $archiveDirectory -ChildPath $asset.AssetName)
            Assert-Equal -Expected $false -Actual $isLeftBehind -Because 'a rejected download is removed'
        }

        It 'returns the archive path when the digest matches' {
            # Arrange: a download whose content hash is published as the digest.
            $payloadPath = Join-Path -Path $TestDrive -ChildPath 'payload.txt'
            Set-Content -LiteralPath $payloadPath -Value 'curl'
            $payloadHash = (Get-FileHash -LiteralPath $payloadPath -Algorithm SHA256).Hash.ToLowerInvariant()
            Mock Invoke-WebRequest { Copy-Item -LiteralPath $payloadPath -Destination $OutFile }
            $asset = [pscustomobject]@{
                AssetName = 'curl-windows-x86_64-8.24.0.tar.xz'
                DownloadUrl = 'https://example.invalid/curl.tar.xz'
                Headers = @{}
                Sha256 = $payloadHash
                Version = '8.24.0'
            }

            # Act: download and verify.
            $archivePath = Receive-VerifiedGitHubAsset -Asset $asset -ArchiveDirectory (Join-Path -Path $TestDrive -ChildPath 'verified')

            # Assert: the verified archive is returned and exists.
            Assert-Equal -Expected $true -Actual (Test-Path -LiteralPath $archivePath -PathType Leaf) -Because 'the verified archive is kept'
        }
    }

    Context 'Extraction and cleanup' {
        It 'extracts a flat archive into the destination root' {
            # Arrange: a real tar archive with a curl.exe entry and no top-level folder.
            $sourceDirectory = Join-Path -Path $TestDrive -ChildPath 'source'
            New-Item -ItemType Directory -Path $sourceDirectory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path -Path $sourceDirectory -ChildPath 'curl.exe') -Value 'binary'
            $archivePath = Join-Path -Path $TestDrive -ChildPath 'curl.tar'
            & tar -cf $archivePath -C $sourceDirectory 'curl.exe'
            $destinationPath = Join-Path -Path $TestDrive -ChildPath 'bot-utilities\curl'

            # Act: check and extract the archive.
            $tarCommand = Get-TarCommand -HostOperatingSystem (Get-HostOperatingSystem)
            Expand-CurlArchive -TarCommand $tarCommand -ArchivePath $archivePath -DestinationPath $destinationPath

            # Assert: the executable sits in the destination root.
            $isExtracted = Test-Path -LiteralPath (Join-Path -Path $destinationPath -ChildPath 'curl.exe') -PathType Leaf
            Assert-Equal -Expected $true -Actual $isExtracted -Because 'the archive has no top-level folder'
        }

        It 'fails on a Linux host without xz before anything changes' {
            # Arrange: a host where tar exists but the xz program that GNU tar needs for .tar.xz does not.
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'xz' }
            Mock Get-Command { [pscustomobject]@{ Source = 'tar' } } -ParameterFilter { $Name -eq 'tar' }

            # Act and Assert: the missing prerequisite is named.
            Assert-Throw -ScriptBlock { Get-TarCommand -HostOperatingSystem 'Linux' } -MessagePattern 'xz is not available'
        }

        It 'does not require xz on a Windows host' {
            # Arrange: the same missing xz, which Windows bsdtar does not need.
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'xz' }
            Mock Get-Command { [pscustomobject]@{ Source = 'tar' } } -ParameterFilter { $Name -eq 'tar' }

            # Act: resolve the tar for a Windows host.
            $tarCommand = Get-TarCommand -HostOperatingSystem 'Windows'

            # Assert: the tar on PATH is returned.
            Assert-Equal -Expected 'tar' -Actual $tarCommand.Source -Because 'bsdtar reads .tar.xz without xz'
        }

        It 'refuses to clean a file-system root' {
            # Arrange: the root of the drive or file system that holds the test drive.
            $rootPath = [System.IO.Path]::GetPathRoot($TestDrive)

            # Act and Assert: the root is never removed.
            Assert-Throw -ScriptBlock { Remove-DestinationDirectory -Path $rootPath } -MessagePattern 'file-system root'
        }

        It 'removes an existing destination folder' {
            # Arrange: a destination that holds an older curl.
            $destinationPath = Join-Path -Path $TestDrive -ChildPath 'old-curl'
            New-Item -ItemType Directory -Path $destinationPath -Force | Out-Null
            Set-Content -LiteralPath (Join-Path -Path $destinationPath -ChildPath 'curl.exe') -Value 'old'

            # Act: clean the destination.
            Remove-DestinationDirectory -Path $destinationPath 6>$null

            # Assert: the old folder is gone.
            Assert-Equal -Expected $false -Actual (Test-Path -LiteralPath $destinationPath) -Because 'a clean install starts empty'
        }
    }
}
