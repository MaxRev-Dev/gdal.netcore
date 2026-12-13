# Native GDAL bundles

The native bundle provides the GDAL and PROJ C APIs and the runtime libraries
used by the corresponding NuGet packages. It is intended for bindings that
compile their own glue against these binaries. Each successful platform build
uploads a `native-bundle-<rid>` workflow artifact, including on pull requests.
Successful release runs (a pushed `vX.Y.Z.N` tag, or a manual run with
`publish` ticked) also attach all five archives and a `SHA256SUMS` file to the
`native-v<version>` GitHub release. Pushes to `main` do not publish.

The archive is `gdal-native-<version>-<rid>.tar.gz` for each of `win-x64`,
`linux-x64`, `linux-arm64`, `osx-x64`, and `osx-arm64`. Its version is the
actual NuGet package version, including its build number and, on prerelease
runs, its prerelease suffix. Release tags use that same version. Artifacts from
pull requests are build outputs, not published releases.

The archive extracts directly into this layout:

```text
include/       GDAL and PROJ installed public headers
lib/           the runtime package's native libraries, plus Windows import libraries
share/gdal/    GDAL data from MaxRev.Gdal.Core
share/proj/    PROJ data from the runtime package (currently proj.db)
manifest.json  metadata, exact link filenames, and SHA-256 checksums
```

`manifest.json` has these fields:

* `bundleFormat`: integer `1`. This layout and the meaning of these fields are
  stable for bundle format 1. Additive fields and files may be introduced;
  incompatible changes require a new `bundleFormat`.
* `version`, `rid`, `gdalVersion`, `projVersion`: package version, runtime
  identifier, and upstream versions.
* `vcpkgBaseline`: the default registry baseline commit.
* `sourceCommit`: the repository commit used by the build.
* `glibcFloor`: minimum supported glibc version, present only on Linux.
* `drivers`: generated GDAL driver inventories keyed by their original filenames;
  each value is an array of lines from the corresponding build output.
* `linkNames`: filenames inside `lib/` to pass to the linker for `gdal` and
  `proj`. On Windows these are import libraries; the PROJ import library targets
  the renamed DLL shipped in the same directory. On Unix and macOS use the
  exact filenames, rather than assuming unversioned linker symlinks.
* `files`: map of archive-relative payload filenames to lowercase SHA-256
  digests. It includes all payload files and excludes `manifest.json` itself.

For example (hashes abbreviated here):

```json
{
  "bundleFormat": 1,
  "version": "3.13.3.123",
  "rid": "linux-x64",
  "gdalVersion": "3.13.3",
  "projVersion": "9.9.0",
  "vcpkgBaseline": "9e593bb18ea69cc5095e012465dcd675a822ed0d",
  "sourceCommit": "<40-character commit>",
  "glibcFloor": "2.35",
  "drivers": {"gdal-formats-unix.txt": ["GTiff PNG"]},
  "linkNames": {"gdal": "libgdal.so.39", "proj": "libproj-maxrev.so.25"},
  "files": {"include/gdal.h": "<sha256>", "share/proj/proj.db": "<sha256>"}
}
```

Set `GDAL_DATA` and `PROJ_DATA` to the respective `share/` directories. Keep
the libraries together; the Unix rpaths and macOS install names refer to their
neighbors. Applications must arrange for their platform loader to find `lib/`
(for example, an executable rpath on Unix/macOS or `PATH` on Windows). The
bundles retain the existing system-library requirements of the NuGet runtimes;
on Linux the recorded glibc floor applies.

The macOS bundle changes the install IDs of its copied dylibs to `@rpath/<file>`
and re-signs those copies, so a consumer outside `lib/` can link to them. The
NuGet package and the dependency references between its libraries are unchanged.
