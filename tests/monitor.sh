#!/bin/sh
# Exercise real file events in a temporary folder, without registering a login job.
set -eu
monitor='build/Lightning McClean.app/Contents/MacOS/file-monitor'
if "$monitor" --fixture --invalid; then exit 1; else test "$?" = 2; fi
if [ ! -f /Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Resources/XProtect.yara ]; then
  echo "No local XProtect.yara file. Monitor integration unavailable."
  if [ "${GITHUB_ACTIONS:-false}" = true ]; then exit 0; fi
  exit 1
fi
# Keep this outside Downloads even when the checkout itself is in Downloads.
root=$(mktemp -d /private/tmp/mcclean-watch.XXXXXXXX)
mkdir "$root/out"
state="$root/out/monitor.json"
pid=''
stop_monitor() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    pid=''
  fi
}
trap 'stop_monitor; rm -rf "$root"' EXIT
start_monitor() {
  rm -f "$state"
  "$monitor" --fixture "$root" "$@" &
  pid=$!
  for i in {1..20}; do test -f "$state" && break; sleep .2; done
  test -f "$state"
}
wait_for_scan() {
  for i in {1..30}; do
    count=$(plutil -extract scanned raw "$state" 2>/dev/null || echo 0)
    if [ "$count" = "$1" ]; then return; fi
    if [ "$count" -gt "$1" ]; then break; fi
    sleep .4
  done
  cat "$state"
  exit 1
}
check_status() {
  test "$(plutil -extract expanded raw "$state")" = "$1"
  for field in skipped errors dropped; do
    test "$(plutil -extract "$field" raw "$state")" = 0
  done
}
start_monitor
echo 'plain test data' > "$root/ordinary.txt"
for expected in 1 2 3; do
  echo 'echo "McClean harmless test"' > "$root/fixture-$expected.sh"
  wait_for_scan "$expected"
  if [ "$expected" = 2 ]; then
    sleep 8
    if pgrep -P "$pid" -x scanner >/dev/null; then echo 'Scanner still resident'; exit 1; fi
  fi
done
gzip -c "$root/ordinary.txt" > "$root/fixture.gz"
wait_for_scan 4
check_status false
stop_monitor
start_monitor --all-files
echo 'different text' >> "$root/ordinary.txt"
echo 'plain test data' > "$root/no-extension"
echo 'echo "McClean harmless test"' > "$root/expanded.sh"
wait_for_scan 3
check_status true
echo "File event integration passed for both scopes, including reuse, idle shutdown and restart"
