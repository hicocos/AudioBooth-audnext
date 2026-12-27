# Audnext

Audnext 是面向 iOS 17 及以上系统的原生有声书客户端。使用自己的 Audnext 站点账号，在 iPhone、网页、Android 和桌面端之间接着听。

[下载最新发行版](https://github.com/hicocos/AudioBooth-audnext/releases/latest) · [安装与构建](Audnext/README.md) · [更新日志](Audnext/CHANGELOG.md) · [许可证](LICENSE)

## 安装

在 [0.0.2 发布页](https://github.com/hicocos/AudioBooth-audnext/releases/tag/v0.0.2) 下载 **Audnext-0.0.2-unsigned.ipa**。这是为 arm64 iPhone 编译的未签名安装包，需用自己的 Apple ID 和签名工具安装。升级时请尽量沿用之前的开发团队和应用标识。也可以在 Mac 上打开 Audnext.xcworkspace 并用 Xcode 签名运行。

首次打开时输入或扫描 HTTPS 站点地址。家庭 NAS 使用明文 HTTP 时，只能手动输入私有 IP 和端口，并在可信的局域网中确认风险。站点需允许同源播放，下载还需要相应的站点与书库权限。

## 功能

- 首页支持近期馆藏缓存、自定义入口和消息提醒。发现页可换书，找书页支持分页、排序和进度筛选。
- 播放器支持直放、重封装和 HLS，提供章节跳转、倍速、定时、片头片尾、字幕跟读、后台播放与系统媒体控制。兼容的文件音源可使用 13 种音效。
- 书架支持整书与单集收藏、按专辑连播和书单分组选集。
- 支持多账号、本机收听足迹、书签检索、跨设备进度同步和离线冲突处理。
- 本机下载支持前台断点续传、完整性校验和授权有效期管理。

## 开发

应用代码在 [Audnext](Audnext/) 下。仓库保留了 [AudioBooth](https://github.com/AudioBooth/AudioBooth) 原工程用于上游对照。Audnext 的 iPhone 目标独立构建，播放器相关改编保留 MPL 2.0 声明。
