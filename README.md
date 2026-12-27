# Audnext

Audnext 是面向 iOS 17 及以上系统的原生有声书客户端。使用自己的 Audnext 站点账号，在 iPhone、网页、Android 和桌面端之间接着听。

**[下载 Audnext 0.0.3 IPA](https://github.com/hicocos/AudioBooth-audnext/releases/download/v0.0.3/Audnext-0.0.3-unsigned.ipa)** · [发行说明与校验文件](https://github.com/hicocos/AudioBooth-audnext/releases/tag/v0.0.3) · [安装与构建](Audnext/README.md) · [更新日志](Audnext/CHANGELOG.md) · [许可证](LICENSE)

## 安装

安装包为 arm64 iPhone 编译，未包含 Apple 签名。用 Sideloadly 或 AltStore Classic 和自己的 Apple ID 签名安装，也可以在 Mac 上打开 Audnext.xcworkspace 用 Xcode 签名运行。从旧版升级时先同步进度，沿用原开发团队和应用标识覆盖安装，保留本机下载。

首次打开时输入或扫描 HTTPS 站点地址。家庭 NAS 使用明文 HTTP 时，只能手动输入私有 IP 和端口，并在可信的局域网中确认风险。站点需允许同源播放，下载还需要相应的站点与书库权限。

[![Audnext 0.0.3 在 iPhone 模拟器中的界面，使用示例书库](https://github.com/hicocos/AudioBooth-audnext/releases/download/v0.0.3/Audnext-iOS-0.0.3-preview.jpg)](https://github.com/hicocos/AudioBooth-audnext/releases/tag/v0.0.3)

## 功能

- 首页可继续上次选集、自定义常用入口、查看消息和公告。找书支持书名、作者、演播者和本机搜索。
- 播放器支持直放、重封装、HLS、后台播放和系统媒体控制。可调整每本书的倍速，设置片头片尾、定时淡出、睡前回听、字幕跟读和片段复听。兼容的文件音源可使用 13 种音效。
- 书架支持整书与单集收藏、书单分组选集、从中间连播和调整后续顺序。使用中途断网可直接查看本机书目和离线书单。下载支持断点续传、批量操作、完整性校验和许可到期提醒。
- 支持本机收听足迹、每日目标、书签检索、跨设备进度同步与冲突处理。账号安全页可管理登录设备并分卷导出已同步的个人记录。
- 可设置主题、字号、夜间播放器和锁屏隐私。播放异常时，可用「我的 → 连接检查」分别检查站点、账号和书目授权。

## 开发

应用代码在 [Audnext](Audnext/) 下。仓库保留了 [AudioBooth](https://github.com/AudioBooth/AudioBooth) 原工程用于上游对照。Audnext 的 iPhone 目标独立构建，播放器相关改编保留 MPL 2.0 声明。
