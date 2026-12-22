# Building GDAL bindings on OSX (macOS)
 
  * [Prerequisites](#prerequisites)
    + [**1. Environment**](#1-environment)
    + [**2. Check for required libraries**](#2-check-for-required-libraries)
    + [**3. Compiling**](#3-compiling)
    + [**How to check dependencies:**](#6-how-to-check-dependencies)
    + [**Bundled library names**](#bundled-library-names)
    + [**macOS signing](#macos-signing)

## Prerequisites

1. Install [**homebrew**](https://docs.brew.sh/Installation) and [**macports**](https://www.macports.org/install.php) (for hdf4 hdf5 netcdf drivers).
2. Install base packages with `./before-install.sh`, then add the pinned SWIG to your shell:
   `export PATH="$HOME/.local/swig/bin:$PATH"`
3. Install [dotnet](https://dotnet.microsoft.com/en-us/download) to build Nuget packages

### **1. Environment**
There two types of builds **arm64** (Apple Silicon M1 & M2 chipsets) and **x86_64** (Intel chipsets). GH Actions runner is using a x64 3-core instances.
This build was compiled using a `ubuntu-24.04-arm` runner (arm64).
 
### **2. Check for required libraries**
 **VCPKG** will install all requirements defined in the shared manifest bundle and `../shared/GdalCore.opt`. Latest versions, no collisions with other dynamic libraries.

The macOS build consumes the same manifest authority as the other platforms:

- `../shared/vcpkg.json`
- `../shared/vcpkg-configuration.json`
- `../shared/vcpkg-lock.json`

### **3. Compiling**

Simply run `make` in current folder to start GNUmakefile which constists of steps described below.
Still, you can execute them sequentially if needed.

```bash
# install libraries with VCPKG
make -f vcpkg-makefile BUILD_ARCH=arm64

# install main libraries (proj,gdal)
# > optional use [target]-force to run from scratch, ex. gdal-force
make -f gdal-makefile BUILD_ARCH=arm64

# collect dynamic libraries 
make -f collect-deps-makefile BUILD_ARCH=arm64

# create packages (output to 'nuget' folder)
make -f publish-makefile pack BUILD_ARCH=arm64

# testing packages
# > optional PRERELEASE=1 - testing pre-release versions
# > optional APP_RUN=1 - testing via console app run (quick, to ensure deps were loaded correctly)
make -f test-makefile test BUILD_ARCH=arm64
```

CI cache-warm runs restore the macOS VCPKG archive cache and build outputs per runner/architecture, then reuse build-state markers when the manifest inputs still match.

### **How to check dependencies:**
Run tests from the latest step. If everything loads correctly - you're good.

Or after collecting libraries, run **otool** to view dependencies .
Don't forget to set **DYLD_LIBRARY_PATH** to the `lib` folders of the GDAL, PROJ, HDF and vcpkg builds; the **stage-native** target in **collect-deps-makefile** lists them. Assuming the repo path is `/root/gdal.netcore`.
```bash
otool -L "/root/gdal.netcore/build-osx/gdal-build/lib/libgdal.dylib"
```

### **Bundled library names**
`collect-deps-makefile` stages the native files with [libferry](https://github.com/MaxRev-Dev/libferry), run by `shared/scripts/libferry.py`: it finds every library that `libgdal`, the wrappers and the CLI tools need, copies them, renames them and signs them ad hoc. The script downloads a pinned release and refuses a wrong SHA-256; the version and hashes are at its top. A library that is missing from the build trees fails the build. libferry is a build tool and is not shipped.

Every bundled third-party dylib is renamed to `<name>-maxrev` with the suffix in front of the version (for example `libproj-maxrev.25.dylib`, `libsqlite3-maxrev.dylib`). Its install id is changed to match and the load commands of every packaged dylib and CLI tool are rewritten. This keeps our dylibs from overwriting, or being overwritten by, same-named dylibs of other NuGet packages in the shared `runtimes/osx-arm64/native` output folder (#9). A dylib is named after the reference to it, such as `@rpath/libproj.25.dylib`, not after the longer file name behind that symlink in the build tree, so the runtime package ships no symlink copies.

`libgdal.<N>.dylib` ships as a single real file with install ID `@rpath/libgdal.<N>.dylib`, preserving the public ABI for external plugins without a duplicate symlink copy. The SWIG `lib*_wrap.dylib` keep their names because managed code loads them by name. Code that loads a bundled dylib by its old name (for example `NativeLibrary.Load("libproj.25.dylib")`) no longer gets our copy.

On Apple Silicon a binary with a stale signature is killed at load. `unique-native-names.sh verify` fails the build if a bundled dylib still ships under its original name, any packaged binary loads an original name or a library outside the package and `/usr/lib`, `/System/Library`, or a signature does not verify; `unique-native-names.sh smoke` loads the result and runs `gdalinfo` and `gdalsrsinfo`. CI runs `verify` again on the finished packages:
```bash
bash ./unique-native-names.sh verify ../nuget/*.nupkg
```

### **macOS code signing**
To sign the binaries, you need to have a valid Apple Developer ID certificate. You can create a self-signed certificate for testing purposes, but for distribution, you will need a valid certificate from Apple.

Usage of this library in newer macOS versions with enabled Gatekeeper requires addressing this security warning. Here are some approaches to handle this:

1. **For development environments:**
   ```shell
   # Remove quarantine attributes from the libraries
   xattr -d com.apple.quarantine /path/to/your/project/bin/Debug/net*/runtimes/osx*/native/*.dylib
   ```

2. **For production apps:**
   - If you have an Apple Developer account, sign the libraries as part of your build process:
     ```shell
     # Add to your post-build script
     codesign --force --deep --sign "Your Developer ID" --options runtime /path/to/your/app/runtimes/osx*/native/*.dylib
     ```
   - Without a Developer account, you can add a build step that removes quarantine attributes:
     ```xml
     <!-- In your .csproj file -->
     <Target Name="RemoveQuarantineAttributes" AfterTargets="Build" Condition="$([MSBuild]::IsOSPlatform('OSX'))">
       <Exec Command="xattr -d com.apple.quarantine &quot;$(OutputPath)runtimes/osx*/native/*.dylib&quot; 2>/dev/null || true" ContinueOnError="true" />
     </Target>
     ```

3. **For end users:**
   - Instruct users to right-click on the app and select "Open" the first time (this creates an exception)
   - Or provide instructions to run: `sudo xattr -rd com.apple.quarantine /Applications/YourApp.app`

4. **Try to build this library and codesign the packages yourself.**
   - You can build the library and sign it with your own Apple Developer ID. This way, you can ensure that the libraries are trusted by macOS.
   - To do this, clone the repository and follow the build instructions. After building, but before creating a nuget package, use the `codesign` command to sign the libraries with your Developer ID.

Note: The manual approach in your build script is generally safer than advising end users to bypass security measures.
