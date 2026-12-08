#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
version=$(sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "$root/install.xml" | head -n 1)
archive="$root/dist/LMS_Soloist_Browse-$version.zip"
work="$root/dist/package-work"

mkdir -p "$root/dist"
rm -rf "$work"
mkdir -p "$work/SoloistBrowse"

tar -C "$root" \
  --exclude=.git \
  --exclude=dist \
  --exclude=tools/import-upstream.ps1 \
  --exclude='*.o' \
  --exclude='*.so' \
  -cf - . |
  tar -C "$work/SoloistBrowse" -xf -

rm -f "$archive"
(
  cd "$work"
  zip -q -r "$archive" SoloistBrowse
)

rm -rf "$work"
printf '%s\n' "$archive"
