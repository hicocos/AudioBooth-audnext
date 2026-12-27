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
        NavigationLink("选集、片段复听与字幕") {
          List {
            Section("选集连播") {
              Text("在书单里点加号，选择专辑后勾选集数。也可以搜索 5-12，再点「全选结果」。")
              Text("播放时点右上角的列表按钮，可回到之前的单集或选择下一项。换成新的选集会同时更新系统播放顺序。")
            }
            Section("片段复听") {
              Text("音频准备好后，在播放器的「更多」选择「片段复听」。可选刚才 30 秒，或标记起点 A 和终点 B。片段至少 2 秒，选集时限制在当前音轨。")
              Text("最后一遍结束后继续顺序播放。手动跳出片段或点复听条上的关闭按钮可提前结束。复听和按章节定时会互相替换，按分钟定时可同时使用。")
            }
            Section("字幕与音效") {
              Text("点封面右下角的字幕按钮，导入本机的 SRT、VTT 或 LRC 文件。可按整书或单集校时，点对应句子即可跳转。")
              Text("兼容的本机、直放和重封装文件支持音效。HLS 转码采用原声。快节奏仅加速持续静音。")
            }
          }.readerPage("收听技巧")
        }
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
            Text("在「本机下载」点「专辑详情」可离线选集和查看本机书签。离线许可有效时可继续收听。联网后会检查权限，补传书签、进度和片头片尾设置。")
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
    let number = info?["CFBundleShortVersionString"] as? String ?? "0.0.3"
    let build = info?["CFBundleVersion"] as? String ?? "3"
    return "\(number) (\(build))"
  }

  private var license: String {
    guard let url = Bundle.main.url(forResource: "MPL-2.0", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "https://mozilla.org/MPL/2.0/" }
    return text
  }
}
