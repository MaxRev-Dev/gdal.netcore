#!/usr/bin/env bash
# Stages the Linux package from the build trees with libferry
# (https://github.com/MaxRev-Dev/libferry): finds every library that libgdal, the
# wrappers and the tools need, copies them, renames the bundled ones to
# <name>-maxrev (see unique-native-names.sh for why) and checks the result.
#
# Usage: libferry.sh <package-root>
#   Fills runtimes/<rid>/native and tools/<rid> under <package-root>.
#   Run by collect-deps-makefile, which exports the variables used here.

set -euo pipefail

# The libferry release and its SHA-256 per RID. Change all three together.
LIBFERRY_VERSION=0.1.0
case "${RID:?}" in
    linux-x64) LIBFERRY_SHA256=a9e6223845621793ba5b0896622889566c5f125ee08ec86694e6231a6eba2684 ;;
    linux-arm64) LIBFERRY_SHA256=6cfc05f577102e450606c5e4237381cc9965b4976a47f7c3b41128ca7d31e488 ;;
    *) echo "error: no libferry release pinned for $RID" >&2; exit 1 ;;
esac

# Libraries taken from the build image. Everything else must come from the build
# trees, so a library missing there fails the build instead of coming from Debian.
IMAGE_LIBS="libgomp.so.1 libmariadb.so.3"

die() { echo "error: $*" >&2; exit 1; }

[ "$#" -eq 1 ] || die "usage: $(basename "$0") <package-root>"
: "${BUILD_ROOT:?}" "${GDAL_BUILD:?}" "${PROJ_BUILD:?}" "${HDF_BUILD:?}"
: "${VCPKG_INSTALLED_DYNAMIC:?}" "${GLIBC_FLOOR:?}"
package_root=$1

# The makefile puts the vcpkg libraries here; the system curl must not load them.
unset LD_LIBRARY_PATH

work=$(realpath "$BUILD_ROOT")/libferry
rm -rf "$work"
mkdir -p "$work/image-libs"

archive=libferry-$RID.tar.gz
# A transfer below 10 kB/s for 30 s counts as a timeout, which curl retries.
curl --fail --location --silent --show-error --proto '=https' --connect-timeout 30 \
    --speed-limit 10000 --speed-time 30 \
    --retry 5 --retry-delay 5 --retry-all-errors --output "$work/$archive" \
    "https://github.com/MaxRev-Dev/libferry/releases/download/v$LIBFERRY_VERSION/$archive"
echo "$LIBFERRY_SHA256  $work/$archive" | sha256sum --check --quiet \
    || die "$archive $LIBFERRY_VERSION does not match its pinned SHA-256"
tar -xzf "$work/$archive" -C "$work"
libferry=$work/libferry-$RID/libferry

for lib in $IMAGE_LIBS; do
    path=$(gcc -print-file-name="$lib")
    if [ -e "$path" ]; then ln -s "$path" "$work/image-libs/$lib"; fi
done

gdal=$(realpath "$GDAL_BUILD")
is_elf() { [ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }

{
    cat <<EOF
schema_version = 1
target = "$RID"
output = "$work/bundle"
search_roots = [
    "$gdal/lib",
    "$(realpath "$PROJ_BUILD")/lib",
    "$(realpath "$VCPKG_INSTALLED_DYNAMIC")/lib",
    "$(realpath "$HDF_BUILD")/lib",
    "$work/image-libs",
]
[policy]
glibc_floor = "$GLIBC_FLOOR"
[rename]
mode = "suffix"
suffix = "-maxrev"
keep = ["libgomp.so.*"]
[layout]
library_dir = "runtimes/$RID/native"
executable_dir = "tools/$RID"
EOF
    # Seeds keep their names.
    for file in "$gdal"/lib/libgdal.so.?? "$gdal"/swig/csharp/*.so "$gdal"/bin/*; do
        if is_elf "$file"; then
            printf '[[seeds]]\npath = "%s"\n' "$file"
        else # scripts such as gdal-config
            printf '[[extras]]\nsource = "%s"\nkind = "data"\ndestination = "tools/%s/%s"\n' \
                "$file" "$RID" "$(basename "$file")"
        fi
    done
} > "$work/config.toml"

"$libferry" plan --config "$work/config.toml" --plan-file "$work/plan.json"
"$libferry" apply --plan-file "$work/plan.json"
"$libferry" check --config "$work/config.toml"

# libferry points the tools at ../../runtimes/<rid>/native. Apps get the tools in their
# output root, so that path leaves the app folder and could load a planted library.
# The tools find the libraries through LD_LIBRARY_PATH (MaxRev.Gdal.CLI.PathInitializer).
for file in "$work/bundle/tools/$RID"/*; do
    if is_elf "$file"; then patchelf --remove-rpath "$file"; fi
done

mkdir -p "$package_root"
cp -rf "$work/bundle/." "$package_root/"
rm -rf "$work"
