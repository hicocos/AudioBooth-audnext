# Audnext for iPhone

面向 iOS 17 及以上系统的原生有声书客户端。使用 Audnext 站点账号登录，在 iPhone、网页、Android 和桌面端之间接着听。

[下载发行版](https://github.com/hicocos/AudioBooth-audnext/releases/latest) · [安装与构建](Audnext/README.md) · [许可证](LICENSE)

## 安装

在 [Releases](https://github.com/hicocos/AudioBooth-audnext/releases) 下载文件名以 `-unsigned.ipa` 结尾的安装包。它是为 iPhone 编译的 arm64 应用，需用自己的 Apple ID 和签名工具完成签名安装。也可以在 Mac 上打开 `Audnext.xcworkspace`，选择 `Audnext` 方案并用自己的开发团队签名运行。

首次打开时输入 HTTPS 站点地址。站点需允许同源网页播放，离线下载还需要书库下载授权。

## 功能

- 首页与发现支持切换书库，按书名、作者、演播者和系列搜索。
- 播放器支持直放、重封装和 HLS，具备章节定位、待播队列、倍速、定时、片头片尾跳过、后台播放与系统媒体控制。
- 书架支持整书和单集收藏、书单与批量选集。
- 进度与书签可跨端同步。断网时保留本机记录，出现位置冲突时由读者选择。
- 本机下载支持前台断点续传、完整性校验和授权有效期管理。

## 开发

应用代码在 [Audnext](Audnext/) 下。仓库保留了 [AudioBooth](https://github.com/AudioBooth/AudioBooth) 原工程用于上游对照。Audnext 的 iPhone 目标独立构建，播放器相关改编保留 MPL 2.0 声明。
