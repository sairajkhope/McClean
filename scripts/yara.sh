#!/bin/bash
# Build only the modules used by the scanner. Keep the Rust bindings and C headers in sync.
set -euo pipefail
version=4.6.0
base="$PWD/build/vendor"
mkdir -p "$base"
archive="$base/yara-$version.tar.gz"
work=$(mktemp -d "$base/yara.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ ! -f "$archive" ]]; then
  curl -fLsS --max-time 180 --retry 2 "https://github.com/VirusTotal/yara/archive/refs/tags/v$version.tar.gz" -o "$work/source"
  mv "$work/source" "$archive"
fi
echo "61ab80084e3f83e1b73a95057058e2ae1db5f87f291e32654e191d410297f0e5  $archive" | shasum -a 256 -c -
tar xzf "$archive" -C "$work"
src="$work/yara-$version/libyara"
cmp docs/YARA-LICENSE.txt "$src/../COPYING"
mkdir "$work/obj"
cd "$work/obj"
n=0
for file in "$src"/*.c "$src"/tlshc/*.c "$src"/modules/{pe,elf,hash,tests,math,time,string,console}/*.c "$src"/proc/none.c; do
  clang -O2 -DNDEBUG -DPOSIX -DUSE_NO_PROC -DYR_DEBUG_VERBOSITY=0 -DBUCKETS_128=1 \
    -DCHECKSUM_1B=1 -DHAVE_COMMONCRYPTO_COMMONCRYPTO_H=1 -DHASH_MODULE=1 \
    -I"$src" -I"$src/include" -I"$src/modules" -c "$file" -o "$n.o"
  n=$((n+1))
done
ar rcs libyara.a ./*.o
dest="$base/libyara-$version"
mkdir -p "$dest"
ditto "$src/include" "$dest/include"
mv libyara.a "$dest/"
