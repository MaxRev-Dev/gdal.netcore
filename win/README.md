## Windows build scripts for GDAL

## Table of contents

- [Windows build scripts for GDAL](#windows-build-scripts-for-gdal)
  * [Prerequisites:](#prerequisites)
  * [Building: (in PowerShell)](#building-in-powershell)
  * [Troubleshooting dependencies:](#troubleshooting-dependencies)

Table of contents generated with [markdown-toc](http://ecotrust-canada.github.io/markdown-toc/).

In this folder contains Powershell and NMake scripts for building Windows runtime packages.

### Prerequisites:

1. [Visual Studio Build Tools (with ATL)](https://visualstudio.microsoft.com/thank-you-downloading-visual-studio/?sku=BuildTools&rel=16). Recommended versions - vs16.0(2019) and vs17.0(2022) or greater (**nmake** and to retarget **libpng** to v143 toolset)

   The scripts locate it with `vswhere.exe`, which the Visual Studio Installer places in `%ProgramFiles(x86)%\Microsoft Visual Studio\Installer`. No PowerShell Gallery modules are needed.

The packaged MSVC runtime comes from the active toolset's `VCToolsRedistDir`
when that directory exists. Otherwise, the scripts use `vswhere.exe` to find
the latest installation, then the latest numeric version directory under
`VC\Redist\MSVC`, in `x64\Microsoft.VC14*.CRT`.
`vc-runtime.ps1` lists the runtime DLLs to ship, logs their source folder and
fails if any is missing. All of them ship, also those that nothing imports.

2. Python 3 as `python` on `PATH`, for `shared/scripts/libferry.py`.

3. [Microsoft ODBC Driver 17 for SQL Server](https://learn.microsoft.com/en-us/sql/connect/odbc/download-odbc-driver-for-sql-server). The package includes its `msodbcsql17.dll`, copied from System32.

4. [.NET Core SDK](https://dotnet.microsoft.com/en-us/download/dotnet/7.0) and [Nuget.exe](https://docs.microsoft.com/en-us/nuget/install-nuget-client-tools) - for building and publishing packages respectively.

The Windows build uses the same shared VCPKG manifest authority as Unix and macOS:

- `../shared/vcpkg.json`
- `../shared/vcpkg-configuration.json`
- `../shared/vcpkg-lock.json`

On Windows only, `vcpkg-ports/` holds overlay ports that win over the shared manifest
`overrides` (currently a patched `curl`, see `vcpkg-ports/curl/portfile.cmake`).

The Windows LIBKML driver uses the static vcpkg libkml port.
Its minizip DLL ships alongside the vcpkg Expat and zlib DLLs; uriparser ships
only if the static link still imports it. GDAL keeps its internal zlib and minizip
implementations with renamed symbols. The configure cache guard checks all LIBKML
paths.

Windows builds HDF4 from the shared source pin in `shared/GdalCore.opt`. Its
shared libraries use vcpkg's JPEG, zlib and libaec (szip) runtimes. GDAL links
the HDF4 build in `build-win/hdf-build`, and the runtime and native bundle ship
`hdf-maxrev.dll` and `mfhdf-maxrev.dll`.

The Windows manifest supplies SpatiaLite, FreeXL and LibXml2. The vcpkg PROJ
port replaces the standalone Windows PROJ build and retains curl and TIFF
support. GDAL and SpatiaLite link that same build. The Windows build checks
its version against `PROJ_VERSION` in `shared/GdalCore.opt`, which also pins
Linux and macOS. The package includes the matching `proj.db`, and the SQLite
driver gives SpatiaLite the database path selected by GDAL. Packaging checks
that the PROJ DLL imports curl and TIFF, and the native bundle step requires exactly one
renamed PROJ DLL in the NuGet package.

### Building: (in PowerShell)

1. Call `./install.ps1` to install all required packages and tools. <br/>
Possible options:
   ```powershell
    [bool] $cleanGdalBuild = $true,  # clean gdal-build folder (output) before build
    [bool] $cleanGdalIntermediate = $true, # clean gdal-cmake-temp (cache) folder
    [bool] $cleanProjBuild = $true, # clean proj-build before staging PROJ files from vcpkg
    [bool] $bootstrapVcpkg = $true, # bootstrap VCPKG from scratch
    [bool] $installVcpkgPackages = $true, # install VCPKG packages
    [bool] $isDebug = $false # build debug version of packages
    ```
   Example: 
   ```powershell 
   ./install.ps1 -cleanGdalBuild:$true -cleanGdalIntermediate:$true -isDebug:$true
   ```
This will install all required vcpkg packages and tools, build GDAL, and build runtime and core packages.

Native builds default to the logical processor count. Set the `CMAKE_PARALLEL_JOBS` environment variable to a positive integer before running `install.ps1` to override it. Vcpkg uses the same count unless `VCPKG_MAX_CONCURRENCY` is already set separately.

On CI, cache-warm runs restore the vcpkg archive cache separately from the Windows build-output cache. When the manifest and build inputs match, the build-state stamps allow the workflow to reuse cached vcpkg, HDF4 and GDAL outputs.

2. Call `./test.ps1` to test runtime and core packages. <br/> 
If everything runs smoothly, you can use a local nuget feed to include packages in your project.

### Troubleshooting dependencies:

The driver regression check verifies that the baseline drivers are present.

Use **dumpbin** or [**dependency walker**](https://www.dependencywalker.com/) to check gdal's dependencies. Please ensure the tests are passing before bringing them to prod.

`Copy-NativeFiles` in `partials.psm1` stages the native files with [libferry](https://github.com/MaxRev-Dev/libferry), run by `shared/scripts/libferry.py`: it finds every DLL that `gdal.dll`, the wrappers and the CLI tools need, copies them and renames them. The script downloads a pinned release and refuses a wrong SHA-256; the version and hashes are at its top. DLLs are taken only from the GDAL, HDF4 and vcpkg builds and the Visual Studio redistributables, plus `msodbcsql17.dll` from System32. A DLL that is in none of them fails the build. libferry is a build tool and is not shipped.

Every bundled third-party DLL is renamed to `<name>-maxrev.dll` (for example `libcrypto-3-x64-maxrev.dll`, `z-maxrev.dll`, `proj_9-maxrev.dll`), and the import tables of every packaged binary (DLLs and tools) are rewritten to match. Windows binds imports by base name and reuses a same-named module that is already loaded, so without this a DLL from another application (already loaded, or found in System32/PATH) could be used instead of ours (see #253). Unique names also keep our DLLs from overwriting, or being overwritten by, same-named DLLs of other NuGet packages in the shared `runtimes/win-x64/native` output folder.

These keep their original names: `gdal.dll` and the SWIG `*_wrap.dll` (loaded by name from managed code and by consumers), the VC++ runtime and `msodbcsql17.dll` (Microsoft-signed redistributables), and any other Authenticode-signed DLL. Code that loads a bundled DLL by its old name (for example `NativeLibrary.Load("sqlite3.dll")`) no longer binds to our copy.

Have fun)

Contact me: [Telegram - MaxRev](http://t.me/maxrev)
