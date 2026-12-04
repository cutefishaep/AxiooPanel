#!/usr/bin/env bash
# Builds AMDSleepFix.kext (x86_64) with the Axioo Panel user client.
# Requires Xcode command line tools and MacKernelSDK (https://github.com/acidanthera/MacKernelSDK).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SDK="${MACKERNELSDK:-${ROOT}/MacKernelSDK}"
OUT="${ROOT}/build/kext"
KEXT="${OUT}/AMDSleepFix.kext"

if [ ! -d "${SDK}/Headers" ]; then
  echo "ERROR: MacKernelSDK not found at ${SDK} (set MACKERNELSDK=/path/to/MacKernelSDK)" >&2
  exit 1
fi

rm -rf "${OUT}"
mkdir -p "${OUT}/obj" "${KEXT}/Contents/MacOS"

COMMON=(-target x86_64-apple-macos10.15 -mkernel -nostdinc -fno-builtin -fno-common
        -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
        -I"${SDK}/Headers" -Wall -Wno-unused-parameter -O2)

xcrun clang++ "${COMMON[@]}" -std=gnu++17 -fapple-kext -fno-exceptions -fno-rtti \
  -c "${ROOT}/kext/AMDSleepFix.cpp" -o "${OUT}/obj/AMDSleepFix.o"
xcrun clang "${COMMON[@]}" -c "${ROOT}/kext/kmod_info.c" -o "${OUT}/obj/kmod_info.o"

xcrun clang++ -target x86_64-apple-macos10.15 -nostdlib \
  -Xlinker -kext -Xlinker -no_data_const \
  -L"${SDK}/Library/x86_64" -lkmod -lkmodc++ -lcc_kext \
  "${OUT}/obj/AMDSleepFix.o" "${OUT}/obj/kmod_info.o" \
  -o "${KEXT}/Contents/MacOS/AMDSleepFix"

cp "${ROOT}/kext/Info.plist" "${KEXT}/Contents/Info.plist"
plutil -lint "${KEXT}/Contents/Info.plist"
file "${KEXT}/Contents/MacOS/AMDSleepFix"
echo "Built ${KEXT}"
