# 第三方组件

## Apollo 0.4.6（远程桌面，电脑端）

- 来源：https://github.com/ClassicOldSong/Apollo/releases/tag/v0.4.6
- 源码：https://github.com/ClassicOldSong/Apollo/tree/v0.4.6
- 许可证：GNU GPL v3.0（见仓库根目录 LICENSE）
- `apollo/runtime` 仅提取官方安装包中的 sunshine.exe、zlib1.dll、assets，保留原版文件。未捆绑服务安装器、脚本和虚拟显示驱动。
- 原安装包 SHA-256 为 `42b2aefaacb3474511517a56b96ee9f0517f30ac38b5dd2fda9fd5b478f5021a`。
- sunshine.exe SHA-256 为 `42873835596CEEC3FE8BFE764AB06816D3EB90122569EB524AA34AFFC6B057EE`。

## Artemis v20.3.0-experimental.9（Android）

- [上游源码](https://github.com/ClassicOldSong/moonlight-android/tree/cac4b55ad8b118bdfa95fade6df1af7b9fa174fa)，GPL v3，许可证位于 `android/artemis/LICENSE.txt`。
- 2026-12-16 将 Java 和资源改为 Android 库，增加原传的配对入口、局域网限制、触控板和显示配置，移除 AI 3D 渲染与独立应用入口。
- 从同版本官方 app-nonRoot_game-arm64-v8a-pre-release.apk 提取 libmoonlight-core.so。SHA-256 为 `C585F9C20F34BCC4BBA7F4DF4DC1A635062BAEE3AEAE136AE182EFF52295B10F`。
- [ShieldControllerExtensions 1.0.1](https://github.com/cgutman/ShieldControllerExtensions/tree/1.0.1) 保留 Java 源码和 `android/artemis/LICENSE-Shield`。

## 网盘下载（电脑端）

- 百度网盘、夸克网盘、迅雷云盘的接口调用方式参考了开源项目
  YunX-Desktop（https://github.com/tidain/YunX-Desktop，GNU AGPL v3.0）。
- 原传用 Dart 重新实现（`lib/services/netdisk/`），不包含云析的任何程序文件，
  由原传自行维护，不跟随上游更新。

## libsodium 1.0.20（密码保险箱核心原语，Phase 0）

- 来源：https://github.com/jedisct1/libsodium/releases/download/1.0.20-RELEASE/libsodium-1.0.20-msvc.zip
- 许可证：ISC License
- 原压缩包 `libsodium-1.0.20-msvc.zip` SHA-256：`2FF97F9E3F5B341BDC808E698057BEA1AE454F99E29FF6F9B62E14D0EB1B1BAA`
- Windows 提取文件 `third_party/libsodium/windows/x64/libsodium.dll`（`x64/Release/v143/dynamic/libsodium.dll`）SHA-256：`F1B56EB55A86EDEE37A2614C8BD38272AC325EC6FA6FA7A4088A4D1A42815C4C`
- Android 源码包 `libsodium-1.0.20.tar.gz` SHA-256：`EBB65EF6CA439333C2BB41A0C1990587288DA07F6C7FD07CB3A18CC18D30CE19`
- Android 交叉编译产物 `android/app/src/main/jniLibs/arm64-v8a/libsodium.so`（Android NDK `28.2.13676358`，`arm64-v8a`，API 26，`-Wl,-z,max-page-size=16384`，已 strip）SHA-256：`39AA2599201971534BB1C1ADEFE46A6E175D710EA44DFE55098819380584568D`

---

因为原传分发了以上 GPL-3.0 组件，原传本身也以 GPL-3.0 开源（见 LICENSE）。
