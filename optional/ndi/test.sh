#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd -P)"
work="$(mktemp -d "${TMPDIR:-/tmp}/aperturecue-ndi-record.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
${CXX:-c++} -std=c++17 -O2 -Wall -Wextra -Werror "$source_dir/tests/FrameRecordTest.cpp" -o "$work/record-test"
"$work/record-test"
