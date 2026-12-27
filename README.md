<div align="center">

# 贴吧 Lite for iOS

用 Swift 和 UIKit 开发的第三方百度贴吧客户端，支持 iPhone 和 iPad。

[![Build iOS Unsigned IPA](https://github.com/toamdou/TiebaLite-IOS/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/toamdou/TiebaLite-IOS/actions/workflows/build-ipa.yml)
![Version](https://img.shields.io/badge/version-3.0-208AEF)
![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-208AEF)
![License](https://img.shields.io/badge/License-GPLv3-blue.svg)
![Stack](https://img.shields.io/badge/Swift%206%20%C2%B7%20UIKit-native-blue)

[下载 3.0 IPA](https://github.com/toamdou/TiebaLite-IOS/releases/download/v3.0/TiebaLite-v3.0.ipa) · [更新日志](https://github.com/toamdou/TiebaLite-IOS/releases/tag/v3.0) · [安装说明](#install)

</div>

## 界面预览

| 千袅official吧 | 帖子详情 | 设置 | 主题预览 |
| :---: | :---: | :---: | :---: |
| ![千袅official吧首页](assets/screenshots/forum.png) | ![千袅official吧帖子详情](assets/screenshots/thread.png) | ![设置](assets/screenshots/settings.png) | ![主题预览](assets/screenshots/theme.png) |

截图来自 iPhone 18 Pro 模拟器，运行 iOS 27.3。实际内容随时间和账号状态变化。

## 3.0 有什么新变化

- **找吧与搜索** 在动态页的「广场」按分类找吧、查看签到榜，或输入贴吧号精准搜索用户。
- **看帖与阅读** 在吧内横向切换板块，进入帖子后可只看楼主、跳页、切换排序，也可在设置中开启沉浸式阅读。
- **签到与消息** 从关注页顶部一键签到，在灵动岛查看进度，在消息中心查看收到的赞。
- **图片与视频** 改进长图缩放、GIF 播放和视频首帧显示，可调整搜索图片比例及图片渐显效果。
- **外观与操作** 支持深色及 AMOLED 纯黑主题、阅读字号、触感反馈和转场设置。iOS 26 及以上支持液态玻璃界面。

## 功能与限制

支持百度账号登录、关注和取消关注、点赞、帖子投票、收藏、浏览历史、内容过滤及黑名单同步。支持查看楼中楼和引用的父回复。

目前不支持发帖、回复、发送楼中楼评论、私信、推送通知或观看直播。

<a id="install"></a>

## 安装

1. 在 [Releases](https://github.com/toamdou/TiebaLite-IOS/releases/latest) 的 **Assets** 中下载 `.ipa`，系统最低要求为 iOS 17。
2. 使用 SideStore 或 AltStore 导入 IPA，使用自己的 Apple ID 重新签名并安装。下载的 IPA 无法直接安装。
3. 免费 Apple ID 签名通常有效 7 天，请在到期前刷新。部分系统能力受签名权限限制。

## 📁 项目结构

```
TiebaLite/                  App 目标：入口、Info.plist、资源、AppIcon 图标资源
Extensions/TiebaLiveActivity/ 灵动岛小组件扩展（独立 target）
Sources/TiebaNative/        主模块（唯一 Swift module，按功能分区）
  App/                        引导、会话、路由与导航壳、深链、更新
  Core/                       存储（SQLite/KV/Keychain/Cookie）、偏好、后台任务、触觉、几何
    Networking/               所有 HTTP API 客户端
    Proto/                    protobuf 编解码、视图模型映射、生成代码
  UI/                         Chrome（顶栏/底栏）、通用控件、原生行列表、图片与查看器
  Features/                   按页面分：Home / Explore / Forum / Thread / Search
                              / Profile / Messages / Settings / Auth / Web
Vendor/                     固定上游提交的 Git 子模块
Dependencies/               Bazel 构建规则和两个 JX 库的独立补丁
Signing/                    签名构建目标（描述文件不入库，CI 现场生成占位件）
```

构建入口与标签：`bazel build //:App`，主模块 `//Sources/TiebaNative:TiebaNative`。
首次克隆请用 `git clone --recurse-submodules`。已有仓库拉取更新后，先运行 `git submodule update --init` 同步锁定版本。GitHub 的源码 ZIP 不含子模块。

Bazel 将 `Vendor/` 下的源码复制到独立构建目录，再应用 `Dependencies/` 下的补丁。升级子模块时，请核对补丁并将新的子模块指针与补丁一起提交。

工具链基线（2026-12）：Bazel 10.0.0rc5（见 `.bazelversion`；Bazel 10 目前仅有 rc 预发布，正式版发布后更新该文件即可）、Xcode 27.x / Swift 6.4（Nuke 14 要求；CI 使用 `xcode-27` runner）。BCR 依赖与锁文件见 `MODULE.bazel` / `MODULE.bazel.lock`。


## 🤖 GitHub Actions 自动打包（未签名 IPA）

仓库自带工作流 [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml)：在 GitHub 的 macOS runner 上用 Bazel 出真机 arm64 产物（ad-hoc 身份 = 无签名口径）并打包 `.ipa`。

- 手动构建时，在 **Actions → Build iOS Unsigned IPA → Run workflow** 选择 Release 或 Debug，留空 `tag_name`。完成后下载 `ipa` 构建产物。
- 手动填写 `tag_name` 或推送 `v*` 标签会触发 Release 发布。

## 🙏 致谢

本项目站在这些项目的肩膀上：

- [HuanCheng65/TiebaLite](https://github.com/HuanCheng65/TiebaLite) — Kotlin 原版
- [zzc10086/TiebaLite](https://github.com/zzc10086/TiebaLite) — Kotlin 版 fork
- [Starry-OvO/aiotieba](https://github.com/Starry-OvO/aiotieba) — 贴吧协议字段参考
- [n0099/tbclient.protobuf](https://github.com/n0099/tbclient.protobuf) — 百度贴吧客户端 protobuf 定义合集

## 📄 许可证

本项目以 [GPL-3.0](LICENSE) 协议开源。

## ⚠️ 免责声明

本软件及源码**仅供学习交流使用，严禁用于商业用途**。本项目与百度官方无关，贴吧相关 API 与数据版权归百度所有，使用本项目产生的一切后果由使用者自行承担。
