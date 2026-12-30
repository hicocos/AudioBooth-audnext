# Audnext

Audnext 是面向 iOS 17 及以上系统的原生有声书客户端。使用自己的 Audnext 站点账号，在 iPhone、网页、Android、鸿蒙和桌面端之间接着听。

**[下载 Audnext 0.0.7 未签名 IPA](https://github.com/hicocos/AudioBooth-audnext/releases/download/v0.0.7/Audnext-0.0.7-unsigned.ipa)** · [发行说明与校验文件](https://github.com/hicocos/AudioBooth-audnext/releases/tag/v0.0.7) · [安装与构建](Audnext/README.md) · [更新日志](Audnext/CHANGELOG.md) · [许可证](LICENSE)

[安装与升级图解](https://docs.audnext.com/docs/reader/ios/) · [iPhone 播放与离线收听](https://docs.audnext.com/docs/reader/ios-player/) · [下载 19 页 PDF](https://github.com/hicocos/AudioBooth-audnext/releases/download/v0.0.7/Audnext-iOS-0.0.7-guide.pdf)

## 0.0.7 修复了什么

- 新书开始播放后才更新连播记录。取消准备、播放失败或连续切书，保留上次收听的选集和位置。
- 打开专辑或申请播放时断网，可按设置接上同版、许可有效的本机音频。重试前不会从未确认的开头误快进。
- 撤销连播编辑时恢复被缩短的按集定时，边下边听也能继续接入新下载的集数。
- 正在读取下载清单时也能全部暂停。立即点继续，正在收尾的任务仍会回到队列。

## 安装

安装包为 arm64 iPhone 编译，未包含 Apple 签名。用 Sideloadly 或 AltStore Classic 和自己的 Apple ID 签名安装，也可以在 Mac 上打开 Audnext.xcworkspace 用 Xcode 签名运行。从旧版升级时先同步进度，沿用原开发团队和应用标识覆盖安装。请勿提前卸载旧版，卸载会删除本机下载。

首次打开时输入或扫描 HTTPS 站点地址。家庭 NAS 使用明文 HTTP 时，只能手动输入私有 IP 和端口，并在可信的局域网中确认风险。站点需允许同源播放，下载还需要相应的站点与书库权限。

[![Audnext 0.0.7 在 iPhone 模拟器中的界面，使用示例书库](https://github.com/hicocos/AudioBooth-audnext/releases/download/v0.0.7/Audnext-iOS-0.0.7-preview.jpg)](https://github.com/hicocos/AudioBooth-audnext/releases/tag/v0.0.7)

## 功能

- 左右滑动首页续听卡预览其他在听书目。点开专辑可以先看上次的简介和目录。中途断网仍能查找缓存章节，离线播放需要已下载且许可有效的音频。
- 「收听历史」默认显示未听完的书，可滑到已听完。只有一个书库时直接显示库名。找书支持书名、作者、演播者和本机搜索。
- 准备播放时可以暂停或取消。播放器支持直放、重封装、HLS、后台播放和系统媒体控制。快进和后退可单独设置，跳错位置后 12 秒内可以撤销。可调整每本书的倍速，设置片头片尾、定时淡出、睡前回听、字幕跟读和片段复听。兼容的文件音源可使用 13 种音效。
- 点选收藏单集即可连播，听到页尾再读取下一页，按集定时也能跨页。从专辑、批量选集或书单添加到临时连播后，可调整顺序、撤销编辑或保存到书单。长按字幕可记录本句和校时后的位置，书签支持筛选后导出文本。
- 多音轨专辑可以只下载几集，后续按需追加。每集校验完成就能听，未下载的集数不会混进离线队列。可离线检查缺失和损坏的音频，联网后按需修复。
- 支持本机收听足迹、每日目标、书签检索、跨设备进度同步与冲突处理。账号安全页可管理登录设备并分卷导出已同步的个人记录。支持的站点还可以用恢复码找回密码、预览续期码或使用积分续期。
- 播放器随封面换色，可切换网格、点阵、波纹或经典外观。声音光效在本机处理，无需麦克风。可设置字号、纯黑背景、夜间播放器和锁屏隐私。播放异常时，可用「我的 → 连接检查」分别检查站点、账号和书目授权。

## 开发

应用代码在 [Audnext](Audnext/) 下。仓库保留了 [AudioBooth](https://github.com/AudioBooth/AudioBooth) 原工程用于上游对照。Audnext 的 iPhone 目标独立构建，播放器相关改编保留 MPL 2.0 声明。
