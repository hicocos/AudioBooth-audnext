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
        NavigationLink("播放、定时与睡前回听") {
          List {
            Section("播放器") {
              Text("双击封面左侧后退，右侧快进，中间播放或暂停。长按添加书签。可在「播放与外观 → 播放」开关封面手势。左下角可选择系统音频输出。")
              Text("点当前时间精确跳转，点全书百分比切换时间轴，点右侧时间切换剩余时长和总时长。倍速面板可单独记住本书速度。")
              Text("「续播时回退」默认关闭。开启后，从站点位置续听或暂停至少 30 秒后可回退几秒，不会退到上一章。")
            }
            Section("睡眠定时") {
              Text("点月亮选择分钟或章节数。计时中可追加时长、再听一章或改为到点播完本章再停。按分钟的计时在暂停时也继续。")
              Text("淡出只影响 Audnext 的音量。定时结束后，可在定时面板或「我的 → 今日收听」回听入睡前的内容。只在本机保留最近一次，关闭「记住睡前位置」会清除。")
            }
            Section("整书听完") {
              Text("自然播完整书后，确认最后进度和听完状态再向站点标记。选集、手动停止和未解决的冲突不会直接触发。可在「播放与外观 → 播放」关闭。")
            }
          }.readerPage("播放与睡眠")
        }
        NavigationLink("选集、片段复听与字幕") {
          List {
            Section("选集连播") {
              Text("在书单里点加号，选择专辑后勾选集数。也可以搜索 5-12，再点「全选结果」。")
              Text("点播放器右上角的列表按钮，可搜索、回到之前的单集或选择下一项。左滑或长按调整后续顺序，原书单和收藏不变。")
              Text("重开应用后，在底栏「播放」继续上次连播。首页进度与本机选集吻合时，也可以在首页点「继续选集」。")
            }
            Section("片段复听") {
              Text("音频准备好后，在播放器的「更多」选择「片段复听」。可选刚才 30 秒，或标记起点 A 和终点 B。片段至少 2 秒，选集时限制在当前音轨。")
              Text("最后一遍结束后继续顺序播放。手动跳出片段或点复听条上的关闭按钮可提前结束。复听和按章节定时会互相替换，按分钟定时可同时使用。")
            }
            Section("字幕与音效") {
              Text("点封面右下角的字幕按钮，导入本机的 SRT、VTT 或 LRC 文件。可按整书或单集校时，点对应句子即可跳转。")
              Text("长按可复听至少 2 秒的字幕句子。在字幕页右上角可调整字号，或选择跟读时保持亮屏。")
              Text("兼容的本机、直放和重封装文件支持音效。HLS 转码采用原声。快节奏仅加速持续静音。")
            }
          }.readerPage("收听技巧")
        }
        NavigationLink("找书、收听历史与每日目标") {
          List {
            Section("找书") {
              Text("有许可有效的下载时，选择「本机」可按书名、作者或演播者查找。恢复联网后可手动切回「书目」。本机搜索词不会自动填入站点搜索。")
              Text("点搜索栏可查看最近搜索，长按某个词可单独删除。目录和选集支持输入多个集数或范围，例如 2、5-12、18。")
            }
            Section("收听记录") {
              Text("「我的 → 收听历史」可查看站点的已听完和在听书目。「本机记录」按音频版本显示在这台 iPhone 上最后听到的位置。")
              Text("在「书架 → 在听」长按书目，可从最近在听移除。进度、书签、统计和本机记录都会保留。再次播放后可能重新出现。")
              Text("在「我的」点今日收听卡片，或在「收听历史」点「足迹日历」，可设置每日目标、选择日期和回听。已同步时长包含其他设备，下方书目来自这台 iPhone。")
            }
          }.readerPage("找书与记录")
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
            Text("下载在前台进行。切到后台会保存断点，回来后继续。点下载页右上角的菜单可以批量复核许可和整理空间。")
            Text("播放异常时可在「我的 → 连接检查」分别检查站点、登录和书目权限。若有进度冲突，请在「我的 → 进度同步」选择续听位置。")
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
        Text("最近搜索按账号和书库保存在这台设备上，本机和站点搜索分开记录。可在「播放与外观 → 工具」关闭并清除。主题与字号仅在手动选择同步时与站点交换。")
        Text("在「我的 → 账号安全 → 导出个人记录」可将已同步的进度、书签和收听历史保存到“文件”。导出文件可能包含明文笔记。")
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
    let number = info?["CFBundleShortVersionString"] as? String ?? "0.0.4"
    let build = info?["CFBundleVersion"] as? String ?? "4"
    return "\(number) (\(build))"
  }

  private var license: String {
    guard let url = Bundle.main.url(forResource: "MPL-2.0", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "https://mozilla.org/MPL/2.0/" }
    return text
  }
}
