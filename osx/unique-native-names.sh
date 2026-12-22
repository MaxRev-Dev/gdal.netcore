#!/usr/bin/env bash
# Checks the native files that shared/scripts/libferry.py staged: every bundled
# third-party dylib must have a unique "-maxrev" name (issue #9).
#
# The runtime package ships its dylibs flat in runtimes/<rid>/native, and .NET copies
# that folder flat into the app output, so a same-named dylib from another NuGet package
# can overwrite ours there, or the other way round. A unique file name plus a unique
# install id also keeps dyld from treating another package's libpng16.16.dylib as ours.
#
# Suffix goes into the stem, before the version tail:
#   libproj.25.dylib -> libproj-maxrev.25.dylib, libsqlite3.dylib -> libsqlite3-maxrev.dylib
#
# Only top-level bundled libraries are renamed, matching Windows; runtime-loaded
# plugins in subdirectories retain their names. Current packaging is flat.
# Kept under their original names (KEEP_REGEX, mirrored in
# tests/MaxRev.Gdal.Core.Tests.XUnit/UniqueNativeNamesTests.cs):
#   libgdal.N.dylib        linked by the wraps, the tools and third-party GDAL plugins
#   lib*_wrap.dylib        P/Invoked by name from managed code (DllImport("gdal_wrap"))
#
# Usage (bash 3.2 compatible, it runs with the stock macOS /bin/bash):
#   unique-native-names.sh verify <dir-or-nupkg>...
#       Fails if a packaged dylib still uses its original name or a foreign install id,
#       if any packaged Mach-O loads something that is neither packaged nor in /usr/lib
#       or /System/Library, or if a signature does not verify.
#       Pass the runtime and CLI packages together: tools need the runtime's dylibs.
#   unique-native-names.sh smoke <native-dir> <tools-dir> [<proj-data-dir>]
#       Loads libgdal_wrap and libgdal with no DYLD_* variables set and runs
#       gdalinfo --version and gdalsrsinfo EPSG:4326 against the renamed set.
# Exit: 0 = ok, 1 = check failed, 2 = could not run (misuse/environment)

set -euo pipefail

SUFFIX="-maxrev"
KEEP_REGEX='^lib(gdal\.[0-9]+(\.[0-9]+)*\.dylib|.+_wrap\.dylib)$'
WRAPS="libgdal_wrap.dylib libogr_wrap.dylib libosr_wrap.dylib libgdalconst_wrap.dylib"

die() { echo "error: $*" >&2; exit 2; }

is_macho() { file -b "$1" 2>/dev/null | grep -q '^Mach-O'; }
is_dylib() { file -b "$1" 2>/dev/null | grep -q '^Mach-O.*shared library'; }
is_kept() { [[ "$1" =~ $KEEP_REGEX ]]; }
in_list() { case " $(printf '%s' "$2" | tr '\n' ' ') " in *" $1 "*) return 0 ;; esac; return 1; }

install_id() { otool -D "$1" | sed -n 2p; }

# Every dylib this Mach-O loads (not its own id), one per line.
macho_deps() {
    otool -l "$1" | awk '
        $1 == "cmd" { cmd = $2 }
        $1 == "name" && cmd ~ /^LC_(LOAD_DYLIB|LOAD_WEAK_DYLIB|REEXPORT_DYLIB|LOAD_UPWARD_DYLIB|LAZY_LOAD_DYLIB)$/ { print $2 }'
}

cmd_verify() {
    [ "$#" -gt 0 ] || die "usage: verify <dir-or-nupkg>..."

    # global, so the EXIT trap still sees it after this function returns
    work_dir=$(mktemp -d)
    trap 'rm -rf "$work_dir"' EXIT

    local target dest roots=()
    for target in "$@"; do
        if [ -d "$target" ]; then
            roots+=("$target")
        elif [ -f "$target" ]; then
            case "$target" in
                *.nupkg | *.zip)
                    command -v unzip >/dev/null 2>&1 || die "unzip not found"
                    dest="$work_dir/$(basename "$target").unpacked"
                    mkdir -p "$dest"
                    unzip -qq "$target" -d "$dest" || die "failed to unpack $target"
                    roots+=("$dest") ;;
                *) die "not a directory or package: $target" ;;
            esac
        else
            die "no such path: $target"
        fi
    done

    local f
    : > "$work_dir/libs"; : > "$work_dir/bins"
    while IFS= read -r -d '' f; do
        [ -r "$f" ] || die "unreadable: $f"
        is_macho "$f" || continue
        if is_dylib "$f"; then echo "$f" >> "$work_dir/libs"; else echo "$f" >> "$work_dir/bins"; fi
    done < <(find "${roots[@]}" -type f -print0)

    local lib_count bin_count
    lib_count=$(wc -l < "$work_dir/libs" | tr -d ' ')
    bin_count=$(wc -l < "$work_dir/bins" | tr -d ' ')
    [ "$lib_count" -gt 0 ] || die "no dylibs found under: $*"$'\n'"       (verify the runtime package together with the CLI package)"

    local packaged
    packaged=$(xargs -n1 basename < "$work_dir/libs" | sort -u | tr '\n' ' ')

    fails=0
    fail() { echo "FAIL $*"; fails=$((fails + 1)); }

    local w
    echo "$packaged" | tr ' ' '\n' | grep -qE '^libgdal\.[0-9]+\.dylib$' || fail "libgdal.N.dylib is not packaged"
    for w in $WRAPS; do in_list "$w" "$packaged" || fail "$w is not packaged"; done

    local name id dir
    while IFS= read -r f; do
        name=$(basename "$f"); dir=$(dirname "$f")
        if ! is_kept "$name" && [[ "$name" != *"$SUFFIX"* ]]; then
            fail "$name ships under its original name"
        fi
        if [[ "$name" == *"$SUFFIX"* ]] && [ -e "$dir/${name/$SUFFIX/}" ]; then
            fail "${name/$SUFFIX/} ships next to $name"
        fi
        id=$(install_id "$f")
        case "$name" in
            libgdal.[0-9]*.dylib)
                [[ "$name" =~ ^libgdal\.[0-9]+\.dylib$ ]] && [ "$id" = "@rpath/$name" ] \
                    || fail "$name must use the public ABI install id @rpath/libgdal.N.dylib" ;;
            *) [ "${id##*/}" = "$name" ] || fail "$name has install id $id" ;;
        esac
    done < "$work_dir/libs"

    # Apps get the tools in their output root, so a search path could leave the app folder.
    while IFS= read -r f; do
        [[ "$(otool -l "$f")" != *LC_RPATH* ]] || fail "$(basename "$f") has an rpath"
    done < "$work_dir/bins"

    local dep
    while IFS= read -r f; do
        name=$(basename "$f")
        for dep in $(macho_deps "$f"); do
            case "$dep" in
                /usr/lib/* | /System/Library/*) ;;
                @loader_path/* | @rpath/*)
                    [ "${dep%/*}" = @loader_path ] || [ "${dep%/*}" = @rpath ] \
                        || fail "$name loads $dep from a subfolder"
                    in_list "${dep##*/}" "$packaged" || fail "$name loads $dep, which is not packaged" ;;
                *) fail "$name loads $dep, which is neither packaged nor a system library" ;;
            esac
        done
        codesign --verify --strict "$f" 2>/dev/null || fail "$name has no valid code signature"
    done < <(cat "$work_dir/libs" "$work_dir/bins")

    echo
    if [ "$fails" -gt 0 ]; then
        echo "unique native names check FAILED: $fails problem(s) in $lib_count dylibs and $bin_count executables"
        exit 1
    fi
    echo "unique native names check passed: $lib_count dylibs, $bin_count executables"
    echo "  $(echo "$packaged" | tr ' ' '\n' | grep -c -- "$SUFFIX") renamed, kept: $(echo "$packaged" | tr ' ' '\n' | grep -E "$KEEP_REGEX" | tr '\n' ' ')"
}

cmd_smoke() {
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || die "usage: smoke <native-dir> <tools-dir> [<proj-data-dir>]"
    local native tools=$2 projdata=${3:-}
    native=$(cd "$1" && pwd -P)
    command -v python3 >/dev/null 2>&1 || die "python3 not found"
    local gdal
    local candidates=("$native"/libgdal.[0-9]*.dylib)
    gdal=${candidates[0]}

    # Load with no DYLD_* search paths so only the rewritten @loader_path load
    # commands can resolve dependencies, then check which images dyld mapped.
    (
        unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_INSERT_LIBRARIES
        python3 - "$native" "$gdal" "$KEEP_REGEX" "$SUFFIX" <<'EOF'
import ctypes, os, re, sys
native, gdal_path, keep, suffix = sys.argv[1:5]
ctypes.CDLL(os.path.join(native, "libgdal_wrap.dylib"))
gdal = ctypes.CDLL(gdal_path)
gdal.GDALAllRegister()
gdal.GDALVersionInfo.restype = ctypes.c_char_p
drivers = gdal.GDALGetDriverCount()
dyld = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
dyld._dyld_get_image_name.restype = ctypes.c_char_p
images = [dyld._dyld_get_image_name(i).decode() for i in range(dyld._dyld_image_count())]
ours = sorted(os.path.basename(p) for p in images if os.path.dirname(os.path.realpath(p)) == native)
bad = [n for n in ours if not re.match(keep, n) and suffix not in n]
if bad or drivers <= 0 or not any(suffix in n for n in ours):
    sys.exit("smoke load FAILED: drivers=%d, loaded under original names: %s" % (drivers, bad))
expected_proj = os.environ.get("EXPECTED_PROJ_VERSION")
if not expected_proj:
    sys.exit("EXPECTED_PROJ_VERSION must be set for the smoke check")
import glob
candidates = glob.glob(os.path.join(native, "libproj-maxrev*.dylib"))
if len(candidates) != 1:
    sys.exit("expected exactly one bundled PROJ library, found: %s" % candidates)
loaded_proj = {os.path.realpath(p) for p in images
               if re.match(r"^libproj(?:-maxrev)?\.", os.path.basename(p))}
if loaded_proj != {os.path.realpath(candidates[0])}:
    sys.exit("expected only the bundled PROJ to be loaded, found: %s" % sorted(loaded_proj))
class ProjInfo(ctypes.Structure):
    _fields_ = [("major", ctypes.c_int), ("minor", ctypes.c_int),
                ("patch", ctypes.c_int), ("release", ctypes.c_char_p),
                ("version", ctypes.c_char_p), ("searchpath", ctypes.c_char_p),
                ("paths", ctypes.POINTER(ctypes.c_char_p)), ("path_count", ctypes.c_size_t)]
proj = ctypes.CDLL(candidates[0])
proj.proj_info.restype = ProjInfo
actual_proj = proj.proj_info().version.decode()
if actual_proj != expected_proj:
    sys.exit("bundled PROJ version mismatch: expected %s, found %s" % (expected_proj, actual_proj))
print("bundled PROJ %s verified" % actual_proj)
print("loaded GDAL %s: %d drivers, %d dylibs from %s" % (
    gdal.GDALVersionInfo(b"RELEASE_NAME").decode(), drivers, len(ours), native))
EOF
    ) || exit 1

    # Tools carry @rpath references and no LC_RPATH, so point dyld at the native folder
    # here, as the CLI package's PathInitializer does in the consumer's process.
    (
        export DYLD_LIBRARY_PATH="$native"
        [ -z "$projdata" ] || export PROJ_DATA="$projdata"
        "$tools/gdalinfo" --version
        "$tools/gdalsrsinfo" -o proj4 EPSG:4326
    ) || { echo "smoke run of packaged tools FAILED"; exit 1; }
}

[ "$#" -gt 0 ] || die "usage: $(basename "$0") verify|smoke ..."
command -v otool >/dev/null 2>&1 || die "otool not found; install the Xcode command line tools"
command=$1; shift
case "$command" in
    verify) cmd_verify "$@" ;;
    smoke) cmd_smoke "$@" ;;
    *) die "unknown command: $command" ;;
esac
