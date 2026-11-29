param (
    [bool] $preRelease = $true,
    [int] $buildNumberTail = 0,
    [bool] $essentialOnly = $false
)
# reset previous imports
Remove-Module *
# using predefined set of helper functions
Import-Module (Resolve-Path "functions.psm1") -Force
# reset session
Reset-PsSession

Import-Module (Resolve-Path "partials.psm1") -Force

Push-Location -StackName "gdal.netcore|root"

$existingVariables = Get-Variable
try { 
    $ErrorActionPreference = 'Stop'
    Set-GdalVariables

    Install-PwshModuleRequirements

    Get-VisualStudioVars

    $preReleaseArg = ""
    if ($preRelease){
        $preReleaseArg = "PRERELEASE=1"
    }
    if ($null -eq $env:GDAL_VERSION) {
        $env:GDAL_VERSION = Get-GdalVersion
    }
    $buildNumber = $buildNumberTail + 100
    $versionSep = if ($preRelease) { "-dev." } else { "." }
    $env:GDAL_PACKAGE_VERSION = "$env:GDAL_VERSION$versionSep$buildNumber"
    Write-BuildStep "Executing tests for $env:GDAL_PACKAGE_VERSION"
    $essentialOnlyVal = $essentialOnly ? "1" : "0"
    if (-not $env:TEST_RESULTS_DIR) { $env:TEST_RESULTS_DIR = "$env:BUILD_ROOT\test-results" }
    nmake -f "$PSScriptRoot/test-makefile.vc" $preReleaseArg GDAL_VERSION=$env:GDAL_VERSION PACKAGE_BUILD_NUMBER=$buildNumber ESSENTIAL_ONLY=$essentialOnlyVal
    if ($LASTEXITCODE -ne 0) { throw "Package tests failed with exit code $LASTEXITCODE" }
}
finally {
    Pop-Location -StackName "gdal.netcore|root"
    Get-Variable | Where-Object Name -notin $existingVariables.Name | Remove-Variable -ErrorAction SilentlyContinue
}
