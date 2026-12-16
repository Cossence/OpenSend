#!/bin/sh
# A stand-in for adb in tests. /sdcard maps to $FAKE_PHONE.
# FAKE_DEVICES: what `adb devices -l` lists. FAKE_EXIT: exit code for pull.
# FAKE_SLOW=1: write half of each file, then wait (for testing Stop).
if [ "$1" = "devices" ]; then
  echo "List of devices attached"
  printf '%b\n' "${FAKE_DEVICES:-R5CW123ABC       device usb:1-1 product:dm3qxxx model:SM_S918B device:dm3q transport_id:1}"
  exit 0
fi
[ "$1" = "-s" ] && shift 2
[ "$1" = "pull" ] || { echo "fake adb: unsupported $*" >&2; exit 2; }
shift
[ "$1" = "-a" ] && shift
dest=""
for last; do dest="$last"; done
count=$#
i=0
for src in "$@"; do
  i=$((i + 1))
  [ "$i" -eq "$count" ] && break
  local_src="$FAKE_PHONE${src#/sdcard}"
  [ -e "$local_src" ] || { echo "adb: error: failed to stat remote object '$src': No such file or directory" >&2; exit 1; }
  if [ -d "$dest" ]; then target="$dest/$(basename "$src")"; else target="$dest"; fi
  if [ "${FAKE_SLOW:-0}" = "1" ]; then
    head -c 3 "$local_src" > "$target"
    sleep 30
  fi
  cp -p "$local_src" "$target"
done
exit "${FAKE_EXIT:-0}"
