. "$PSScriptRoot\vc-runtime.ps1"

function Set-GdalVariables {
    $sharedConfig = Get-ForceResolvePath "$PSScriptRoot\..\shared\GdalCore.opt"
    $gdalVersion = (Select-String -Path $sharedConfig -Pattern '^GDAL_VERSION=(.+)$' | Select-Object -First 1).Matches.Groups[1].Value.Trim()
    $projVersion = (Select-String -Path $sharedConfig -Pattern '^PROJ_VERSION=(.+)$' | Select-Object -First 1).Matches.Groups[1].Value.Trim()
    $hdfVersion = (Select-String -Path $sharedConfig -Pattern '^HDF_VERSION=(.+)$' | Select-Object -First 1).Matches.Groups[1].Value.Trim()
    $vcpkgCommit = (Select-String -Path $sharedConfig -Pattern '^VCPKG_COMMIT_VER=(.+)$' | Select-Object -First 1).Matches.Groups[1].Value.Trim()

    $env:GDAL_VERSION = $gdalVersion
    $env:GDAL_COMMIT_VER = "v$gdalVersion"
    $env:PROJ_VERSION = $projVersion
    $env:HDF_VERSION = $hdfVersion
    $env:VCPKG_COMMIT_VER = $vcpkgCommit

    $env:VS_VERSION = "Visual Studio 17 2022"
    $webpArchiveName = "libwebp-1.3.2-windows-x64"
    $env:LIBWEBP_URL = "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/$webpArchiveName.zip"
    $env:LIBZSTD_URL = "https://github.com/facebook/zstd/releases/download/v1.5.5/zstd-v1.5.5-win64.zip"
    $env:LIBDEFLATE_URL = "https://github.com/ebiggers/libdeflate/releases/download/v1.19/libdeflate-1.19-windows-x86_64-bin.zip"
    $env:VS_VER = "2022"
    $env:ARCHITECTURE = "amd64"
    $env:WIN64_ARG = "WIN64=YES"
    $env:CMAKE_ARCHITECTURE = "x64"
    if (-not $env:CMAKE_PARALLEL_JOBS) {
        $env:CMAKE_PARALLEL_JOBS = [Math]::Max(1, [Environment]::ProcessorCount)
    }
    $parallelJobs = 0
    if (-not [int]::TryParse($env:CMAKE_PARALLEL_JOBS, [ref]$parallelJobs) -or $parallelJobs -lt 1) {
        throw "CMAKE_PARALLEL_JOBS must be a positive integer."
    }
    if (-not $env:VCPKG_MAX_CONCURRENCY) {
        $env:VCPKG_MAX_CONCURRENCY = $env:CMAKE_PARALLEL_JOBS
    }

    $env:GitBash = "C:\Program Files\Git\bin\bash.exe"
    $env:BUILD_ROOT = (Get-ForceResolvePath "$PSScriptRoot\..\build-win")
    $env:PROJ_INSTALL_DIR = (Get-ForceResolvePath "$env:BUILD_ROOT\proj-build") 
    $env:DOWNLOADS_DIR = (Get-ForceResolvePath "$env:BUILD_ROOT\downloads") 
    $env:GDAL_SOURCE = "$env:BUILD_ROOT\gdal-source"
    $env:HDF_SOURCE = "$env:BUILD_ROOT\hdf-source"
    $env:HDF_INSTALL_DIR = "$env:BUILD_ROOT\hdf-build"
    $env:HDF_CMAKE_TMP = "$env:BUILD_ROOT\hdf-cmake-temp"
    $env:GDAL_DATA = "$env:GDAL_INSTALL_DIR\share\gdal"
    $env:GDAL_DRIVER_PATH = "$env:GDAL_INSTALL_DIR\share\gdal"
    $env:PROJ_LIB = "$env:PROJ_INSTALL_DIR\share\proj"
    $env:GdalCmakeBuild = "$env:BUILD_ROOT\gdal-cmake-temp"
    $env:GDAL_INSTALL_DIR = "$env:BUILD_ROOT\gdal-build"
    $env:VCPKG_MANIFEST_ROOT = (Get-ForceResolvePath "$PSScriptRoot\..\shared")
    $env:VCPKG_INSTALL_ROOT = "$env:BUILD_ROOT\vcpkg\installed"
    $env:VCPKG_LOCKFILE = "$env:VCPKG_MANIFEST_ROOT\vcpkg-lock.json"
    $env:VCPKG_INSTALLED = "$env:VCPKG_INSTALL_ROOT\x64-windows"
    $env:VCPKG_INSTALLED_PKGCONFIG = "$env:VCPKG_INSTALLED\lib\pkgconfig"   
    
    $env:WEBP_ROOT = "$env:BUILD_ROOT\third-party\$webpArchiveName"
    $env:BUILD_ROOT = (Get-ForceResolvePath "$PSScriptRoot\..\build-win")
    $env:7Z_ROOT = (Get-ForceResolvePath "$env:BUILD_ROOT\7z")
    Add-EnvPath $env:7Z_ROOT
    $env:VCPKG_ROOT_GDAL = (Get-ForceResolvePath "$env:BUILD_ROOT\vcpkg")
    Add-EnvPath $env:VCPKG_ROOT_GDAL -Prepend
}

function Get-WindowsBuildSignature {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component
    )

    Set-GdalVariables

    $root = Get-ForceResolvePath "$PSScriptRoot\.."
    # Overlay port files are build inputs: win/vcpkg-makefile.vc passes them to vcpkg install,
    # so changing one must invalidate reuse
    $overlayPortFiles = @(Get-ChildItem -LiteralPath "$root/win/vcpkg-ports" -Recurse -File |
        Sort-Object FullName | ForEach-Object { $_.FullName })
    $commonInputs = Get-FileSignatures -Root $root -Paths (@(
        "$root/shared/GdalCore.opt",
        "$root/shared/swig.lock",
        "$root/win/install.ps1",
        "$root/win/fetch-makefile.vc",
        "$root/win/functions.psm1",
        "$root/win/partials.psm1",
        "$root/win/vc-runtime.ps1",
        "$root/win/vcpkg-makefile.vc",
        "$root/shared/vcpkg-configuration.json",
        "$root/shared/vcpkg-lock.json",
        "$root/shared/patch/CMakeLists.txt.patch",
        "$root/win/spatialite-proj-db.patch"
    ) + $overlayPortFiles)

    $manifestInput = if ($env:VCPKG_MANIFEST_HASH) {
        "vcpkg-manifest=$env:VCPKG_MANIFEST_HASH"
    } else {
        Get-FileSignatures -Root $root -Paths @("$root/shared/vcpkg.json")
    }

    switch ($Component) {
        "vcpkg" {
            $componentData = @(
                "component=vcpkg",
                "vcpkgCommit=$env:VCPKG_COMMIT_VER",
                "triplet=x64-windows"
            )
        }
        "hdf" {
            $componentData = @(
                "component=hdf",
                "hdfVersion=$env:HDF_VERSION",
                "generator=$env:VS_VERSION",
                "architecture=$env:CMAKE_ARCHITECTURE"
            )
        }
        "proj" {
            $projPrefix = (Get-Item -LiteralPath $env:VCPKG_INSTALLED -ErrorAction Stop).FullName
            $projInputs = Get-ProjStageFiles | ForEach-Object { Join-Path $projPrefix $_ }
            $componentData = @(
                "component=proj",
                "projVersion=$env:PROJ_VERSION"
            ) + @(Get-FileSignatures -Root $projPrefix -Paths $projInputs)
        }
        "gdal" {
            $componentData = @(
                "component=gdal",
                "gdalVersion=$env:GDAL_VERSION",
                "gdalSource=$(Get-GitHeadOrDefault -RepositoryPath $env:GDAL_SOURCE -DefaultValue $env:GDAL_COMMIT_VER)",
                "projSignature=$(Get-WindowsBuildSignature -Component proj)"
            )
        }
        default {
            throw "Unknown build component: $Component"
        }
    }

    $inputs = (@($componentData) + @($commonInputs) + @($manifestInput)) -join "`n"
    return Get-BuildSignatureHash $inputs
}

function Get-WindowsBuildOutputFiles {
    param ([string] $Component)

    if ($Component -eq 'vcpkg') {
        Get-VcpkgInstalledLists | ForEach-Object { $_.FullName }
        return
    }
    $prefix = switch ($Component) {
        "hdf" { $env:HDF_INSTALL_DIR }
        "proj" { $env:PROJ_INSTALL_DIR }
        "gdal" { $env:GDAL_INSTALL_DIR }
    }
    if ($prefix -and (Test-Path -LiteralPath $prefix -PathType Container)) {
        Get-ChildItem -LiteralPath $prefix -Recurse -File -Force -ErrorAction Stop | ForEach-Object { $_.FullName }
    }
    if ($Component -eq 'gdal') {
        # Packaging copies the generated C# files. MSBuild's temporary files are
        # neither needed nor checked as part of the installed GDAL outputs.
        foreach ($binding in @('const', 'gdal', 'osr', 'ogr')) {
            $directory = "$env:GdalCmakeBuild/swig/csharp/$binding"
            if (Test-Path -LiteralPath $directory -PathType Container) {
                Get-ChildItem -LiteralPath $directory -Filter '*.cs' -File -ErrorAction Stop | ForEach-Object { $_.FullName }
            }
        }
    }
}

function Test-WindowsBuildReuse {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component,
        [Parameter(Mandatory = $true)]
        [string[]] $RequiredPaths,
        [Parameter(Mandatory = $true)]
        [string] $Message,
        [string] $Signature = (Get-WindowsBuildSignature -Component $Component)
    )

    $outputFiles = @(Get-WindowsBuildOutputFiles -Component $Component)
    if (Test-BuildStateStamp -Component $Component -Signature $Signature -RequiredPaths $RequiredPaths -OutputFiles $outputFiles) {
        if ($Component -eq 'vcpkg' -and -not (Test-VcpkgInstalledInventory)) {
            return $false
        }
        Write-BuildInfo "$Component build signature $Signature restored from stamp"
        Write-BuildStep $Message
        $env:BUILD_TIMING_STATE = 'restored from stamp'
        return $true
    }

    return $false
}

function Save-WindowsBuildReuse {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component,
        [string[]] $RequiredPaths = @(),
        [string] $Signature
    )

    $currentSignature = Get-WindowsBuildSignature -Component $Component
    if ($Signature -and $Signature -ne $currentSignature) {
        throw "$Component build inputs changed before the stamp could be saved."
    }
    Save-BuildStateStamp -Component $Component -Signature $currentSignature `
        -RequiredPaths $RequiredPaths -OutputFiles @(Get-WindowsBuildOutputFiles -Component $Component)
}

function Get-7ZipInstallation {   
    Write-BuildStep "Checking for 7z installation"
    New-FolderIfNotExists $env:7Z_ROOT 
    $env:7Z_URL = "https://www.7-zip.org/a/7z2501-extra.7z"
    if (-Not (Test-Path -Path "$env:7Z_ROOT\7za.exe" -PathType Leaf)) { 
        # 7zr.exe is the standalone 7z-only extractor; it unpacks the 7za console build.
        Invoke-WebRequest "https://www.7-zip.org/a/7zr.exe" -OutFile "$env:7Z_ROOT\7zr.exe"
        Invoke-WebRequest "$env:7Z_URL" -OutFile "$env:7Z_ROOT\7z.7z"
        exec { & "$env:7Z_ROOT\7zr.exe" x "$env:7Z_ROOT\7z.7z" "-o$env:7Z_ROOT" -y }
        Write-BuildStep "Installed 7z into $env:7Z_ROOT"
    }
    else {
        Write-BuildStep "7z is available at $env:7Z_ROOT"
    }
    $env:PATH += ";$env:7Z_ROOT"
}

function Resolve-GdalThidpartyLibs {
    New-FolderIfNotExistsAndSetCurrentLocation $env:DOWNLOADS_DIR
    Write-BuildStep "Checking for ZSTD, Webp, Deflate libraries"
    $env:LIBZSTD_ZIP = "libzstd.zip"
    if (-Not (Test-Path -Path $env:LIBZSTD_ZIP -PathType Leaf)) { 
        Invoke-WebRequest "$env:LIBZSTD_URL" -OutFile "$env:LIBZSTD_ZIP" 
    }
    $env:LIBWEBP_ZIP = "libwebp.zip"
    if (-Not (Test-Path -Path $env:LIBWEBP_ZIP -PathType Leaf)) { 
        Invoke-WebRequest "$env:LIBWEBP_URL" -OutFile "$env:LIBWEBP_ZIP" 
    }
    $env:LIBDEFLATE_ZIP = "libdeflate.zip"
    if (-Not (Test-Path -Path $env:LIBDEFLATE_ZIP -PathType Leaf)) { 
        Invoke-WebRequest "$env:LIBDEFLATE_URL" -OutFile "$env:LIBDEFLATE_ZIP" 
    }
    
    New-FolderIfNotExistsAndSetCurrentLocation "$env:BUILD_ROOT\third-party"
    exec { 7za x "$env:DOWNLOADS_DIR\$env:LIBWEBP_ZIP" -aoa }
    exec { 7za x "$env:DOWNLOADS_DIR\$env:LIBDEFLATE_ZIP" -aoa }
    exec { 7za x "$env:DOWNLOADS_DIR\$env:LIBZSTD_ZIP" -aoa }
}

function Get-VcpkgInstalledLists {
    $directory = Join-Path $env:VCPKG_INSTALL_ROOT 'vcpkg/info'
    if (Test-Path -LiteralPath $directory -PathType Container) {
        Get-ChildItem -LiteralPath $directory -Filter '*_x64-windows.list' -File -ErrorAction Stop
    }
}

function Test-VcpkgInstalledInventory {
    $lists = @(Get-VcpkgInstalledLists)
    if (-not (Test-Path -LiteralPath "$env:VCPKG_INSTALL_ROOT/vcpkg/status" -PathType Leaf) -or
        -not ($lists.Name -like 'proj_*_x64-windows.list')) {
        Write-BuildInfo 'The vcpkg install is missing its status file or PROJ inventory'
        return $false
    }

    $root = (Get-Item -LiteralPath $env:VCPKG_INSTALL_ROOT -ErrorAction Stop).FullName
    foreach ($list in $lists) {
        foreach ($entry in [IO.File]::ReadLines($list.FullName)) {
            $path = [IO.Path]::Combine($root, $entry)
            if (-not [IO.File]::Exists($path) -and -not [IO.Directory]::Exists($path)) {
                Write-BuildInfo "The vcpkg install is missing $entry from $($list.Name)"
                return $false
            }
        }
    }
    return $true
}

function Get-VcpkgInstallation {
    param (
        [bool] $bootstrapVcpkg = $true
    )

    # Force VCPKG_ROOT to a workspace-local path to avoid VS's bundled vcpkg under Program Files
    if (-not $env:VCPKG_ROOT_GDAL -or ($env:VCPKG_ROOT_GDAL -notlike "$env:BUILD_ROOT*")) {
        $env:VCPKG_ROOT_GDAL = (Get-ForceResolvePath "$env:BUILD_ROOT\vcpkg")
    }

    if ($null -eq $env:VCPKG_DEFAULT_BINARY_CACHE) {
        $env:VCPKG_DEFAULT_BINARY_CACHE = "$env:BUILD_ROOT\vcpkg-cache"
    }
    New-FolderIfNotExists $env:VCPKG_DEFAULT_BINARY_CACHE

    if (Test-WindowsBuildReuse -Component "vcpkg" `
            -RequiredPaths @(
                "$env:VCPKG_ROOT_GDAL\vcpkg.exe",
                "$env:VCPKG_INSTALLED\include",
                "$env:VCPKG_INSTALLED\lib"
            ) `
            -Message "Reusing cached VCPKG installation and installed packages") {
        return
    }

    Remove-BuildStateStamp -Component "vcpkg"
    Write-BuildStep "Checking for VCPKG installation"    
    if ($bootstrapVcpkg) {
        Get-CloneAndCheckoutCleanGitRepo https://github.com/Microsoft/vcpkg.git master $env:VCPKG_ROOT_GDAL
    }
    if (-Not (Test-Path -Path "$env:VCPKG_ROOT_GDAL/vcpkg.exe" -PathType Leaf)) { 
        Write-BuildInfo "Installing VCPKG" 
        exec { & "$env:VCPKG_ROOT_GDAL\bootstrap-vcpkg.bat" }
    }
    else {
        Write-BuildInfo "VCPKG is already installed"
    }    
}

function Install-VcpkgPackagesSharedConfig {
    param (
        [bool] $installVcpkgPackages = $true
    )
    
    if ($installVcpkgPackages) {
        Confirm-CurlOverlayVersion
        if (Test-WindowsBuildReuse -Component "vcpkg" `
                -RequiredPaths @(
                    "$env:VCPKG_ROOT_GDAL\vcpkg.exe",
                    "$env:VCPKG_INSTALLED\include",
                    "$env:VCPKG_INSTALLED\lib"
                ) `
                -Message "Skipping VCPKG manifest install because cached packages are up to date") {
            return
        }

        Remove-BuildStateStamp -Component "vcpkg"
        if ((Test-Path -LiteralPath $env:VCPKG_INSTALL_ROOT -PathType Container) -and -not (Test-VcpkgInstalledInventory)) {
            # vcpkg can report a package as installed even when its files are missing.
            Write-BuildStep 'Removing the incomplete vcpkg install before restoring packages'
            Remove-Item -LiteralPath $env:VCPKG_INSTALL_ROOT -Recurse -Force -ErrorAction Stop
        }
        Write-BuildInfo "Installing Windows dependencies from shared manifest $env:VCPKG_MANIFEST_ROOT\vcpkg.json with lock $env:VCPKG_LOCKFILE"
        exec { & nmake -f ./vcpkg-makefile.vc install_requirements }
        Confirm-CurlTlsBackends
        if (-not (Test-VcpkgInstalledInventory)) { throw 'vcpkg installed an incomplete package tree.' }
        Save-WindowsBuildReuse -Component "vcpkg"
    }
}

# Overlay ports ignore the "overrides" of the manifest, so on Windows the overlay port
# win/vcpkg-ports/curl wins over the curl entry in shared/vcpkg.json. A curl bump that
# misses the overlay would leave Windows on the old curl without any error, so fail
# when the two versions differ. port-version is not compared: the overlay keeps its own
# port-version above the upstream one on purpose.
function Confirm-CurlOverlayVersion {
    param (
        [string] $ManifestPath = (Join-Path $PSScriptRoot '../shared/vcpkg.json'),
        [string] $OverlayManifestPath = (Join-Path $PSScriptRoot 'vcpkg-ports/curl/vcpkg.json')
    )

    foreach ($path in @($ManifestPath, $OverlayManifestPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "curl overlay version check: $path not found"
        }
    }

    $manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
    $override = @($manifest.overrides | Where-Object { $_.name -eq 'curl' }) | Select-Object -First 1
    $overlay = Get-Content -LiteralPath $OverlayManifestPath -Raw | ConvertFrom-Json
    [string] $overrideVersion = $override.version
    [string] $overlayVersion = $overlay.version
    if ([string]::IsNullOrWhiteSpace($overrideVersion)) {
        throw "curl overlay version check: no curl version in the overrides of $ManifestPath"
    }
    if ([string]::IsNullOrWhiteSpace($overlayVersion)) {
        throw "curl overlay version check: no version in $OverlayManifestPath"
    }
    if ($overrideVersion -ne $overlayVersion) {
        throw ("curl overlay version drift: the curl override in $ManifestPath is $overrideVersion, " +
            "but the overlay port in $OverlayManifestPath is $overlayVersion. On Windows the overlay " +
            "port wins over the override, so refresh win/vcpkg-ports/curl from the upstream port for " +
            "the new version (see CONTRIBUTING.md) or fix the override.")
    }
    Write-BuildInfo "curl overlay port matches the shared manifest override: $overlayVersion"
}

# libcurl is built with Schannel and OpenSSL (win/vcpkg-ports/curl): Schannel must
# be the default backend (#284) and OpenSSL must stay available as the
# CURL_SSL_BACKEND=openssl opt-in (#294). In a MultiSSL build "curl -V" lists every
# backend and puts the inactive ones in parentheses, for example
# "curl 8.22.0 (x86_64-pc-win32) libcurl/8.22.0 (OpenSSL/3.5.2) Schannel zlib/1.3.1",
# and "OpenSSL/3.5.2 (Schannel)" when CURL_SSL_BACKEND=openssl is set.
# The same overlay makes Schannel revocation checks best effort
# (schannel-revoke-best-effort.patch, #294). That default also covers HTTPS proxy
# connections: CURLOPT_SSL_OPTIONS replaces it for the origin and
# CURLOPT_PROXY_SSL_OPTIONS for the proxy. "curl -V" cannot show it, only the
# Windows test for #294 in CommonTests covers it.
# Returns the problems found; an empty result means the output is as expected.
function Get-CurlTlsBackendProblems {
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]] $VersionOutput,

        # The backend that must be active; the other one must be listed in parentheses
        [ValidateSet('Schannel', 'OpenSSL')]
        [string] $Active = 'Schannel'
    )

    if (@($VersionOutput | Where-Object { $_ -match '\S' }).Count -eq 0) {
        return @("curl -V output was empty")
    }

    # [string] turns a missing line into "", so the -notmatch checks below fail it
    [string] $versionLine = $VersionOutput | Where-Object { $_ -match '^curl \S+ .*libcurl/' } | Select-Object -First 1
    if (-not $versionLine) {
        return @("curl -V output has no 'curl <version> ... libcurl/<version>' line")
    }
    [string] $featuresLine = $VersionOutput | Where-Object { $_ -like 'Features:*' } | Select-Object -First 1

    $activePattern = @{ Schannel = '(^|\s)Schannel(\s|$)'; OpenSSL = '(^|\s)OpenSSL/[^\s)]+(\s|$)' }
    $inactivePattern = @{ Schannel = '\(Schannel\)'; OpenSSL = '\(OpenSSL/[^)]+\)' }
    $inactive = 'OpenSSL'
    if ($Active -eq 'OpenSSL') {
        $inactive = 'Schannel'
    }

    $problems = @()
    if ($versionLine -notmatch $activePattern[$Active]) {
        $problems += "$Active is not the active TLS backend"
    }
    if ($versionLine -notmatch $inactivePattern[$inactive]) {
        $problems += "$inactive is not available as an inactive TLS backend"
    }
    if ($featuresLine -notmatch '(^|\s)MultiSSL(\s|$)') {
        $problems += "MultiSSL is missing from the curl features"
    }
    return $problems
}

# Runs "curl -V" with CURL_SSL_BACKEND set to $Backend, or removed when $Backend is $null.
# The variable and PATH are restored afterwards, so nothing leaks into the rest of the build.
function Invoke-CurlVersion {
    param (
        [Parameter(Mandatory = $true)]
        [string] $CurlExe,

        [AllowNull()]
        $Backend = $null
    )

    $savedBackend = $env:CURL_SSL_BACKEND
    $savedPath = $env:PATH
    try {
        $env:CURL_SSL_BACKEND = $Backend
        # curl.exe must find libcurl.dll and its dependencies in bin, they are not necessarily next to it
        $env:PATH = "$env:VCPKG_INSTALLED\bin;$env:PATH"
        $output = @(& $CurlExe -V 2>&1 | ForEach-Object { "$_" })
        $exitCode = $LASTEXITCODE
    }
    finally {
        $env:CURL_SSL_BACKEND = $savedBackend
        $env:PATH = $savedPath
    }
    return [pscustomobject]@{ Output = $output; ExitCode = $exitCode }
}

function Confirm-CurlTlsBackends {
    $curlExe = "$env:VCPKG_INSTALLED\tools\curl\curl.exe"
    if (-not (Test-Path -LiteralPath $curlExe -PathType Leaf)) {
        throw "curl TLS backend check: $curlExe not found (curl[tool] feature)"
    }

    $checks = @(
        # The compiled default, not a backend chosen by the environment
        @{ Label = "default"; Backend = $null; Active = "Schannel" },
        # The documented opt-in must really switch the backend
        @{ Label = "CURL_SSL_BACKEND=openssl"; Backend = "openssl"; Active = "OpenSSL" }
    )
    foreach ($check in $checks) {
        $result = Invoke-CurlVersion -CurlExe $curlExe -Backend $check.Backend
        $result.Output | ForEach-Object { Write-BuildInfo "curl -V ($($check.Label)): $_" }
        if ($result.ExitCode -ne 0) {
            throw "curl TLS backend check ($($check.Label)): '$curlExe -V' exited with code $($result.ExitCode)"
        }
        $problems = @(Get-CurlTlsBackendProblems -VersionOutput $result.Output -Active $check.Active)
        if ($problems.Count -gt 0) {
            throw "curl TLS backend check failed ($($check.Label)): $($problems -join '; ')"
        }
    }
    Write-BuildInfo "curl TLS backends OK: Schannel is the default, CURL_SSL_BACKEND=openssl selects OpenSSL"
}

function Get-ProjStageFiles {
    $lists = @(Get-VcpkgInstalledLists | Where-Object { $_.Name -like 'proj_*_x64-windows.list' })
    if ($lists.Count -ne 1) {
        throw 'Expected one installed PROJ inventory for x64-windows. Reinstall the vcpkg manifest packages.'
    }
    $headers = @(foreach ($entry in [IO.File]::ReadLines($lists[0].FullName)) {
        if ($entry -like 'x64-windows/include/proj/*' -and -not $entry.EndsWith('/')) {
            $entry.Substring('x64-windows/'.Length)
        }
    })
    if ($headers.Count -eq 0) {
        throw "The vcpkg PROJ inventory $($lists[0].Name) has no C++ headers under include/proj."
    }
    $files = @("bin/proj_$($env:PROJ_VERSION.Split('.')[0]).dll", 'share/proj/proj.db', 'include/proj.h',
        'include/proj_constants.h', 'include/proj_experimental.h', 'include/proj_symbol_rename.h',
        'include/projapps_lib.h', 'include/geodesic.h') + $headers
    foreach ($file in $files) {
        if (-not (Test-Path -LiteralPath (Join-Path $env:VCPKG_INSTALLED $file) -PathType Leaf)) {
            throw "The vcpkg PROJ installation is incomplete. Missing $file in $env:VCPKG_INSTALLED."
        }
    }
    return $files
}

function Stage-Proj {
    param([bool] $cleanProjBuild = $true)

    # SpatiaLite already links vcpkg's PROJ. Use that same installation for
    # GDAL and stage its files in the prefix consumed by the packagers.
    $files = @(Get-ProjStageFiles)
    $version = (('MAJOR', 'MINOR', 'PATCH') | ForEach-Object {
        $match = Select-String -LiteralPath "$env:VCPKG_INSTALLED/include/proj.h" -Pattern "^#define PROJ_VERSION_$_\s+(\d+)"
        if (-not $match) { throw "Missing PROJ_VERSION_$_ in the vcpkg proj.h" }
        $match.Matches[0].Groups[1].Value
    }) -join '.'
    if ($version -ne $env:PROJ_VERSION) {
        throw "vcpkg installed PROJ $version, expected $env:PROJ_VERSION from GdalCore.opt."
    }

    $projDll = "proj_$($version.Split('.')[0]).dll"
    $requiredPaths = @($files | ForEach-Object { Join-Path $env:PROJ_INSTALL_DIR $_ })
    $signature = Get-WindowsBuildSignature -Component "proj"
    if (Test-WindowsBuildReuse -Component "proj" -RequiredPaths $requiredPaths -Signature $signature `
            -Message "Skipping PROJ $version staging because cached outputs are up to date") {
        return
    }

    Remove-BuildStateStamp -Component "proj"
    if ($cleanProjBuild -and (Test-Path -LiteralPath $env:PROJ_INSTALL_DIR)) {
        Remove-Item -LiteralPath $env:PROJ_INSTALL_DIR -Recurse -Force -ErrorAction Stop
    }
    foreach ($file in $files) {
        $destination = Join-Path $env:PROJ_INSTALL_DIR $file
        New-FolderIfNotExists (Split-Path -Parent $destination)
        Copy-Item -LiteralPath (Join-Path $env:VCPKG_INSTALLED $file) -Destination $destination -Force -ErrorAction Stop
    }
    Save-WindowsBuildReuse -Component "proj" -RequiredPaths $requiredPaths -Signature $signature
    Write-BuildStep "Staged vcpkg PROJ $version ($projDll and proj.db) from $env:VCPKG_INSTALLED"
}

function Get-GdalVersion {
    return (Get-Content "$env:GDAL_SOURCE\VERSION")
}

function Build-Hdf {
    $hdfPrefix = $env:HDF_INSTALL_DIR.Replace('\', '/')
    $requiredPaths = @(
        "$hdfPrefix/include/hdf.h",
        "$hdfPrefix/include/hfile.h",
        "$hdfPrefix/include/mfhdf.h",
        "$hdfPrefix/include/h4config.h",
        "$hdfPrefix/lib/hdf.lib",
        "$hdfPrefix/lib/mfhdf.lib",
        "$hdfPrefix/bin/hdf.dll",
        "$hdfPrefix/bin/mfhdf.dll"
    )
    if (Test-WindowsBuildReuse -Component "hdf" -RequiredPaths $requiredPaths `
            -Message "Skipping HDF4 $env:HDF_VERSION rebuild because cached outputs are up to date") {
        return
    }

    Remove-BuildStateStamp -Component "hdf"
    Set-Location $PSScriptRoot
    exec { nmake -f fetch-makefile.vc fetch-hdf }
    foreach ($directory in @($env:HDF_CMAKE_TMP, $env:HDF_INSTALL_DIR)) {
        if (Test-Path -LiteralPath $directory) { Remove-Item -LiteralPath $directory -Recurse -Force }
    }

    $vcpkgPrefix = $env:VCPKG_INSTALLED.Replace('\', '/')
    Write-BuildStep "Configuring HDF4 $env:HDF_VERSION from $env:HDF_SOURCE"
    exec {
        cmake -G "$env:VS_VERSION" -A $env:CMAKE_ARCHITECTURE -S "$env:HDF_SOURCE" -B "$env:HDF_CMAKE_TMP" `
            -DCMAKE_INSTALL_PREFIX="$hdfPrefix" -DCMAKE_CONFIGURATION_TYPES=Release `
            -DCMAKE_PREFIX_PATH="$vcpkgPrefix" `
            -DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF -DCMAKE_FIND_USE_SYSTEM_PACKAGE_REGISTRY=OFF `
            -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DBUILD_TESTING=OFF `
            -DHDF4_BUILD_TOOLS=OFF -DHDF4_BUILD_EXAMPLES=OFF -DHDF4_NO_PACKAGES=ON `
            -DHDF4_ALLOW_EXTERNAL_SUPPORT=NO -DHDF4_ENABLE_SZIP_SUPPORT=ON `
            -DZLIB_INCLUDE_DIR:PATH="$vcpkgPrefix/include" `
            -DZLIB_LIBRARY_RELEASE:FILEPATH="$vcpkgPrefix/lib/z.lib" `
            -DJPEG_INCLUDE_DIR:PATH="$vcpkgPrefix/include" `
            -DJPEG_LIBRARY_RELEASE:FILEPATH="$vcpkgPrefix/lib/jpeg.lib" `
            -Dlibaec_DIR:PATH="$vcpkgPrefix/share/libaec"
    }
    foreach ($macro in @("H4_HAVE_LIBJPEG", "H4_HAVE_LIBZ", "H4_HAVE_LIBSZ")) {
        if (-not (Select-String -LiteralPath "$env:HDF_CMAKE_TMP/h4config.h" -Pattern "^#define $macro 1$" -Quiet)) {
            throw "HDF4 configure did not enable $macro with the vcpkg dependencies."
        }
    }

    Write-BuildStep "Building HDF4 $env:HDF_VERSION shared libraries"
    exec { cmake --build "$env:HDF_CMAKE_TMP" -j $env:CMAKE_PARALLEL_JOBS --config Release --target install }
    Save-WindowsBuildReuse -Component "hdf" -RequiredPaths $requiredPaths
    Write-BuildStep "Installed HDF4 $env:HDF_VERSION at $hdfPrefix"
}

function Reset-GdalSourceBindings {

    # remove swig/csharp/[gdal|ogr|osr|const]/obj folders
    $env:GdalCsharpBindings = "$env:GdalCmakeBuild\swig\csharp\gdal\obj"
    $env:OgrCsharpBindings = "$env:GdalCmakeBuild\swig\csharp\ogr\obj"
    $env:OsrCsharpBindings = "$env:GdalCmakeBuild\swig\csharp\osr\obj"
    $env:ConstCsharpBindings = "$env:GdalCmakeBuild\swig\csharp\const\obj"

    Write-BuildInfo "Cleaning up GDAL source bindings..."
    Remove-Item -Path $env:GdalCsharpBindings -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $env:OgrCsharpBindings -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $env:OsrCsharpBindings -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -Path $env:ConstCsharpBindings -Recurse -Force -ErrorAction SilentlyContinue
    Write-BuildInfo "GDAL source bindings were cleaned up"
}

function Get-GdalOpenExrCMakeEntries {
    # GDAL's FindOpenEXR module looks for unsuffixed library names. The MSVC
    # vcpkg ports install versioned import libraries without unversioned aliases.
    $vcpkgPrefix = $env:VCPKG_INSTALLED.Replace('\', '/')
    "OpenEXR_INCLUDE_DIR:PATH=$vcpkgPrefix/include/OpenEXR"
    "Imath_INCLUDE_DIR:PATH=$vcpkgPrefix/include/Imath"

    $libraryNames = [ordered]@{
        OpenEXR_LIBRARY = "OpenEXR"
        OpenEXR_UTIL_LIBRARY = "OpenEXRUtil"
        OpenEXR_HALF_LIBRARY = "Imath"
        OpenEXR_IEX_LIBRARY = "Iex"
    }
    foreach ($library in $libraryNames.GetEnumerator()) {
        $file = @(Get-ChildItem -LiteralPath "$vcpkgPrefix/lib" -File -Filter "$($library.Value)*.lib" |
            Where-Object Name -Match "^$($library.Value)(-\d+_\d+)?\.lib$")
        if ($file.Count -ne 1) {
            throw "Expected one vcpkg import library for $($library.Value) in $vcpkgPrefix/lib, found $($file.Count)."
        }
        "$($library.Key):FILEPATH=$vcpkgPrefix/lib/$($file[0].Name)"
    }
}

function Confirm-GdalCMakeCache {
    param([string] $CacheFile, [string[]] $OpenExrEntries, [string[]] $SpatialiteEntries, [string[]] $HdfEntries)

    if (-not (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
        throw "CMakeCache.txt not found at $cacheFile"
    }
    # GDAL's option() turns the -D value into a typed BOOL entry; requiring the
    # type proves GDAL consumed the option, not just that we passed it.
    if (-not (Select-String -Path $cacheFile -Pattern "^GDAL_USE_GEOTIFF_INTERNAL:BOOL=(ON|TRUE|1)$" -Quiet)) {
        throw "GDAL_USE_GEOTIFF_INTERNAL is not a configured BOOL set to ON: GDAL would link an external libgeotiff."
    }
    Write-BuildStep "Verified CMake cache: GDAL uses its internal GeoTIFF library"

    # The libkml port is static, so verify its paths at configure time.
    $vcpkgPrefix = $env:VCPKG_INSTALLED.Replace('\', '/')
    $cacheLines = @(Get-Content -LiteralPath $cacheFile | ForEach-Object { $_.Replace('\', '/') })
    foreach ($entry in @(
            "LIBKML_INCLUDE_DIR:PATH=$vcpkgPrefix/include",
            "LIBKML_BASE_LIBRARY:FILEPATH=$vcpkgPrefix/lib/kmlbase.lib",
            "LIBKML_DOM_LIBRARY:FILEPATH=$vcpkgPrefix/lib/kmldom.lib",
            "LIBKML_ENGINE_LIBRARY:FILEPATH=$vcpkgPrefix/lib/kmlengine.lib",
            "LIBKML_MINIZIP_LIBRARY:FILEPATH=$vcpkgPrefix/lib/minizip.lib",
            "LIBKML_URIPARSER_LIBRARY:FILEPATH=$vcpkgPrefix/lib/uriparser.lib",
            "EXPAT_DIR:PATH=$vcpkgPrefix/share/expat",
            "ZLIB_INCLUDE_DIR:PATH=$vcpkgPrefix/include",
            "ZLIB_LIBRARY_RELEASE:FILEPATH=$vcpkgPrefix/lib/z.lib"
        )) {
        if ($entry -notin $cacheLines -or -not (Test-Path -LiteralPath ($entry -split '=', 2)[1])) {
            throw "CMake did not resolve the required vcpkg dependency: $entry"
        }
        Write-BuildInfo $entry
    }
    foreach ($option in @("GDAL_USE_LIBKML", "GDAL_USE_EXPAT", "GDAL_USE_ZLIB", "GDAL_USE_ZLIB_INTERNAL", "RENAME_INTERNAL_ZLIB_SYMBOLS")) {
        if (-not (Select-String -Path $cacheFile -Pattern "^${option}:BOOL=(ON|TRUE|1)$" -Quiet)) {
            throw "$option is not a configured BOOL set to ON."
        }
    }
    Write-BuildStep "Verified CMake cache: LIBKML headers and libraries (including minizip and uriparser) point to vcpkg; LIBKML is enabled and internal zlib symbols are renamed"

    # Check additional cache paths from pkg-config or CMake package discovery,
    # including OpenEXRCore's libdeflate and OpenJPH dependencies.
    $vcpkgRoot = [IO.Path]::GetFullPath($vcpkgPrefix).Replace('\', '/').TrimEnd('/')
    foreach ($line in $cacheLines) {
        if ($line -notmatch '^(?!#|//)[^:=]*(?:OpenEXR|Imath|Deflate|OpenJPH)[^:=]*:[^=]+=(.*)$') { continue }
        foreach ($value in $Matches[1] -split ';') {
            if ($value -notmatch '^(?:[A-Za-z]:)?/') { continue }
            $path = [IO.Path]::GetFullPath($value).Replace('\', '/').TrimEnd('/')
            if ($path -ne $vcpkgRoot -and -not $path.StartsWith("$vcpkgRoot/", [StringComparison]::OrdinalIgnoreCase)) {
                throw "CMake resolved an OpenEXR dependency outside the vcpkg install: $line"
            }
        }
    }
    foreach ($entry in $OpenExrEntries) {
        if ($entry -notin $cacheLines -or -not (Test-Path -LiteralPath ($entry -split '=', 2)[1])) {
            throw "CMake did not resolve the required vcpkg dependency: $entry"
        }
        Write-BuildInfo $entry
    }
    foreach ($option in @("GDAL_USE_OPENEXR", "GDAL_ENABLE_DRIVER_EXR")) {
        if (-not (Select-String -Path $cacheFile -Pattern "^${option}:BOOL=(ON|TRUE|1)$" -Quiet)) {
            throw "$option is not a configured BOOL set to ON."
        }
    }
    Write-BuildStep "Verified CMake cache: OpenEXR and Imath point to vcpkg and the EXR driver is enabled"

    foreach ($entry in $SpatialiteEntries) {
        if ($entry -notin $cacheLines -or -not (Test-Path -LiteralPath ($entry -split '=', 2)[1])) {
            throw "CMake did not resolve the required vcpkg dependency: $entry"
        }
        Write-BuildInfo $entry
    }
    foreach ($option in @("GDAL_USE_SPATIALITE", "GDAL_USE_FREEXL", "GDAL_USE_LIBXML2")) {
        if (-not (Select-String -Path $cacheFile -Pattern "^${option}:BOOL=(ON|TRUE|1)$" -Quiet)) {
            throw "$option is not a configured BOOL set to ON."
        }
    }
    Write-BuildStep "Verified CMake cache: SpatiaLite, FreeXL, LibXml2 and PROJ point to vcpkg"

    foreach ($entry in $HdfEntries) {
        if ($entry -notin $cacheLines -or -not (Test-Path -LiteralPath ($entry -split '=', 2)[1])) {
            throw "CMake did not resolve the required HDF4 dependency: $entry"
        }
        Write-BuildInfo $entry
    }
    foreach ($option in @("GDAL_USE_HDF4", "GDAL_ENABLE_DRIVER_HDF4")) {
        if (-not (Select-String -Path $cacheFile -Pattern "^${option}:BOOL=(ON|TRUE|1)$" -Quiet)) {
            throw "$option is not a configured BOOL set to ON."
        }
    }
    Write-BuildStep "Verified CMake cache: GDAL uses HDF4 $env:HDF_VERSION from $env:HDF_INSTALL_DIR"
}

function Build-Gdal {
    param (
        [bool] $cleanGdalBuild = $true,
        [bool] $cleanGdalIntermediate = $true,
        [bool] $fetchGdal = $true
    )
    Set-GdalVariables 
    $env:PATH = "$env:PROJ_INSTALL_DIR\bin;$env:VCPKG_INSTALLED\bin;$env:HDF_INSTALL_DIR\bin;$env:PATH"
    $env:CMAKE_INSTALL_PREFIX = "-DCMAKE_INSTALL_PREFIX=$env:GDAL_INSTALL_DIR"
    $env:MYSQL_LIBRARY = "-DMYSQL_LIBRARY=$env:VCPKG_INSTALLED\lib\libmysql.lib"
    $env:MYSQL_INCLUDE_DIR_ARG = "-DMYSQL_INCLUDE_DIR=$env:VCPKG_INSTALLED\include\mysql"
    $env:WEBP_INCLUDE = "-DWEBP_INCLUDE_DIR=$env:WEBP_ROOT\include"
    $env:WEBP_LIB = "-DWEBP_LIBRARY=$env:WEBP_ROOT\lib\libwebp.lib"

    $env:Poppler_INCLUDE_DIR = "-DPoppler_INCLUDE_DIR=$env:VCPKG_INSTALLED\include\poppler"
    $env:Poppler_LIBRARY = "-DPoppler_LIBRARY=$env:VCPKG_INSTALLED\lib\poppler.lib"
    $env:TIFF_INCLUDE_DIR = "-DTIFF_INCLUDE_DIR=$env:VCPKG_INSTALLED\include\tiff"
    $env:TIFF_LIBRARY = "-DTIFF_LIBRARY_RELEASE=$env:VCPKG_INSTALLED\lib\tiff.lib"

    # Use the command-line root so the environment variable remains available to CMake.
    $env:PG_ROOT_ARG = "-DPostgreSQL_ROOT=$env:VCPKG_INSTALLED"

    $env:XERCES_INCLUDE_ARG = "-DXercesC_INCLUDE_DIR:PATH=$env:VCPKG_INSTALLED\include"
    $env:XERCES_LIBRARY_ARG = "-DXercesC_LIBRARY:FILEPATH=$env:VCPKG_INSTALLED\lib\xerces-c_3.lib"

    # The vcpkg HDF5 port supplies the shared szip runtime via libaec and
    # its cpp feature supplies the C++ API requested when GDAL detects KEA.
    #
    # HDF5_ROOT alone makes FindHDF5 find the 2.x config file and read the version,
    # but HDF5 2.x's hdf5-config.cmake sets variables with a lowercase "hdf5_"
    # prefix that FindHDF5 doesn't map to the expected uppercase "HDF5_INCLUDE_DIR",
    # leaving HDF5_INCLUDE_DIRS empty. Pre-setting HDF5_C_INCLUDE_DIR and
    # HDF5_CXX_INCLUDE_DIR as cache variables bypasses the broken extraction.
    $env:HDF5_ROOT_ARG = "-DHDF5_ROOT=$env:VCPKG_INSTALLED"
    $env:HDF5_C_INCLUDE_ARG = "-DHDF5_C_INCLUDE_DIR:PATH=$env:VCPKG_INSTALLED\include"
    $env:HDF5_CXX_INCLUDE_ARG = "-DHDF5_CXX_INCLUDE_DIR:PATH=$env:VCPKG_INSTALLED\include"
    $env:NETCDF_ROOT_ARG = "-DnetCDF_ROOT=$env:VCPKG_INSTALLED"
    $env:CFITSIO_ROOT_ARG = "-DCFITSIO_ROOT=$env:VCPKG_INSTALLED"

    # The build cache omits gdal-source. Check out the source first so the stamp
    # compares the same commit on a fresh runner and after compilation.
    if ($fetchGdal) {
        Set-Location $PSScriptRoot
        Write-BuildInfo "Fetching GDAL source"
        exec { nmake -f fetch-makefile.vc fetch-gdal }
    }

    $requiredPaths = @(
        "$env:GDAL_INSTALL_DIR/bin/gdal.dll",
        "$env:GDAL_INSTALL_DIR/bin/gdal.exe",
        "$env:GDAL_INSTALL_DIR/bin/gdalinfo.exe",
        "$env:GDAL_INSTALL_DIR/bin/ogrinfo.exe",
        "$env:GDAL_INSTALL_DIR/bin/gdal-config",
        "$env:GDAL_INSTALL_DIR/include/gdal.h",
        "$env:GDAL_INSTALL_DIR/lib/gdal.lib",
        "$env:GDAL_INSTALL_DIR/share/gdal/gdalvrt.xsd",
        "$env:GDAL_INSTALL_DIR/share/csharp/gdalconst_wrap.dll",
        "$env:GDAL_INSTALL_DIR/share/csharp/gdal_wrap.dll",
        "$env:GDAL_INSTALL_DIR/share/csharp/osr_wrap.dll",
        "$env:GDAL_INSTALL_DIR/share/csharp/ogr_wrap.dll",
        "$env:GdalCmakeBuild/swig/csharp/const/GdalConstPINVOKE.cs",
        "$env:GdalCmakeBuild/swig/csharp/gdal/GdalPINVOKE.cs",
        "$env:GdalCmakeBuild/swig/csharp/osr/OsrPINVOKE.cs",
        "$env:GdalCmakeBuild/swig/csharp/ogr/OgrPINVOKE.cs"
    )
    $signature = Get-WindowsBuildSignature -Component "gdal"
    if (Test-WindowsBuildReuse -Component "gdal" -RequiredPaths $requiredPaths -Signature $signature `
            -Message "Skipping GDAL rebuild because cached outputs are up to date") {
        return
    }

    Remove-BuildStateStamp -Component "gdal"
    Write-BuildStep "Configuring GDAL"
    Set-Location "$env:BUILD_ROOT"
    Reset-GdalSourceBindings

    if ($cleanGdalBuild) {
        Write-BuildInfo "Cleaning GDAL build folder"
        if (Test-Path -Path "$env:BUILD_ROOT\gdal-build" -PathType Container) {
            Remove-Item -LiteralPath "$env:BUILD_ROOT\gdal-build" -Recurse -Force -ErrorAction Stop
        } 
    }
    
    if ($cleanGdalIntermediate -and (Test-Path -LiteralPath $env:GdalCmakeBuild -PathType Container)) {
        Write-BuildInfo "Cleaning GDAL intermediate folder"
        Remove-Item -LiteralPath $env:GdalCmakeBuild -Recurse -Force -ErrorAction Stop
    }
    
    Set-Location "$PSScriptRoot"

    if ((Test-Path -Path "$env:GdalCmakeBuild\CMakeCache.txt" -PathType Leaf)) {
        Write-BuildInfo "Removing build cache (CMakeCache.txt)"
        Remove-Item "$env:GdalCmakeBuild\CMakeCache.txt"  -ErrorAction SilentlyContinue
    }

    Set-Location "$env:GDAL_SOURCE"

    Remove-Item -Path $env:GDAL_SOURCE/autotest -Recurse -Force  -ErrorAction SilentlyContinue
    # Apply the CMake patch to remove redundant compile steps.
    git apply "$PSScriptRoot\..\shared\patch\CMakeLists.txt.patch"
    # Check the reverse patch first so a retry with -fetchGdal:$false can use
    # the already-patched source tree.
    $spatialitePatch = "$PSScriptRoot\spatialite-proj-db.patch"
    git apply --reverse --check $spatialitePatch 2>$null
    if ($LASTEXITCODE -ne 0) { exec { git apply $spatialitePatch } }

    New-FolderIfNotExistsAndSetCurrentLocation $env:GdalCmakeBuild
    New-FolderIfNotExists "$PSScriptRoot\..\nuget"
    
    $env:ARCH_FLAGS = "/arch:AVX2 /Ob2 /Oi /Os /Oy /w"
    # disabling KEA driver as it causes build issues on Windows
    # https://github.com/OSGeo/gdal/blob/3b232ee17d8f3d93bf3535b77fbb436cb9a9c2e0/.github/workflows/windows_build.yml#L178

    $openExrEntries = @(Get-GdalOpenExrCMakeEntries)
    $openExrArgs = @($openExrEntries | ForEach-Object { "-D$_" })
    $vcpkgPrefix = $env:VCPKG_INSTALLED.Replace('\', '/')
    $hdfPrefix = $env:HDF_INSTALL_DIR.Replace('\', '/')
    # Limit FindHDF4 to the Release import libraries for all generator configurations.
    $hdfEntries = @(
        "HDF4_INCLUDE_DIR:PATH=$hdfPrefix/include",
        "HDF4_df_LIBRARY_RELEASE:FILEPATH=$hdfPrefix/lib/hdf.lib",
        "HDF4_df_LIBRARY_DEBUG:FILEPATH=$hdfPrefix/lib/hdf.lib",
        "HDF4_mfhdf_LIBRARY_RELEASE:FILEPATH=$hdfPrefix/lib/mfhdf.lib",
        "HDF4_mfhdf_LIBRARY_DEBUG:FILEPATH=$hdfPrefix/lib/mfhdf.lib",
        "HDF4_szip_LIBRARY_RELEASE:FILEPATH=$vcpkgPrefix/lib/szip.lib",
        "HDF4_szip_LIBRARY_DEBUG:FILEPATH=$vcpkgPrefix/lib/szip.lib"
    )
    $hdfArgs = @($hdfEntries | ForEach-Object { "-D$_" })
    $spatialiteEntries = @(
        "SPATIALITE_INCLUDE_DIR:PATH=$vcpkgPrefix/include",
        "SPATIALITE_LIBRARY:FILEPATH=$vcpkgPrefix/lib/spatialite.lib",
        "FREEXL_INCLUDE_DIR:PATH=$vcpkgPrefix/include",
        "FREEXL_LIBRARY:FILEPATH=$vcpkgPrefix/lib/freexl.lib",
        "LIBXML2_INCLUDE_DIR:PATH=$vcpkgPrefix/include/libxml2",
        "LIBXML2_LIBRARY:FILEPATH=$vcpkgPrefix/lib/libxml2.lib",
        "PROJ_DIR:PATH=$vcpkgPrefix/share/proj"
    )
    foreach ($entry in $spatialiteEntries) {
        if (-not (Test-Path -LiteralPath ($entry -split '=', 2)[1])) {
            throw "Missing vcpkg configure input: $entry"
        }
    }
    foreach ($header in @(
            'spatialite.h', 'spatialite/gg_advanced.h', 'freexl.h',
            'libxml2/libxml/catalog.h', 'libxml2/libxml/parser.h', 'libxml2/libxml/parserInternals.h',
            'libxml2/libxml/tree.h', 'libxml2/libxml/xmlschemas.h', 'libxml2/libxml/xmlversion.h',
            'libxml2/libxml/xpath.h', 'libxml2/libxml/xpathInternals.h'
        )) {
        if (-not (Test-Path -LiteralPath "$vcpkgPrefix/include/$header" -PathType Leaf)) {
            throw "Missing vcpkg header: $vcpkgPrefix/include/$header"
        }
    }
    $spatialiteArgs = @($spatialiteEntries | ForEach-Object { "-D$_" })
    # FindOpenEXR's path-based imported targets omit the vcpkg targets' DLL
    # usage requirements, including dllimport for Imath's half lookup table.
    # FindHDF4 likewise omits the HDF4 shared targets' dllimport definition.
    $gdalCFlags = "$env:ARCH_FLAGS /DH4_BUILT_AS_DYNAMIC_LIB"
    $gdalCxxFlags = "$gdalCFlags /DOPENEXR_DLL /DIMATH_DLL"
    # OpenEXRCore uses vcpkg's libdeflate DLL. Keep GDAL's optional direct
    # libdeflate support disabled, as in the existing Windows build.

    # vcpkg's MSVC libkml port is static, with dynamic minizip, uriparser,
    # Expat and zlib dependencies. Pin all FindLibKML paths (including its
    # helpers) to vcpkg and reuse the existing vcpkg Expat and zlib DLLs.
    # Keep GDAL's internal zlib symbols renamed and its cpl_* minizip symbols
    # isolated from libkml's external dependencies.
    cmake -G "$env:VS_VERSION" -A $env:CMAKE_ARCHITECTURE "$env:GDAL_SOURCE" `
        $env:CMAKE_INSTALL_PREFIX -DCMAKE_BUILD_TYPE=Release -Wno-dev `
        -DCMAKE_C_FLAGS="$gdalCFlags" `
        -DCMAKE_CXX_FLAGS="$gdalCxxFlags" `
        -DCMAKE_PREFIX_PATH="$env:VCPKG_INSTALLED" `
        -DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF `
        -DCMAKE_FIND_USE_SYSTEM_PACKAGE_REGISTRY=OFF `
        -DGDAL_USE_OPENEXR=ON `
        -DGDAL_ENABLE_DRIVER_EXR=ON `
        -DGDAL_USE_DEFLATE=OFF `
        @openExrArgs `
        -DGDAL_FIND_PACKAGE_PROJ_MODE=CONFIG `
        -DGDAL_USE_SPATIALITE=ON `
        -DGDAL_USE_FREEXL=ON `
        -DGDAL_USE_LIBXML2=ON `
        @spatialiteArgs `
        -DGDAL_USE_ARCHIVE=ON `
        -DARCHIVE_INCLUDE_DIR="$env:VCPKG_INSTALLED\include" `
        -DARCHIVE_LIBRARY="$env:VCPKG_INSTALLED\lib\archive.lib" `
        -DGDAL_USE_EXPRTK=ON `
        -DExprTk_INCLUDE_DIR="$env:VCPKG_INSTALLED\include" `
        -DGDAL_USE_MUPARSER=ON `
        -DMUPARSER_INCLUDE_DIR="$env:VCPKG_INSTALLED\include" `
        -DMUPARSER_LIBRARY="$env:VCPKG_INSTALLED\lib\muparser.lib" `
        -DGDAL_USE_AVIF=ON `
        -DAVIF_INCLUDE_DIR="$env:VCPKG_INSTALLED\include" `
        -DAVIF_LIBRARY="$env:VCPKG_INSTALLED\lib\avif.lib" `
        -DGDAL_USE_HEIF=ON `
        -DHEIF_INCLUDE_DIR="$env:VCPKG_INSTALLED\include" `
        -DHEIF_LIBRARY="$env:VCPKG_INSTALLED\lib\heif.lib" `
        $env:WEBP_INCLUDE  $env:WEBP_LIB `
        $env:MYSQL_LIBRARY $env:MYSQL_INCLUDE_DIR_ARG `
        $env:Poppler_INCLUDE_DIR $env:Poppler_LIBRARY `
        $env:PG_ROOT_ARG `
        -DGDAL_USE_POSTGRESQL=ON `
        $env:XERCES_INCLUDE_ARG `
        $env:XERCES_LIBRARY_ARG `
        -DGDAL_USE_XERCESC=ON `
        -DGDAL_USE_HDF4=ON -DGDAL_ENABLE_DRIVER_HDF4=ON `
        "-DHDF4_COMPONENTS:STRING=df;mfhdf;szip" `
        @hdfArgs `
        $env:HDF5_ROOT_ARG `
        $env:HDF5_C_INCLUDE_ARG `
        $env:HDF5_CXX_INCLUDE_ARG `
        $env:NETCDF_ROOT_ARG `
        $env:CFITSIO_ROOT_ARG `
        -DGDAL_USE_HDF5=ON `
        -DGDAL_USE_NETCDF=ON `
        -DGDAL_USE_CFITSIO=ON `
        -DGDAL_USE_MYSQL=ON `
        -DGDAL_USE_KEA=OFF `
        -DGDAL_USE_LIBKML=ON `
        -DLIBKML_INCLUDE_DIR:PATH="$env:VCPKG_INSTALLED\include" `
        -DLIBKML_BASE_LIBRARY:FILEPATH="$env:VCPKG_INSTALLED\lib\kmlbase.lib" `
        -DLIBKML_DOM_LIBRARY:FILEPATH="$env:VCPKG_INSTALLED\lib\kmldom.lib" `
        -DLIBKML_ENGINE_LIBRARY:FILEPATH="$env:VCPKG_INSTALLED\lib\kmlengine.lib" `
        -DLIBKML_MINIZIP_LIBRARY:FILEPATH="$env:VCPKG_INSTALLED\lib\minizip.lib" `
        -DLIBKML_URIPARSER_LIBRARY:FILEPATH="$env:VCPKG_INSTALLED\lib\uriparser.lib" `
        -DGDAL_USE_EXPAT=ON `
        -DEXPAT_DIR:PATH="$env:VCPKG_INSTALLED\share\expat" `
        -DGDAL_USE_ZLIB=ON `
        -DZLIB_INCLUDE_DIR:PATH="$env:VCPKG_INSTALLED\include" `
        -DZLIB_LIBRARY_RELEASE:FILEPATH="$env:VCPKG_INSTALLED\lib\z.lib" `
        -DGDAL_USE_ZLIB_INTERNAL=ON `
        -DRENAME_INTERNAL_ZLIB_SYMBOLS=ON `
        -DGDAL_USE_GEOTIFF_INTERNAL=ON `
        -DCMAKE_DISABLE_FIND_PACKAGE_GeoTIFF=ON `
        -DGDAL_CSHARP_APPS=ON `
        -DGDAL_CSHARP_TESTS=OFF `
        -DGDAL_CSHARP_BUILD_NUPKG=OFF `
        -DBUILD_CSHARP_BINDINGS=ON `
        -DBUILD_JAVA_BINDINGS=OFF `
        -DBUILD_PYTHON_BINDINGS=OFF
    if ($LASTEXITCODE -ne 0) { throw "GDAL CMake configure failed (exit code $LASTEXITCODE)" }

    Confirm-GdalCMakeCache -CacheFile "$env:GdalCmakeBuild\CMakeCache.txt" -OpenExrEntries $openExrEntries -SpatialiteEntries $spatialiteEntries -HdfEntries $hdfEntries

    Write-BuildStep "Building GDAL"
    exec { cmake --build . -j $env:CMAKE_PARALLEL_JOBS --config Release --target install }

    # remove source. this was added by GDAL
    exec { dotnet nuget remove source local }
    # Normalize the installed script before capturing the immutable output set.
    Write-FixShellScriptOnWindows -shellScriptPath "$env:GDAL_INSTALL_DIR/bin/gdal-config" -variableName "CONFIG_DEP_LIBS"
    Save-WindowsBuildReuse -Component "gdal" -RequiredPaths $requiredPaths -Signature $signature
    Write-BuildStep "GDAL was built successfully"
}

function Build-GenerateProjectFiles {
    param (
        [string] $packageVersion,
        [bool] $preRelease = $false
    )
    Set-GdalVariables
    $geosPc = Join-Path $env:VCPKG_INSTALLED_PKGCONFIG 'geos.pc'
    $versionLines = @(Select-String -LiteralPath $geosPc -Pattern '^[ \t]*Version[ \t]*:(.*)$' -ErrorAction Stop)
    if ($versionLines.Count -ne 1) {
        throw "Expected exactly one Version field in $geosPc, found $($versionLines.Count)."
    }
    $geosVersion = $versionLines[0].Matches[0].Groups[1].Value.Trim()
    if ($geosVersion -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:(?:[a-z]|[-+][a-z0-9])[a-z0-9]*(?:[.+-][a-z0-9]+)*)?$') {
        throw "Invalid GEOS version '$geosVersion' in $geosPc."
    }

    $preReleaseVal = if ($preRelease) { "true" } else { "false" }

    # generate project files for C# bindings
    Set-Location "$PSScriptRoot/../unix"
    Write-BuildStep "Generating project files for GDAL C# bindings"
    exec { & $env:GitBash -c "make -f generate-projects-makefile CAT_NAME=win RUNTIME_PACKAGE_PARTIAL=WindowsRuntime TARGET_OS=win BUILD_NUMBER_TAIL=$packageVersion GEOS_VERSION=$geosVersion BUILD_ARCH=$env:CMAKE_ARCHITECTURE PRERELEASE=$preReleaseVal" }
    Confirm-WindowsPackageVersions -GeosVersion $geosVersion
}

function Confirm-WindowsPackageVersions {
    param([string] $GeosVersion)

    $versions = [ordered]@{ GDAL = $env:GDAL_VERSION; PROJ = $env:PROJ_VERSION; GEOS = $GeosVersion }
    $targetPath = "$PSScriptRoot/../shared/bundle/targets/win.opt"
    $targetOptions = Get-Content -LiteralPath $targetPath -ErrorAction Stop
    foreach ($dependency in $versions.Keys) {
        $version = $versions[$dependency]
        $entries = @($targetOptions -clike "${dependency}_VERSION=*")
        if (-not $version -or $entries.Count -ne 1 -or $entries[0] -cne "${dependency}_VERSION=$version") {
            throw "Expected ${dependency}_VERSION=$version in $targetPath."
        }
    }

    $descriptionDependencies = [ordered]@{
        'windowsruntime' = $versions.Keys
        'cli.win' = @('GDAL')
        'loader' = @('GDAL')
    }
    foreach ($name in $descriptionDependencies.Keys) {
        $projectPath = "$PSScriptRoot/../package-build/gdalcore.$name.final.csproj"
        $project = [xml](Get-Content -LiteralPath $projectPath -Raw -ErrorAction Stop)
        $description = $project.SelectSingleNode('/Project/PropertyGroup/Description').InnerText
        if ($description -match '\b[\w.-]+[ \t]+\(\s*\)') {
            throw "Empty dependency version '$($Matches[0])' in $projectPath."
        }
        foreach ($dependency in $descriptionDependencies[$name]) {
            $expected = "$dependency ($($versions[$dependency]))"
            if ($description -cnotmatch "\b$([regex]::Escape($expected))") {
                throw "Expected $expected in the description of $projectPath."
            }
        }

        $releaseNotes = $project.SelectSingleNode('/Project/PropertyGroup/PackageReleaseNotes').InnerText
        $noteLines = $releaseNotes -split '\r?\n' | ForEach-Object { $_.Trim() }
        foreach ($dependency in $versions.Keys) {
            $expected = "- $dependency $($versions[$dependency])"
            if ($noteLines -cnotcontains $expected) {
                throw "Expected '$expected' in the release notes of $projectPath."
            }
        }
    }
    Write-BuildStep "Verified Windows runtime package metadata: GEOS ($GeosVersion)"
}

# libferry copies gdal.dll, the wrappers, the tools and every DLL they need, and renames
# the bundled ones to <name>-maxrev.dll (#253, see README.md). A DLL found in none of the
# search folders fails the build.
function Copy-NativeFiles {
    $ErrorActionPreference = 'Stop'
    # The whole runtime set ships, also the DLLs that nothing imports.
    $vcRuntime = @((Get-VcRuntimeDllSources).Values)

    # The only DLL that may come from System32: gdal.dll imports the ODBC driver.
    $imageLibs = "$env:BUILD_ROOT\image-libs"
    New-FolderIfNotExists $imageLibs
    Copy-Item -LiteralPath "$([Environment]::SystemDirectory)\msodbcsql17.dll" -Destination $imageLibs -Force

    # Leave out proj-build\bin: it repeats vcpkg's PROJ DLL, and libferry refuses two copies.
    $vcpkgBin = "$env:VCPKG_INSTALLED\bin"
    $searchRoots = @($vcRuntime | Split-Path -Parent | Select-Object -Unique) +
        @("$env:GDAL_INSTALL_DIR\bin", $vcpkgBin, "$env:HDF_INSTALL_DIR\bin", $imageLibs)
    $searchArgs = @($searchRoots | ForEach-Object { '--search-root', $_ })
    $wrappersAndTools = @(Get-ChildItem "$env:GDAL_INSTALL_DIR\share\csharp\*_wrap.dll", "$env:GDAL_INSTALL_DIR\bin\*.exe")
    $seeds = @("$env:GDAL_INSTALL_DIR\bin\gdal.dll") + $vcRuntime + $wrappersAndTools.FullName
    exec {
        & python "$PSScriptRoot\..\shared\scripts\libferry.py" --rid win-x64 `
            --output "$PSScriptRoot\..\package-build" $searchArgs $seeds
    }

    $projDll = "$vcpkgBin\proj_$($env:PROJ_VERSION.Split('.')[0]).dll"
    $projImports = & dumpbin /nologo /dependents $projDll
    foreach ($name in 'libcurl.dll', 'tiff.dll') {
        if (-not ($projImports -match "^\s*$([regex]::Escape($name))$")) {
            throw "$projDll must import $name to retain network and GeoTIFF grid support."
        }
    }
}

function Build-CsharpBindings {
    param (
        [bool] $isDebug = $false,
        [bool] $preRelease = $false,
        [string] $packageVersion
    )
    Set-GdalVariables
    Write-BuildStep "Building GDAL C# bindings"

    Get-VisualStudioVars

    Set-Location $PSScriptRoot

    Write-GdalFormats

    Set-Location $PSScriptRoot

    exec { & nmake -f collect-deps-makefile.vc }
    Copy-NativeFiles

    Build-GenerateProjectFiles -packageVersion $packageVersion -preRelease $preRelease

    Set-Location $PSScriptRoot
    Invoke-BuildTiming 'Pack' {
        if ($isDebug) {
            exec { & nmake -f publish-makefile.vc pack-dev DEBUG=1 PACKAGE_BUILD_NUMBER=$packageVersion }
        }
        else {
            exec { & nmake -f publish-makefile.vc pack PACKAGE_BUILD_NUMBER=$packageVersion }
        }
    }
}

function Convert-ToUnixPath($path) {
    $unixPath = $path -replace "\\", "/"
    if ($unixPath -match "^([a-zA-Z]):") {
        $unixPath = $unixPath -replace "^([a-zA-Z]):", { "/$($matches[1].ToLower())" }
    }
    if ($unixPath -match "\s") {
        $unixPath = "`"$unixPath`""
    }
    return $unixPath
}

function Write-GdalFormats {
    Set-GdalVariables

    $runtimeSources = Get-VcRuntimeDllSources
    $runtimeDirectories = @((Split-Path $runtimeSources['vcruntime140.dll'] -Parent), (Split-Path $runtimeSources['vcomp140.dll'] -Parent))
    $dllDirectories = $runtimeDirectories + @("$env:GDAL_INSTALL_DIR\bin", "$env:VCPKG_INSTALLED\bin", "$env:HDF_INSTALL_DIR\bin", "$env:PROJ_INSTALL_DIR\bin")
    $originalPath = [System.Environment]::GetEnvironmentVariable("PATH", [System.EnvironmentVariableTarget]::Process)
    $newPath = ($dllDirectories -join ";") + ";" + $originalPath 
    [System.Environment]::SetEnvironmentVariable("PATH", $newPath, [System.EnvironmentVariableTarget]::Process)

    $formats_path = (Get-ForceResolvePath "$PSScriptRoot\..\tests\gdal-formats\formats-win") 
    New-FolderIfNotExists $formats_path
    
    Set-Location "$env:GDAL_INSTALL_DIR\bin" 
    try {
        $rasterFormats = & .\gdalinfo.exe --formats
        if ($LASTEXITCODE -ne 0 -or -not ($rasterFormats -match '^\s+EXR\s+-raster-')) {
            throw "gdalinfo --formats failed or did not report the required EXR driver (exit code $LASTEXITCODE)."
        }
        $rasterFormats | Set-Content $formats_path\gdal-formats-win-raster.txt -Force
        (& .\ogrinfo.exe --formats) | Set-Content $formats_path\gdal-formats-win-vector.txt -Force

        (& $env:GitBash -c "./gdal-config --formats") | Set-Content -Path "$formats_path\gdal-formats-win.txt" -Force
    }
    catch {
        Write-BuildError "Failed to write GDAL formats"
        Write-BuildError $_.Exception.Message
        throw
    }
    finally {
        [System.Environment]::SetEnvironmentVariable("PATH", $originalPath, [System.EnvironmentVariableTarget]::Process)
    }
    $checker = Convert-ToUnixPath "$PSScriptRoot/../shared/scripts/check-driver-regression.sh"
    $formatsUnix = Convert-ToUnixPath $formats_path
    & $env:GitBash -c "bash $checker win $env:CMAKE_ARCHITECTURE $formatsUnix"
    if ($LASTEXITCODE -ne 0) { throw "Windows driver regression check failed" }
    Write-BuildStep "Windows driver regression check passed: all baseline drivers are present"
}

function  Write-FixShellScriptOnWindows {
    param (
        [string] $shellScriptPath, 
        [string] $variableName
    )
    $shellScriptContent = Get-Content -Path $shellScriptPath -Raw
    $pattern = [regex]::Escape($variableName) + '="([^""].*)"'
    if ($shellScriptContent -match $pattern) {
        $value = $matches[1]
        if ($value.Contains("\(") -or $value.Contains('\"')) {
            Write-Output "Variable $variableName already fixed in the script."
            return
        }
        $paths = $value -split ' (?=(?:[^"]*"[^"]*")*[^"]*$)'
        $escapedPaths = $paths | ForEach-Object {
            $_.Replace(" ", "\\ ").Replace("(", "\(").Replace(")", "\)").Replace('"', '\"');
        }
        $escapedValue = ($escapedPaths -join ' ')
        $newLine = "$variableName=""$escapedValue"""
        $shellScriptContent = $shellScriptContent -replace "$variableName=""[^""].*""", $newLine
        Set-Content -Path $shellScriptPath -Value $shellScriptContent
    
        Write-Output "Shell script has been updated successfully."
    
    }
    else {
        Write-Output "Variable $variableName not found in the script."
    }
}
