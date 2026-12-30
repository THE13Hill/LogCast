#!/bin/sh
#
#  check-license-headers.sh
#  LogCast
#
#  Purpose: fail when a source file is missing its SPDX licence line or its one-line
#  purpose note, so a newly added file cannot quietly break the convention the rest of
#  the tree follows.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
verbose=0
[ "${1:-}" = "-v" ] && verbose=1

checked=0
failed=0
listing=$(mktemp)
trap 'rm -f "$listing"' EXIT

find "$root" \
  \( -path "$root/.build" -o -path "$root/.git" -o -name xcuserdata -o -name bin -o -name obj \) -prune -o \
  -type f \( -name '*.h' -o -name '*.m' -o -name '*.mm' -o -name '*.swift' -o -name '*.cs' \
             -o -name '*.rb' -o -name '*.py' -o -name '*.sh' -o -name '*.cmd' -o -name '*.c' -o -name '*.podspec' \) \
  -print > "$listing"

while IFS= read -r file; do
  checked=$((checked + 1))
  relative=${file#"$root"/}
  head_text=$(sed -n '1,20p' "$file")
  problem=""
  echo "$head_text" | grep -q 'SPDX-License-Identifier: MIT' || problem="no SPDX line"
  if [ -z "$problem" ]; then
    echo "$head_text" | grep -q 'Purpose:' || problem="no Purpose line"
  fi
  if [ -z "$problem" ]; then
    [ "$verbose" -eq 1 ] && echo "ok  $relative"
  else
    echo "FAIL $relative - $problem"
    failed=$((failed + 1))
  fi
done < "$listing"

if [ "$failed" -gt 0 ]; then
  echo ""
  echo "$failed of $checked source files are missing a licence header."
  echo "Copy the block at the top of any sibling file and describe what the file does."
  exit 1
fi

[ "$verbose" -eq 1 ] && echo ""
echo "Licence headers present in $checked source files."
