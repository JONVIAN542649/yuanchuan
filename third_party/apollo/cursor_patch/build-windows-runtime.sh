#!/usr/bin/env bash
# Run in an existing MSYS2 UCRT64 Windows build environment. No installs or
# production file changes. The output stays in the requested fresh directory.
set -euo pipefail
test "$#" -eq 2 || { echo 'Usage: build-windows-runtime.sh /path/to/clean-apollo /path/to/new-output' >&2; exit 2; }
test "${MSYSTEM:-}" = UCRT64 || { echo 'Requires Windows MSYS2 UCRT64' >&2; exit 2; }
for tool in git cmake ninja cpack objdump sha256sum; do command -v "$tool" >/dev/null; done
here=$(cd "$(dirname "$0")" && pwd)
source_dir=$(cd "$1" && pwd)
test ! -e "$2" || { echo 'Output already exists; refusing to overwrite it' >&2; exit 2; }
mkdir -p "$2"
out=$(cd "$2" && pwd)
case "$out/" in "$source_dir/"*) echo 'Use output outside the Apollo checkout' >&2; exit 2;; esac
bash "$here/prepare-upstream.sh" "$source_dir"
cmake -S "$source_dir" -B "$out/build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTS=OFF
cmake --build "$out/build" --parallel 2
cpack --config "$out/build/CPackConfig.cmake" -G ZIP -B "$out/dist"
exe=$(find "$out/build" -type f -name sunshine.exe -print -quit)
test -n "$exe"
LC_ALL=C grep -aq 'actions/yuanchuan-cursor-style' "$exe"
objdump -p "$exe" | grep 'DLL Name:' > "$out/runtime-dlls.txt"
(
  cd "$out"
  find dist -maxdepth 1 -type f -name '*.zip' -exec sha256sum {} +
) > "$out/portable-archives.sha256"
test -s "$out/portable-archives.sha256"
sha256sum "$exe" > "$out/sunshine.exe.sha256"
