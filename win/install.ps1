# Usage .\install.ps1 -cleanGdalBuild:$true -cleanGdalIntermediate:$true -cleanProjBuild:$true -bootstrapVcpkg:$true
param (
    [bool] $cleanGdalBuild = $true,  # clean gdal build files
    [bool] $cleanGdalIntermediate = $true,  # clean gdal intermediate files
    [bool] $cleanProjBuild = $true,  # clean the staged PROJ files before copying from vcpkg
    [bool] $cleanProjIntermediate = $true, # retained for callers of the former standalone PROJ build
    [bool] $fetchGdal = $true, # fetch gdal from git, otherwise use local copy
    [bool] $bootstrapVcpkg = $true, # bootstrap vcpkg, otherwise use local copy
    [bool] $installVcpkgPackages = $true, # install vcpkg packages, otherwise use local copy
    [bool] $preRelease = $false, # build preRelease version of csharp bindings
    [int] $buildNumberTail = 10 # build number for csharp bindings
)

# using predefined set of helper functions
Import-Module (Resolve-Path "functions.psm1") -Force

Import-Module (Resolve-Path "partials.psm1") -Force

Push-Location -StackName "gdal.netcore|root"

#$existingVariables = Get-Variable
try {
    $ErrorActionPreference = 'Stop'
    # $ConfirmPreference = 'Low'
    # $VerbosePreference = Continue

    Install-PwshModuleRequirements


    Set-GdalVariables
    Write-BuildInfo "Parallel build jobs: CMake=$env:CMAKE_PARALLEL_JOBS, vcpkg=$env:VCPKG_MAX_CONCURRENCY"

    Get-7ZipInstallation
    
    Get-VisualStudioVars

    Invoke-BuildTiming 'vcpkg dependencies (including HDF5)' {
        Get-VcpkgInstallation -bootstrapVcpkg $bootstrapVcpkg
        Write-BuildInfo "Using shared vcpkg authority files shared/vcpkg.json, shared/vcpkg-configuration.json, and shared/vcpkg-lock.json"
        Install-VcpkgPackagesSharedConfig $installVcpkgPackages
    }

    Invoke-BuildTiming 'HDF4' { Build-Hdf }

    Get-GdalSdkIsAvailable
    Resolve-GdalThidpartyLibs

    Invoke-BuildTiming 'Stage PROJ from vcpkg' { Stage-Proj -cleanProjBuild $cleanProjBuild }

    Reset-GdalSourceBindings
    $env:INCLUDE = Add-EnvVar $env:INCLUDE "$env:SDK_PREFIX\include"
    $env:LIB = Add-EnvVar $env:LIB "$env:SDK_PREFIX\lib"
    Invoke-BuildTiming 'GDAL and SWIG bindings' { Build-Gdal -cleanGdalBuild $cleanGdalBuild -cleanGdalIntermediate $cleanGdalIntermediate -fetchGdal $fetchGdal }

    $env:GDAL_VERSION = Get-GdalVersion
    Invoke-BuildTiming 'Collect and package preparation (includes pack)' { Build-CsharpBindings -isDebug $preRelease -preRelease $preRelease -packageVersion $buildNumberTail }
}
catch
{
    Write-BuildError "Something threw an exception"
    Write-Output $_

    $host.SetShouldExit(-1)
    throw
}
finally {
    Pop-Location -StackName "gdal.netcore|root"
    #Get-Variable | Where-Object Name -notin $existingVariables.Name | Remove-Variable -ErrorAction SilentlyContinue
}
