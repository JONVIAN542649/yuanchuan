# 第三方组件

## Apollo 0.4.6（远程桌面，电脑端）

- 来源：https://github.com/ClassicOldSong/Apollo/releases/tag/v0.4.6
- 源码：https://github.com/ClassicOldSong/Apollo/tree/v0.4.6
- 许可证：GNU GPL v3.0（见仓库根目录 LICENSE）
- 文件：`Apollo-0.4.6.exe`（官方安装包，未修改）
- SHA-256：`42b2aefaacb3474511517a56b96ee9f0517f30ac38b5dd2fda9fd5b478f5021a`

原传在用户点击“安装远程桌面组件”后静默运行这个安装包，
并通过 Apollo 自带的本地网页接口（127.0.0.1:47990）完成配置与配对。

## Artemis v20.3.0-experimental.9（远程桌面，手机端）

- 来源：https://github.com/ClassicOldSong/moonlight-android/releases
- 许可证：GNU GPL v3.0
- 文件：`android/app/src/main/assets/artemis.apk`（官方 app-nonRoot_game-arm64-v8a-pre-release.apk，未修改）
- SHA-256：`9610c06d…3843`

原传手机端首次使用时安装它，之后通过 Apollo 一次性口令 + `art://` 链接自动配对并拉起。

## 网盘下载（电脑端）

- 百度网盘、夸克网盘、迅雷云盘的接口调用方式参考了开源项目
  YunX-Desktop（https://github.com/tidain/YunX-Desktop，GNU AGPL v3.0）。
- 原传用 Dart 重新实现（`lib/services/netdisk/`），不包含云析的任何程序文件，
  由原传自行维护，不跟随上游更新。

---

因为原传分发了以上 GPL-3.0 组件，原传本身也以 GPL-3.0 开源（见 LICENSE）。
