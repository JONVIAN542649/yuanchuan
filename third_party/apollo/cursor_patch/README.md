# Mobile stream cursor, Apollo 0.4.6

This source candidate changes only the cursor composited into an outbound
stream, not the Windows system cursor or input coordinates. The Android
toolbar offers the controls only after the paired HTTPS host confirms support.
Old hosts, unsupported capture backends and multi-client sessions are not
offered the new controls. Default is original appearance at 100%. Slider
50–200%; preferences are stored per remote host. No extra network listener,
password prompt or public unauthenticated endpoint is introduced.

- Read/write on the existing HTTPS connection requires the verified pairing
  certificate and exactly one active session owned by that certificate.
- The Windows renderer tints and scales the captured cursor around its hotspot;
  native transparency and invert regions are preserved. Desktop Duplication
  paths are covered by the source patch; Windows Graphics Capture stays on the
  original behavior. Start of a new session resets the process-side appearance
  before the new client reapplies its own saved preference.
- The stock binary in this repository does not include the endpoint. Until a
  patched Windows sunshine.exe is compiled and installed in a test build,
  Android correctly omits “光标外观”. Do not ship these source changes as if they
  were the implemented feature without replacing/verifying the bundled binary.
- The setting is implemented in the video compositor rather than with a second
  Android overlay, so the default input path does not move and the patch does
  not draw two cursors.

## Verify and build

1. Build and run test/native/stream_cursor_style_test.cpp with a C++17 compiler.
2. Check out [Apollo v0.4.6](https://github.com/ClassicOldSong/Apollo/tree/v0.4.6)
   including its pinned submodules in a separate clean Windows build workspace.
   Run prepare-upstream.sh from this directory with that checkout as its argument.
3. Build/package the Windows x64 program from that patched checkout following
   [the pinned Apollo build guide](https://github.com/ClassicOldSong/Apollo/blob/v0.4.6/docs/building.md).
   Preserve the matching shaders, assets, zlib dependency, license, exact build
   provenance and new binary SHA-256. Do not silently pair a new binary with
   mismatched runtime assets. Rebuild the 原传 Windows package and Android APK
   together. Do not change the signing or publishing settings.
4. On an isolated Windows host and Android test client, try the 0.5×/1×/2×
   extremes and colors while stationary and while moving; verify the pointer has
   one stable hotspot, settings persist on reconnect, and the real Windows
   pointer never changes. Verify no menu on the old or incompatible host,
   rejection before pairing/after disconnect, and unchanged behavior when an
   additional stream joins. Never inject a test cursor into the user's session.
