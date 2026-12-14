# Recover the sources of nmake copies by filename and SHA-256. Later dependency
# copies record their actual source paths before import renaming changes hashes.
function Initialize-CollectedSources {
    param([string[]] $OutputDirectories, [string[]] $SourceDirectories)
    $ErrorActionPreference = 'Stop'
    $candidates = @{}
    foreach ($directory in $SourceDirectories) {
        if (-not $directory -or -not (Test-Path -LiteralPath $directory)) { continue }
        foreach ($file in Get-ChildItem -LiteralPath $directory -File -Recurse) {
            $candidates[$file.Name] = @($candidates[$file.Name]) + $file.FullName
        }
    }
    $sources = @{}
    foreach ($directory in $OutputDirectories) {
        foreach ($file in Get-ChildItem -LiteralPath $directory -File -Recurse) {
            $hash = (Get-FileHash -LiteralPath $file.FullName).Hash
            $matchingSources = @($candidates[$file.Name] | Where-Object {
                $_ -and (Get-FileHash -LiteralPath $_).Hash -eq $hash
            })
            if (-not $matchingSources.Count) { throw "Cannot identify collected source: $($file.FullName)" }
            $sources[$file.FullName] = $matchingSources
        }
    }
    return $sources
}

function Confirm-PackagedFileSources {
    param(
        [string[]] $OutputDirectories,
        [hashtable] $Sources,
        [string[]] $SourceDirectories,
        [string[]] $AllowedSourceFiles
    )
    $ErrorActionPreference = 'Stop'
    $sourcePrefixes = @($SourceDirectories | ForEach-Object {
        [IO.Path]::GetFullPath($_).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    })
    $files = @(foreach ($directory in $OutputDirectories) {
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "Missing output: $directory" }
        Get-ChildItem -LiteralPath $directory -File -Recurse
    })
    if (-not $files.Count) { throw 'No collected files to inspect' }
    foreach ($file in $files) {
        if (-not $Sources[$file.FullName]) { throw "Missing source provenance: $($file.FullName)" }
        foreach ($source in $Sources[$file.FullName]) {
            $sourcePath = [IO.Path]::GetFullPath($source)
            if ($sourcePath -notin $AllowedSourceFiles -and -not ($sourcePrefixes | Where-Object {
                $sourcePath.StartsWith($_, [StringComparison]::OrdinalIgnoreCase)
            })) {
                throw "Unexpected package source: $($file.FullName) <= $sourcePath"
            }
            Write-Host "Collected: $($file.FullName) <= $sourcePath"
        }
    }
    Write-Host "Package source check passed: verified $($files.Count) collected files"
}
