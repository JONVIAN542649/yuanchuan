#!/usr/bin/env bash
# Run in an existing MSYS2 UCRT64 Windows build environment. No installs or
# production file changes. The output stays in the requested fresh directory.
set -euo pipefail
test "$#" -eq 2 || { echo 'Usage: build-windows-runtime.sh /path/to/clean-apollo /path/to/new-output' >&2; exit 2; }
test "${MSYSTEM:-}" = UCRT64 || { echo 'Requires Windows MSYS2 UCRT64' >&2; exit 2; }
for tool in git cmake ninja cpack objdump sha256sum curl tar cygpath; do command -v "$tool" >/dev/null; done
here=$(cd "$(dirname "$0")" && pwd)
source_dir=$(cd "$1" && pwd)
test ! -e "$2" || { echo 'Output already exists; refusing to overwrite it' >&2; exit 2; }
mkdir -p "$2"
out=$(cd "$2" && pwd)
case "$out/" in "$source_dir/"*) echo 'Use output outside the Apollo checkout' >&2; exit 2;; esac
bash "$here/prepare-upstream.sh" "$source_dir"
# Current MSYS2 supplies the synthetic pointer declarations in winuser.h.
git -C "$source_dir" apply <<'MINGW_COMPAT_PATCH'
--- a/src/platform/windows/input.cpp
+++ b/src/platform/windows/input.cpp
@@ -24,10 +24,3 @@
 
-#ifdef __MINGW32__
-DECLARE_HANDLE(HSYNTHETICPOINTERDEVICE);
-WINUSERAPI HSYNTHETICPOINTERDEVICE WINAPI CreateSyntheticPointerDevice(POINTER_INPUT_TYPE pointerType, ULONG maxCount, POINTER_FEEDBACK_MODE mode);
-WINUSERAPI BOOL WINAPI InjectSyntheticPointerInput(HSYNTHETICPOINTERDEVICE device, CONST POINTER_TYPE_INFO *pointerInfo, UINT32 count);
-WINUSERAPI VOID WINAPI DestroySyntheticPointerDevice(HSYNTHETICPOINTERDEVICE device);
-#endif
-
 namespace platf {
   using namespace std::literals;
MINGW_COMPAT_PATCH
# Apollo pins this exact Boost archive. Its 1.88.0 Locale CMake file
# groups locale.hpp under include/boost/locale, which is not its parent.
# Fix only that IDE grouping before CMake sees the pinned dependency.
boost_archive="$out/boost-1.88.0-cmake.tar.xz"
boost_source="$out/boost-source"
curl --fail --silent --show-error --location \
  https://github.com/boostorg/boost/releases/download/boost-1.88.0/boost-1.88.0-cmake.tar.xz \
  -o "$boost_archive"
printf '%s  %s\n' f48b48390380cfb94a629872346e3a81370dc498896f16019ade727ab72eb1ec "$boost_archive" | sha256sum -c -
mkdir "$boost_source"
tar -xJf "$boost_archive" --strip-components=1 -C "$boost_source"
locale_cmake="$boost_source/libs/locale/CMakeLists.txt"
grep -Fq 'source_group(TREE "${CMAKE_CURRENT_SOURCE_DIR}/include/boost/locale" PREFIX "headers"' "$locale_cmake"
sed -i 's@/include/boost/locale" PREFIX "headers"@/include/boost" PREFIX "headers"@' "$locale_cmake"
cmake -S "$source_dir" -B "$out/build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTS=OFF \
  "-DFETCHCONTENT_SOURCE_DIR_BOOST:PATH=$(cygpath -m "$boost_source")"
grep -Fq -- '-DSUNSHINE_TRAY=0' "$out/build/build.ninja" ||
  { echo 'Missing headless Apollo compile definition' >&2; exit 1; }
cmake --build "$out/build" --parallel 2 -- -k 0
cpack --config "$out/build/CPackConfig.cmake" -G ZIP -B "$out/dist"
exe=$(find "$out/build" -type f -name sunshine.exe -print -quit)
test -n "$exe"
LC_ALL=C grep -aq 'actions/yuanchuan-cursor-style' "$exe"
if LC_ALL=C grep -aFq 'System tray created' "$exe"; then
  echo 'Unexpected Apollo tray initialization in runtime' >&2
  exit 1
fi
objdump -p "$exe" | grep 'DLL Name:' > "$out/runtime-dlls.txt"
(
  cd "$out"
  find dist -maxdepth 1 -type f -name '*.zip' -exec sha256sum {} +
) > "$out/portable-archives.sha256"
test -s "$out/portable-archives.sha256"
sha256sum "$exe" > "$out/sunshine.exe.sha256"
