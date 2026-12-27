import SwiftUI

struct AboutScreen: View {
  @Environment(ReaderContext.self) private var reader

  var body: some View {
    List {
      Section {
        VStack(spacing: 10) {
          Image("CloudMark").resizable().scaledToFit().frame(width: 84).accessibilityHidden(true)
          Text("Audnext").font(.system(.title, design: .rounded, weight: .bold)).foregroundStyle(Color.ink)
          Text("iPhone · \(version)").font(.subheadline).foregroundStyle(Color.muted)
        }.padding(.vertical, 12).frame(maxWidth: .infinity)
      }.listRowBackground(Color.clear)

      UpdateSection()
      Section("使用帮助") {
        NavigationLink("锁屏、灵动岛与耳机") {
          List {
            Section("系统播放器") {
              Text("开始播放后，可在锁屏或控制中心暂停、切换章节和调整进度。支持灵动岛的机型可长按顶部播放区域展开操作。")
              Text("站点支持单集收藏时，Audnext 会向系统提供当前音轨的收藏操作。是否显示爱心取决于 iOS 和接入的设备。")
              Text("如已开启锁屏隐私，系统只显示 Audnext，并隐藏封面和收藏操作。混音模式下其他播放器可能接管系统媒体控制。")
            }
            Section("中断与耳机") {
              Text("耳机断开时会暂停。通话期间 iOS 可能暂停音频，通话结束后仅在系统允许时恢复。")
            }
          }.readerPage("系统媒体控制")
        }
        NavigationLink("网络和离线收听") {
          List {
            Text("站点默认使用 HTTPS。连接未加密的家庭 NAS 时，请手动填写可信局域网 IP 和端口。切换网络或应用进程结束后需要重新确认。")
            Text("离线许可有效时可继续收听已下载的音频。联网后会检查权限，补传本机书签、进度和片头片尾设置。")
            Text("选择「我的」中的「服务器与账号」可切换账号、删除本机记录或暂停局域网连接。")
          }.readerPage("网络和离线收听")
        }
      }
      Section("数据与隐私") {
        Text("账号、书库、收藏、书签和收听进度由你连接的站点管理。播放和浏览时，站点会收到相应的访问请求。")
        Text(reader.site.origin.value).font(.footnote).foregroundStyle(Color.muted).textSelection(.enabled)
        Text("设备号保存在系统钥匙串中。保持登录时，刷新凭据也保存在这台设备的钥匙串中。应用不会保存密码。")
        Text("若站点要求人机验证，会在临时网页中加载极验。该页面不接收你的账号、密码或登录凭据。")
        Text("退出登录会停止播放并清理凭据。下载的音频、播放偏好和待同步记录保留在本机，按站点、账号和设备隔离。可以在本机下载中移除音频。")
      }

      Section("开源软件") {
        Text("播放器基于 AudioBooth 改编，相关源文件遵循 Mozilla Public License 2.0。")
        NavigationLink("查看 MPL 2.0") {
          ScrollView {
            Text(license).font(.footnote.monospaced()).textSelection(.enabled).padding(20)
          }.readerPage("MPL 2.0")
        }
        if let url = URL(string: "https://github.com/hicocos/AudioBooth-audnext") {
          Link("Audnext iOS 项目", destination: url)
        }
        if let url = URL(string: "https://github.com/AudioBooth/AudioBooth") {
          Link("AudioBooth 上游项目", destination: url)
        }
      }
    }
    .scrollContentBackground(.hidden)
    .readerPage("关于")
  }

  private var version: String {
    let info = Bundle.main.infoDictionary
    let number = info?["CFBundleShortVersionString"] as? String ?? "0.0.2"
    let build = info?["CFBundleVersion"] as? String ?? "2"
    return "\(number) (\(build))"
  }

  private var license: String {
    guard let url = Bundle.main.url(forResource: "MPL-2.0", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "https://mozilla.org/MPL/2.0/" }
    return text
  }
}
