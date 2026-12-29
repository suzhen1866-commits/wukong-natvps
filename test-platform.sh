#!/bin/sh
# Exercise just the installer preflight functions. No network or service changes.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/os" "$tmp/mem" "$tmp/limit" "$tmp/v1" "$tmp/err" "$tmp/helpers"; rmdir "$tmp"' EXIT
sed -n '/^detect_os() {/,/^# End platform helpers/p' remote-install.sh > "$tmp/helpers"
die() { echo "$*" >&2; exit 1; }
. "$tmp/helpers"
printf 'ID="debian"\nID_LIKE=other\n' > "$tmp/os"
[ "$(detect_os "$tmp/os")" = debian ]
printf 'NAME=Alpine\nID=alpine\n' > "$tmp/os"
[ "$(detect_os "$tmp/os")" = alpine ]
printf 'ID=other\nID_LIKE=debian\n' > "$tmp/os"
if (detect_os "$tmp/os") 2>/dev/null;then exit 1;fi
printf 'MemTotal: 131072 kB\n' > "$tmp/mem"
echo max > "$tmp/limit"
[ "$(memory_bytes "$tmp/mem" "$tmp/limit")" = 134217728 ]
echo 9223372036854771712 > "$tmp/v1"
[ "$(memory_bytes "$tmp/mem" "$tmp/v1")" = 134217728 ]
echo 67108864 > "$tmp/v1"
[ "$(memory_bytes "$tmp/mem" "$tmp/limit" "$tmp/v1")" = 67108864 ]
echo 94371840 > "$tmp/limit"
[ "$(memory_bytes "$tmp/mem" "$tmp/limit")" = 94371840 ]
for n in 64000000 94371839 94371840; do
    if (check_memory debian "$n") 2>"$tmp/err";then exit 1;fi
    grep -q '请重装 Alpine' "$tmp/err"
done
if (check_memory debian 0) 2>/dev/null;then exit 1;fi
check_memory debian 94371841
check_memory debian 128000000
check_memory alpine 64000000
echo "PASS Alpine, Debian, unsupported OS, cgroups v1/v2, 90 MiB boundary"
