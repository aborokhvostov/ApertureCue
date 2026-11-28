#!/bin/bash
set -euo pipefail
if [[ $# != 2 || ! -f "$1/Processing.NDI.Lib.h" ]]; then
  echo 'Usage: build.sh /path/to/NDI-SDK/include /path/to/helper-output-directory' >&2
  echo 'Obtain and review the NDI 6 SDK terms at https://ndi.video/for-developers/ndi-sdk/.' >&2
  exit 2
fi
include_dir="$(cd "$1" && pwd -P)"
source_dir="$(cd "$(dirname "$0")" && pwd -P)"
mkdir -p "$2"
out="$(cd "$2" && pwd -P)"
xcrun clang++ -std=c++17 -fobjc-arc -O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0 \
  -DNDILIB_CPP_DEFAULT_CONSTRUCTORS=0 -isystem "$include_dir" -framework Foundation \
  "$source_dir/NDIBridge.mm" -o "$out/aperturecue-ndi"
printf '%s\n' "$out/aperturecue-ndi"
