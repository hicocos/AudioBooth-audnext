# Audnext for iPhone

原生 SwiftUI 客户端，目标为 iOS 17 及以上。主工程使用 Swift 6。双击源码根目录里的 **Audnext.xcworkspace**，选择 **Audnext** 方案。iPhone 目标只依赖 Apple 系统框架。

## 安装发行版 IPA

1. 从 [GitHub Releases](https://github.com/hicocos/AudioBooth-audnext/releases) 下载 `Audnext-0.0.1-unsigned.ipa`。此包为 iPhone 真机编译，最低系统版本为 iOS 17。
2. 发行版不含 Apple 签名和描述文件。可以在自己的 Mac 或 Windows 电脑上用 [Sideloadly](https://sideloadly.io/) 选择 iPhone 和 IPA，使用自己的 Apple ID 进行签名安装。也可在已配置 [AltStore Classic](https://faq.altstore.io/) 的设备上导入 IPA。
3. 按系统提示信任自己的开发者证书，必要时在“设置 → 隐私与安全性”开启开发者模式并重启设备。免费个人签名通常需要每 7 天续签。账号和签名材料请仅在你信任的设备上使用。

## 在 Mac 上运行

1. 建议使用 Xcode 26.3，并安装 iOS 模拟器运行时。
2. 在 Xcode 选择一台 iPhone 模拟器，按 **⌘R**。模拟器无需配置个人签名。
3. 真机使用时，在 `Audnext` 目标的 **Signing & Capabilities** 选择自己的开发团队和唯一的 Bundle ID。也可以复制 `Audnext/Local.xcconfig.example` 为 `Audnext/Local.xcconfig`，再填写团队 ID 和 Bundle ID。保留自动签名，私有文件已加入 Git 忽略规则。

在源码根目录也可以只编译模拟器版本。

```bash
xcodebuild -workspace Audnext.xcworkspace -scheme Audnext \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

在 Mac 上执行 `Audnext/Scripts/package-ipa.sh` 可生成未签名的真机 IPA 和 SHA-256 校验文件，输出在 `Audnext/build/`。GitHub 上也可以从 Actions 页手动运行 **Build Audnext IPA**。流程使用只读仓库权限，不需要上传证书。

## 连接站点

输入站点的 HTTPS 地址，例如 `https://books.example.org`。可填写端口，省略协议时默认使用 HTTPS。地址中不带 `/app/`、`/api/v1` 或 `/abs`。局域网站点也需要设备信任的 HTTPS 证书，并允许应用访问本地网络。

客户端使用 Audnext 的 `/api/v1` 同源会话和 `transport=web`。请用已有的读者账号登录。站点可按需要求极验或 Telegram 绑定码。站点需开放同源播放，下载还需相应的站点策略和书库授权。只对独立 App 证书入口开放媒体的站点可登录和浏览，当前版本未接入原生 Bearer 与 mTLS 播放。

## 常用操作

| 页面 | 可以做什么 |
| --- | --- |
| 首页 | 切换书库、继续收听、查看新书和系列 |
| 发现 | 按书目、作者、演播者、系列搜索，筛选收听状态。搜索框也能粘贴本站网页或 Android 的书籍分享链接 |
| 播放 | 连播、章节、快进后退、倍速、定时、跳片头片尾、书签、待播和系统播放控制。轻点进度条下方的已播时间可精确跳转 |
| 书架 | 管理整书收藏、单集、书单、在听和本机下载。专辑详情的更多菜单支持批量选集，例如 `1,5-12` |
| 我的 | 查看听时、进度冲突、设备、站内消息和反馈，调整下载策略、外观与锁屏隐私 |

## 本机数据和同步

- 密码只用于当次登录。系统钥匙串保存设备登记号，勾选保持登录后还保存一次性刷新凭据。刷新请求串行执行，若站点已消费凭据而响应丢失，需重新登录。退出清除登录凭据并保留设备登记。
- 进度、书签草稿、待播队列和下载按站点、账号、设备隔离，放在应用沙盒的 Application Support 目录并排除系统备份。退出会清空播放和下载队列，已下载文件、待同步记录和本机偏好会保留。同一账号用原设备登记登录后可继续处理。卸载前请先完成同步。
- 收听、暂停、跳转和停止事件先保存在本机，按分支顺序提交。收到匹配的持久回执后才清理。发生跨设备冲突时，到 **我的 → 进度同步** 选择本次位置、站点位置或指定章节。两边的实际听时都会保留。
- 下载采用 512 KiB 分段、强 ETag 和完整文件 SHA-256 校验。下载在前台进行，切到后台保存断点，回来后继续。系统回收应用后可恢复未手动暂停的队列。可在 **我的 → 播放与外观** 限制为 Wi-Fi 下载。
- 离线冷启动要求已保持登录、登录记录仍在有效期内、存在已下载书目且许可有效。音频受 iOS 文件保护，离线授权和进度回传有各自的截止时间。联网时复核权限，过期副本可更新许可或由读者确认清理。没有可用同步会话时，播放器会提示只保存本机位置，已保存的待同步事件仍会保留。若本机独有的位置与站点进度不同，下次联网打开副本时可以选择从哪一处继续。
- 系统播放控制采用整书或所选单集时间轴。暂停时短暂保留在线名额，需要马上让出名额时请选择播放器菜单里的 **停止并释放名额**。切书、明确停止和退出都会尝试关闭旧会话，网络中断时保留释放指令。

## 工程与验证范围

`App/` 包含 SwiftUI、AVFoundation、MediaPlayer、Keychain 和临时网页验证。 `Core/` 包含协议、时间轴、播放状态、离线文件和进度同步。两部分编入同一 iPhone 目标。为便于无设备开发，SwiftPM 可以单独编译核心并运行 `Tests/` 下的 Swift Testing 用例。

```bash
swift test --package-path Audnext
```

Apple 平台使用 CryptoKit。Linux 使用系统 OpenSSL，Debian 环境需要 `libssl-dev`。Linux 测试和类型检查不覆盖 Apple SDK、签名、实际音频输出或系统行为。

本次在 Linux 上用隔离的 Audnext HTTPS 测试站和合成静音音轨完成过登录刷新、书库、收藏、书签、书单、直放范围响应、HLS 清单与分片、续期与关闭、进度回执、冲突选择及下载后离线补传的联调。单播放名额下已连续切书 20 次。测试站已拆除，源码不包含站点凭据或测试用户。

**真机验证范围**　构建和核心测试无法覆盖个人签名安装、钥匙串、实际解码、HLS 分片 Cookie、后台与锁屏控制、耳机与系统中断，以及按站点启用的第三方验证。

## 来源

播放器、系统音频会话和锁屏控制基于 AudioBooth 的对应实现改编，保留 MPL 2.0 声明。许可证位于源码根目录 `LICENSE` 和应用资源 `Resources/MPL-2.0.txt`。品牌图、灯塔与海湾插画来自 Audnext 桌面端 `apps/assets`，应用图标已处理为无透明通道的 1024 × 1024 PNG。对外分发时应提供对应版本的受许可源文件，并复核品牌、内容授权、隐私披露和商店要求。
