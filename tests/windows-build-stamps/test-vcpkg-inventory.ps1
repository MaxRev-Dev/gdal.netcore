$ErrorActionPreference = 'Stop'
$repository = Join-Path $PSScriptRoot '../..'
Import-Module (Join-Path $repository 'win/functions.psm1') -Force
Import-Module (Join-Path $repository 'win/partials.psm1') -Force -DisableNameChecking

function Write-FixtureFile($Path, $Content = 'fixture') {
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    Set-Content -LiteralPath $Path -Value $Content
}

$fixture = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid()))
try {
    $env:BUILD_ROOT = $fixture.FullName
    $env:VCPKG_ROOT_GDAL = Join-Path $env:BUILD_ROOT 'vcpkg'
    $env:VCPKG_INSTALL_ROOT = Join-Path $env:VCPKG_ROOT_GDAL 'installed'
    $env:VCPKG_INSTALLED = Join-Path $env:VCPKG_INSTALL_ROOT 'x64-windows'
    $env:PROJ_INSTALL_DIR = Join-Path $env:BUILD_ROOT 'proj-build'
    $env:PROJ_VERSION = '9.9.0'

    $missingHeader = 'include/proj/nested/example.hpp'
    $projFiles = @(
        'bin/proj_9.dll', 'share/proj/proj.db', 'include/proj.h',
        'include/proj_constants.h', 'include/proj_experimental.h', 'include/proj_symbol_rename.h',
        'include/projapps_lib.h', 'include/geodesic.h', $missingHeader
    )
    foreach ($file in $projFiles) { Write-FixtureFile (Join-Path $env:VCPKG_INSTALLED $file) }
    Write-FixtureFile "$env:VCPKG_INSTALLED/lib/other.lib"
    Write-FixtureFile "$env:BUILD_ROOT/vcpkg/vcpkg.exe"
    Write-FixtureFile "$env:VCPKG_INSTALL_ROOT/vcpkg/status"

    $projList = "$env:VCPKG_INSTALL_ROOT/vcpkg/info/proj_9.9.0_x64-windows.list"
    $otherList = "$env:VCPKG_INSTALL_ROOT/vcpkg/info/other_1.0_x64-windows.list"
    Write-FixtureFile $projList (@('x64-windows/', 'x64-windows/include/proj/') + @($projFiles | ForEach-Object { "x64-windows/$_" }))
    Write-FixtureFile $otherList @('x64-windows/', 'x64-windows/lib/', 'x64-windows/lib/other.lib')

    $reuse = @{
        Component = 'vcpkg'
        Signature = 'fixture-signature'
        RequiredPaths = @("$env:BUILD_ROOT/vcpkg/vcpkg.exe", "$env:VCPKG_INSTALLED/include", "$env:VCPKG_INSTALLED/lib")
        Message = 'Fixture vcpkg hit'
    }
    Save-BuildStateStamp -Component $reuse.Component -Signature $reuse.Signature -RequiredPaths $reuse.RequiredPaths `
        -OutputFiles @($projList, $otherList)
    if (-not (Test-WindowsBuildReuse @reuse)) { throw 'The complete vcpkg fixture should be reusable.' }

    Remove-Item -LiteralPath (Join-Path $env:VCPKG_INSTALLED $missingHeader)
    if (Test-WindowsBuildReuse @reuse) { throw 'A missing PROJ C++ header should invalidate vcpkg reuse.' }
    try {
        Stage-Proj
        throw 'Staging should fail when a header listed in the PROJ inventory is missing.'
    }
    catch {
        if ($_.Exception.Message -notlike "*incomplete. Missing $missingHeader*") { throw }
    }
    if (Test-Path -LiteralPath (Get-BuildStateStampPath -Component proj)) {
        throw 'A failed PROJ stage should leave no stamp.'
    }

    Write-FixtureFile (Join-Path $env:VCPKG_INSTALLED $missingHeader)
    if (-not (Test-WindowsBuildReuse @reuse)) { throw 'Reuse should succeed after the missing header is restored.' }
    Remove-Item -LiteralPath $otherList
    if (Test-WindowsBuildReuse @reuse) { throw 'A missing package inventory should invalidate vcpkg reuse.' }

    Write-FixtureFile $otherList @('x64-windows/', 'x64-windows/lib/', 'x64-windows/lib/other.lib')
    Remove-Item -LiteralPath (Join-Path $env:VCPKG_INSTALLED $missingHeader)
    & (Get-Module partials) {
        function script:Get-WindowsBuildSignature { 'fixture-signature' }
        function script:Confirm-CurlOverlayVersion {}
        function script:nmake {
            if ((Test-Path -LiteralPath $env:VCPKG_INSTALL_ROOT) -or
                (Test-Path -LiteralPath (Get-BuildStateStampPath -Component vcpkg))) {
                throw 'The incomplete install and its stamp must be removed before vcpkg reinstalls packages.'
            }
            throw 'Fixture reached vcpkg reinstall.'
        }
    }
    try {
        Install-VcpkgPackagesSharedConfig
        throw 'The incomplete install should trigger vcpkg reinstall.'
    }
    catch {
        if ($_.Exception.Message -ne 'Fixture reached vcpkg reinstall.') { throw }
    }
    Write-Host 'vcpkg inventory fixture passed.'
}
finally {
    Remove-Item -LiteralPath $fixture.FullName -Recurse -Force
}
