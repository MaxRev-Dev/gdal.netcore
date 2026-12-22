#!/usr/bin/env bash
# Temporary: fails if the libferry package differs from the one made by the old copy
# and rename path. To drop it, delete this file and the compare-old-path target in
# collect-deps-makefile.
#
# Usage: compare-native.sh <old-package-root> <new-package-root> <rid>
# Compares the file set with types and modes; the SONAME, NEEDED, RUNPATH, version needs,
# dynamic symbols, .text and .rodata of every ELF file; the content of all other files.

set -euo pipefail

[ "$#" -eq 3 ] || { echo "usage: $(basename "$0") <old-root> <new-root> <rid>" >&2; exit 2; }
old=$1 new=$2 rid=$3
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# One line per property, so a diff names the file and what changed.
describe() { # <package-root>
    local file header tag offset size
    cd "$1"
    find "runtimes/$rid/native" "tools/$rid" ! -type d | LC_ALL=C sort | while IFS= read -r file; do
        echo "$file file $(stat -c '%a %F' "$file")"
        header=$(head -c 4 "$file" | od -An -tx1 | tr -d ' \n')
        if [ "$header" != 7f454c46 ]; then
            echo "$file sha256 $(sha256sum < "$file")"
            continue
        fi
        echo "$file elf"
        for tag in SONAME NEEDED RPATH RUNPATH; do # patchelf moves tags, so fix their order
            readelf -dW "$file" | sed -n "s#.*($tag).*\[\(.*\)\]#$file $tag \1#p"
        done
        readelf -VW "$file" | awk -v f="$file" '
            /^Version / { needs = /^Version needs/ }
            needs && / File: / { for (i = 1; i < NF; i++) if ($i == "File:") lib = $(i + 1) }
            needs && / Name: / { for (i = 1; i < NF; i++) if ($i == "Name:") print f, "VERNEED", lib, $(i + 1) }' \
            | LC_ALL=C sort
        readelf -SW "$file" | sed 's/^ *\[ *[0-9]*\] *//' \
            | awk '$1 == ".text" || $1 == ".rodata" { print $1, $4, $5 }' | while read -r tag offset size; do
            echo "$file $tag $(dd if="$file" iflag=skip_bytes,count_bytes skip=$((16#$offset)) \
                count=$((16#$size)) bs=1M status=none | sha256sum)"
        done
        # size, type, binding, visibility, undefined or not, name@version; no addresses
        echo "$file DYNSYM $(readelf --dyn-syms -W "$file" \
            | awk '$1 ~ /^[0-9]+:$/ { print $3, $4, $5, $6, ($7 == "UND"), $8 }' | LC_ALL=C sort | sha256sum)"
    done
}

(describe "$old") > "$work/old"
(describe "$new") > "$work/new"

# The one expected difference: the old path gives libraries a second RUNPATH entry that
# no layout needs. Tools must have no RUNPATH, so any that libferry leaves is reported.
# shellcheck disable=SC2016 # $ORIGIN is a literal loader token.
sed -i -e "s#^\(runtimes/.* RUNPATH\) \$ORIGIN:\$ORIGIN/runtimes/$rid/native\$#\1 \$ORIGIN#" \
    -e "\#^tools/.* RUNPATH #d" "$work/old"

if ! diff "$work/old" "$work/new" > "$work/diff"; then
    echo "FAIL libferry output differs from the old path (< old, > libferry):"
    head -n 100 "$work/diff"
    exit 1
fi
echo "libferry output matches the old path: $(grep -c ' elf$' "$work/new") ELF files," \
    "$(grep -c ' sha256 ' "$work/new") other"
