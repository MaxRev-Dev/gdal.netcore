function Invoke-BuildTiming {
    param([string] $Component, [scriptblock] $Action)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $started = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $env:BUILD_TIMING_STATE = 'executed'
    try { & $Action }
    catch { $env:BUILD_TIMING_STATE = 'failed'; throw }
    finally {
        $watch.Stop()
        try {
            New-Item -ItemType Directory -Force -Path $env:BUILD_ROOT | Out-Null
            $duration = $watch.Elapsed.TotalSeconds.ToString('F1', [cultureinfo]::InvariantCulture)
            Add-Content -Encoding utf8 -Path "$env:BUILD_ROOT\.ci-build-times.txt" -Value "$Component`t$duration`t$env:BUILD_TIMING_STATE`t$started"
        } catch { Write-Warning "Could not record timing: $_" }
    }
}

function exec {
    param ( [ScriptBlock] $ScriptBlock )
    & $ScriptBlock 2>&1 | ForEach-Object -Process { "$_" }
    if ($LastExitCode -ne 0) { $env:BUILD_TIMING_STATE = 'failed'; exit $LastExitCode }
}

function Write-BuildInfo {
    param ( [string] $Message )
    Write-Host "[INFO] GDAL.NETCORE >> $Message" -ForegroundColor White
}

function Write-BuildStep {
    param ( [string] $Message )
    Write-Host "[STEP] GDAL.NETCORE >> $Message" -ForegroundColor Green
}

function Write-BuildError {
    param ( [string] $Message )
    Write-Host "[ERROR] GDAL.NETCORE >> $Message" -ForegroundColor Red
}

function Write-BuildWarn {
    param ( [string] $Message )
    Write-Host "[WARN] GDAL.NETCORE >> $Message" -ForegroundColor Yellow
}

function Add-EnvPath {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path, 

        [Parameter(Mandatory = $False)]
        [Switch] $Prepend
    )

    if (Test-Path -path "$Path") { 
        $envPaths = $env:PATH -split ';'
        if ($envPaths -notcontains $Path) {
            if ($Prepend) {
                $envPaths = , $Path + $envPaths | Where-Object { $_ }
                $env:PATH = $envPaths -join ';'
            }
            else {
                $envPaths = $envPaths + $Path | Where-Object { $_ }
                $env:PATH = $envPaths -join ';'
            }
        }
    }
}

function Add-EnvVar {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Target,     

        [Parameter(Mandatory = $true)]
        [string] $Path,    

        [Parameter(Mandatory = $False)]
        [Switch] $Prepend
    )

    if (Test-Path -path "$Path") { 
        $envPaths = $Target -split ';'
        if ($envPaths -notcontains $Path) {
            if ($Prepend) {
                $envPaths = , $Path + $envPaths | Where-Object { $_ }
                return $envPaths -join ';'
            }
            else {
                $envPaths = $envPaths + $Path | Where-Object { $_ }
                return $envPaths -join ';'
            }
        }
    }
    return $Target
}

function Set-ReplaceContentInFiles {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Path,
        [Parameter(Mandatory = $true)]
        [string[]] $FileFilter, 
        [Parameter(Mandatory = $true)]
        [string[]] $What,
        [Parameter(Mandatory = $true)]
        [string] $With
    )
    $fileNames = Get-ChildItem -Path $Path -Recurse -Include $FileFilter
    foreach ($file in $fileNames) { 
        $content = [System.IO.File]::ReadAllText($file.FullName);  
        foreach ($whatTo in $What) { 
            $content = $content.Replace($whatTo, $with)
        } 
        [System.IO.File]::WriteAllText($file.FullName, $content)
    }
}
function Set-ReplaceContentInFilesByRegex {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Path,
        [Parameter(Mandatory = $true)]
        [string[]] $FileFilter, 
        [Parameter(Mandatory = $true)]
        [string[]] $Pattern,
        [Parameter(Mandatory = $true)]
        [string] $With
    )
    $fileNames = Get-ChildItem -Path $Path -Recurse -Include $FileFilter
    foreach ($file in $fileNames) { 
        # <input> -replace <original>, <substitute>
        $content = [System.IO.File]::ReadAllText($file.FullName);         
        $content = $content -replace $Pattern, $With            
        [System.IO.File]::WriteAllText($file.FullName, $content)
    }
}

function Get-VisualStudioVars {
    Write-BuildStep "Setting Visual Studio Environment"
    # vswhere.exe ships with the Visual Studio Installer (2017 and later) at a fixed path.
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if (!(Test-Path -Path $vswhere -PathType Leaf)) {
        throw "vswhere.exe was not found at '$vswhere'. Install Visual Studio or Build Tools with the C++ workload."
    }
    $vsPath = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath |
        Select-Object -First 1
    if (!$vsPath) {
        throw "No Visual Studio installation with the C++ x86/x64 build tools was found."
    }
    $vcvarsall = Join-Path $vsPath "VC\Auxiliary\Build\vcvarsall.bat"

    # Run vcvarsall in cmd and import the environment it leaves behind into this session.
    $marker = "__GDAL_NETCORE_VCVARS_ENV__"
    [string[]] $output = @(& cmd.exe /c " `"$vcvarsall`" $env:CMAKE_ARCHITECTURE && echo $marker&& set ")
    $exitCode = $LASTEXITCODE
    $markerIndex = [Array]::IndexOf($output, $marker)
    if ($exitCode -ne 0 -or $markerIndex -lt 0) {
        $output | Write-Host
        throw "vcvarsall.bat $env:CMAKE_ARCHITECTURE failed (exit code $exitCode)."
    }
    foreach ($line in ($output | Select-Object -Skip ($markerIndex + 1))) {
        if ($line -match '^([^=]+)=(.*)$') {
            Set-Item -Path "env:$($Matches[1])" -Value $Matches[2]
        }
    }
    Write-BuildStep "Visual Studio Environment was initialized"
}

function Clear-EnvPathDuplicates {
    $envPaths = $env:PATH -split ';' | Where-Object { $_ } | Select-Object -Unique
    $env:PATH = $envPaths -join ';'
}

function Reset-PsSession { 
    # clear current session as i'm testing this on a windows 11 machine. 
    Remove-Variable * -ErrorAction SilentlyContinue; 
    Remove-Module * 
    $error.Clear()
    # reload env path variable
    $env:PATH = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" `
        + [System.Environment]::GetEnvironmentVariable("Path", "User")  
}

function Install-PwshModuleRequirements {   
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    
    if (!(Get-Command choco -ErrorAction SilentlyContinue)) {
        exec { Set-ExecutionPolicy Bypass -Scope Process -Force; `
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072; `
        Invoke-Expression ((New-Object System.Net.WebClient).DownloadString('https://chocolatey.org/install.ps1')) }
    }

    if (!(Get-Command make -ErrorAction SilentlyContinue)) {
        exec { choco install -y --no-progress --force make } 
        Write-Information "GNUmake was installed"
    }
    
    if (!(Get-Command cmake -ErrorAction SilentlyContinue)) {
        exec { choco install cmake.install --force -y --no-progress --installargs '"ADD_CMAKE_TO_PATH=System"' } 
        Write-Information "CMake was installed"
    }

    # No PowerShell Gallery modules are required: Visual Studio is located with
    # vswhere.exe (Get-VisualStudioVars) and 7-Zip is unpacked with 7zr.exe
    # (Get-7ZipInstallation). Keep the bounded default repository registration below.

    # PowerShellGet can come up without PSGallery registered (its default
    # registration is skipped on a transient gallery/network failure).
    # Set-PSRepository cannot create a missing repository, so register it.
    for ($attempt = 1; !(Get-PSRepository -Name "PSGallery" -ErrorAction SilentlyContinue); $attempt++) {
        if ($attempt -gt 3) {
            throw "PSGallery is still not registered after $($attempt - 1) attempts"
        }
        try {
            Register-PSRepository -Default -ErrorAction Stop
        }
        catch {
            Write-Warning "Registering PSGallery failed (attempt $attempt): $_"
            Start-Sleep -Seconds 10
        }
    }

    $swigLockPath = Join-Path $PSScriptRoot "../shared/swig.lock"
    $swigLock = (Get-Content -Raw $swigLockPath).Trim() -split '\s+'
    if ($swigLock.Count -ne 2 -or $swigLock[0] -notmatch '^\d+\.\d+\.\d+$' -or $swigLock[1] -notmatch '^[0-9a-f]{64}$') {
        throw "Invalid SWIG lock file: $swigLockPath"
    }
    $requiredSwigVersion = $swigLock[0]
    $installedSwigVersion = if (Get-Command "swig" -ErrorAction SilentlyContinue) {
        $versionMatch = (& swig -version | Select-String -Pattern 'SWIG Version ([0-9.]+)').Matches
        if ($versionMatch.Count -gt 0) {
            $versionMatch[0].Groups[1].Value
        }
    }

    if ($installedSwigVersion -ne $requiredSwigVersion) {
        exec { choco install -y --no-progress --force --allow-downgrade swig --version $requiredSwigVersion }
    }

    $installedSwigVersion = (& swig -version | Select-String -Pattern 'SWIG Version ([0-9.]+)').Matches[0].Groups[1].Value
    if ($installedSwigVersion -ne $requiredSwigVersion) {
        throw "SWIG $requiredSwigVersion is required, but $installedSwigVersion is active."
    }
}

function New-FolderIfNotExistsAndSetCurrentLocation {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Path
    )
    if (!(Test-Path -Path $Path)) {
        New-Item -ItemType Directory -Path $Path
    }
    Set-Location -Path $Path
}

function New-FolderIfNotExists {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Path
    )
    if (-Not (Test-Path -Path $Path -PathType Container)) { 
        # create folder sdk 
        [System.IO.Directory]::CreateDirectory($Path) | Out-Null
    }      
}

function Get-CloneAndCheckoutCleanGitRepo {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Url, 
        [Parameter(Mandatory = $true)]
        [string] $Branch,
        [Parameter(Mandatory = $true)]
        [string] $CurrentPath 
    )
    
    Write-BuildStep "Cloning/updating Git repository from $Url (branch: $Branch)"
    Push-Location -StackName "gdal.netcore|root"
    
    try {
        New-FolderIfNotExistsAndSetCurrentLocation $CurrentPath

        $isEmpty = (Get-ChildItem $CurrentPath -ErrorAction SilentlyContinue | Measure-Object).Count -eq 0
        $isGitRepo = Test-Path -Path (Join-Path $CurrentPath ".git") -PathType Container
        if (-Not (Test-Path -Path $CurrentPath -PathType Container) -or $isEmpty -or -Not $isGitRepo) {
            Write-BuildInfo "Cloning repository into $CurrentPath"
            exec { git clone -b $Branch -c core.longpaths=true $Url . }
        } else {
            Write-BuildInfo "Repository already exists, updating..."
        }
        
        exec { git checkout -fq $Branch }
        exec { git reset --hard }
        exec { git clean -fdx }
        
        Write-BuildInfo "Repository ready at $CurrentPath"
    }
    catch {
        Write-BuildError "Failed to clone/update repository: $_"
        throw
    }
    finally {
        Pop-Location -StackName "gdal.netcore|root"
    }
}

function Get-ForceResolvePath {
    <#
    .SYNOPSIS
        Calls Resolve-Path but works for files that don't exist.
    .REMARKS
        From http://devhawk.net/blog/2010/1/22/fixing-powershells-busted-resolve-path-cmdlet
    #>
    param (
        [string] $FileName
    )

    $FileName = Resolve-Path $FileName -ErrorAction SilentlyContinue `
        -ErrorVariable _frperror
    if (-not($FileName)) {
        $FileName = $_frperror[0].TargetObject
    }

    return $FileName
}

function Get-PathRelative {
    param (
        [bool] $isDebug = $false,
        [string] $inputPath,
        [string] $relativePath
    )
    $path = $inputPath -replace [regex]::escape($env:BUILD_ROOT), $relativePath ;
    return $path -replace '\\', '/'
}

function Get-BuildStateStampPath {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component,
        [string] $BuildRoot = $env:BUILD_ROOT
    )

    if ([string]::IsNullOrWhiteSpace($BuildRoot)) {
        throw "BUILD_ROOT is not set"
    }

    return Join-Path $BuildRoot ".build-state-$Component.txt"
}

function Get-FileSignatures {
    param (
        [Parameter(Mandatory = $true)]
        [string[]] $Paths,
        [Parameter(Mandatory = $true)]
        [string] $Root
    )

    $signatures = foreach ($path in $Paths) {
        $relativePath = [IO.Path]::GetRelativePath($Root, $path).Replace('\', '/')
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
            "$relativePath=$hash"
        }
        else {
            "$relativePath=missing"
        }
    }

    return $signatures
}

function Get-GitHeadOrDefault {
    param (
        [Parameter(Mandatory = $true)]
        [string] $RepositoryPath,
        [Parameter(Mandatory = $true)]
        [string] $DefaultValue
    )

    if (Test-Path -Path (Join-Path $RepositoryPath ".git") -PathType Container) {
        $head = & git -C $RepositoryPath rev-parse HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($head)) {
            return $head.Trim()
        }
    }

    return $DefaultValue
}

function Test-BuildStateStamp {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component,
        [Parameter(Mandatory = $true)]
        [string] $Signature,
        [string[]] $RequiredPaths = @(),
        [string[]] $OutputFiles = @()
    )

    foreach ($path in $RequiredPaths) {
        if (-not (Test-Path -LiteralPath $path)) {
            Write-BuildInfo "$Component build signature $Signature has a missing output: $path"
            return $false
        }
    }

    $stampPath = Get-BuildStateStampPath -Component $Component
    if (-not (Test-Path -LiteralPath $stampPath -PathType Leaf)) {
        Write-BuildInfo "$Component build signature $Signature has no saved stamp"
        return $false
    }

    $stamp = @(Get-Content -LiteralPath $stampPath)
    if ($stamp.Count -ne 2 -or $stamp[0] -ne $Signature) {
        Write-BuildInfo "$Component build signature $Signature differs from saved stamp"
        return $false
    }
    if ($stamp[1] -ne (Get-BuildStateOutputSignature -OutputFiles $OutputFiles)) {
        Write-BuildInfo "$Component build signature $Signature has incomplete or changed outputs"
        return $false
    }

    Write-BuildInfo "$Component build signature $Signature restored from stamp"
    return $true
}

function Get-BuildStateOutputSignature {
    param ([string[]] $OutputFiles = @())

    $entries = if ($OutputFiles.Count -gt 0) {
        Get-FileSignatures -Root $env:BUILD_ROOT -Paths ($OutputFiles | Sort-Object -CaseSensitive)
    }
    return Get-BuildSignatureHash ($entries -join "`n")
}

function Get-BuildSignatureHash {
    param ([string] $Value)

    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Value)))
}

function Remove-BuildStateStamp {
    param ([Parameter(Mandatory = $true)] [string] $Component)

    $stampPath = Get-BuildStateStampPath -Component $Component
    if (Test-Path -LiteralPath $stampPath) {
        Remove-Item -LiteralPath $stampPath -Force -ErrorAction Stop
    }
}

function Save-BuildStateStamp {
    param (
        [Parameter(Mandatory = $true)]
        [string] $Component,
        [Parameter(Mandatory = $true)]
        [string] $Signature,
        [string[]] $RequiredPaths = @(),
        [string[]] $OutputFiles = @()
    )

    foreach ($path in $RequiredPaths) {
        if (-not (Test-Path -LiteralPath $path)) {
            throw "Cannot save $Component build stamp because an output is missing: $path"
        }
    }

    New-FolderIfNotExists $env:BUILD_ROOT
    $stampPath = Get-BuildStateStampPath -Component $Component
    $temporaryPath = "$stampPath.$([Guid]::NewGuid()).tmp"
    $outputSignature = Get-BuildStateOutputSignature -OutputFiles $OutputFiles
    try {
        Set-Content -LiteralPath $temporaryPath -Value @($Signature, $outputSignature) -ErrorAction Stop
        [IO.File]::Move($temporaryPath, $stampPath, $true)
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -Force
        }
    }
}
