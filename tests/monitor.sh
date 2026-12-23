#!/bin/sh
# Exercise real file events in a temporary folder, without registering a login job.
set -eu
if [ ! -f /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara ]; then
  echo "No local XProtect.yara file. Monitor integration unavailable."
  if [ "${GITHUB_ACTIONS:-false}" = true ]; then exit 0; fi
  exit 1
fi
root=$(mktemp -d "$PWD/build/watch-test.XXXXXXXX")
mkdir "$root/out"
build/McClean.app/Contents/MacOS/file-monitor --fixture "$root" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; rm -rf "$root"' EXIT
for i in {1..20}; do test -f "$root/out/monitor.json" && break; sleep .2; done
for expected in 1 2 3; do
  echo 'echo "McClean harmless test"' > "$root/fixture-$expected.sh"
  for i in {1..30}; do
    count=$(plutil -extract scanned raw "$root/out/monitor.json" 2>/dev/null || echo 0)
    if [ "$count" = "$expected" ]; then break; fi
    sleep .4
  done
  if [ "$count" != "$expected" ]; then cat "$root/out/monitor.json"; exit 1; fi
  if [ "$expected" = 2 ]; then
    sleep 8
    if pgrep -P "$pid" -x scanner >/dev/null; then echo 'Scanner still resident'; exit 1; fi
  fi
done
for field in skipped errors dropped; do
  test "$(plutil -extract "$field" raw "$root/out/monitor.json")" = 0
done
echo "File event integration passed, including reuse, idle shutdown and restart"
