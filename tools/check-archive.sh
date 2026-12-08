#!/bin/sh
set -eu

archive=${1:-}
if [ -z "$archive" ] || [ ! -f "$archive" ]; then
  echo "usage: $0 path/to/package.zip" >&2
  exit 2
fi

list=$(mktemp)
trap 'rm -f "$list"' EXIT INT TERM
unzip -Z1 "$archive" > "$list"

require() {
  if ! grep -Fx "SoloistBrowse/$1" "$list" >/dev/null; then
    echo "missing archive entry: SoloistBrowse/$1" >&2
    exit 1
  fi
}

for path in \
  install.xml repo.xml Plugin.pm ProtocolHandler.pm Lifecycle.pm Runtime.pm \
  Menu.pm Settings.pm strings.txt README.md LICENSE \
  API/SpClient.pm API/Login5.pm API/Pathfinder.pm \
  contrib/pcm-shim/pulse_shim.c contrib/pcm-shim/Makefile \
  HTML/EN/plugins/SoloistBrowse/settings/basic.html
do
  require "$path"
done

if grep -E '(^|/)(Bin|SpotOn|LMS_Soloist)/|\.so$|\.o$' "$list" >/dev/null; then
  echo "archive contains a prohibited upstream/runtime binary" >&2
  exit 1
fi

if grep -Ev '^SoloistBrowse/' "$list" | grep . >/dev/null; then
  echo "archive contains a path outside SoloistBrowse/" >&2
  exit 1
fi

echo "archive layout OK: $(wc -l < "$list") entries"
