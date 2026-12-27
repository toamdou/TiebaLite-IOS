<div align="center">

# 贴吧 Lite-IOS

**第三方百度贴吧 iOS 客户端** ；最低 iOS 17

[![Build iOS Unsigned IPA](https://github.com/toamdou/TiebaLite-IOS/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/toamdou/TiebaLite-IOS/actions/workflows/build-ipa.yml)
![Version](https://img.shields.io/badge/version-2.2.0-208AEF)
![Platform](https://img.shields.io/badge/platform-iOS%2017%2B-208AEF)
![License](https://img.shields.io/badge/License-GPLv3-blue.svg)
![Stack](https://img.shields.io/badge/Swift%206%20%C2%B7%20UIKit-native-blue)

</div>

---

## ✨ 功能一览

### ✅ 已实现

**浏览**

- ✅ 关注页：关注吧列表、最近访问、关注吧动态
- ✅ 动态页：推荐 / 关注 / 热榜
- ✅ 吧页：分类浏览、排序、吧资料、单吧签到、关注 / 取关
- ✅ 帖子页：楼层列表、楼中楼（子回复）、父回复引用、楼层排序
- ✅ 搜索：吧 / 帖 / 人
- ❓ 消息中心：回复我的 / 提到我的（未经测试，可能存在Bug）
- ✅ 用户主页：资料与发帖浏览
- ✅ 历史记录与收藏夹

**互动**

- ✅ 登录：百度通行证 WebView 授权
- ✅ 点赞 / 取消点赞（帖子、楼层）
- ✅ 收藏 / 取消收藏帖子
- ✅ 一键签到：批量吧签到 + 灵动岛 Live Activity 实时进度

**体验**

- ✅ 深色模式（含 AMOLED 纯黑）
- ✅ 液态玻璃顶栏 / 底栏与原生转场（iOS 26+）
- ✅ 触感反馈
- ✅ 图片查看器
- ✅ 视频播放
- ✅ 广告 / 直播内容过滤
- ❓ 屏蔽：屏蔽词 / 屏蔽用户 / 屏蔽吧
- ✅ 阅读字号、省流量模式、图片加载质量三档
- ✅  App scheme 深链
- ✅ iPad 适配

### ❌ 未实现

- ❌ 发帖 / 回复 / 楼中楼发言 —— 只读 + 轻互动，无法发言
- ❌ 私信
- ❌ 推送通知（应用不带推送权限）
- ❌ 直播观看（信息流中已过滤）
- ❌ 投票等帖子内互动插件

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

**两种触发方式：**

1. **手动构建**：仓库页 → **Actions** → **Build iOS Unsigned IPA** → **Run workflow**（可选 Release / Debug）→ 在本次运行页面下载 Artifact：`TiebaLite-<版本>.ipa`（最低 iOS 17，同一份二进制在 iOS 26+ 上启用液态玻璃等新特性）；打 `v*` tag 时同时发布 Release。

## 📱 通过 SideStore / AltStore 安装

CI 产出的是**未签名 IPA**，不能直接安装，需要 SideStore / AltStore 用你自己的 Apple ID 重签后侧载：

免费 Apple ID 的限制：签名 **7 天有效**（SideStore 可自动刷新）、最多同时签 **3 个 App**、部分能力（推送 / App Groups 等）不可用。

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
