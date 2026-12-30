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
        NavigationLink("首页、专辑与播放器外观") {
          List {
            Section("预览与续听") {
              Text("在首页左右滑动续听卡，当前播放会继续。轻点封面看详情，点「继续收听」换书。只有一个可读书库时直接显示库名。")
              Text("准备播放时先显示已有进度，准备好后会核对续听位置。中间的按钮可暂停，右上角的「×」可取消准备并保留原连播记录。")
            }
            Section("专辑与缓存") {
              Text("点头图查看完整封面和书名。加载详情时可以先切换到目录、书签或相关作品。再次打开同一版音频时，会先显示缓存的简介和目录。")
              Text("断网后可以在「找书」或「书架 → 本机书目」查看缓存详情和搜索章节。恢复联网后点「重试」。只有已下载且许可有效的音频可以离线播放。")
              Text("详情缓存最多保存 12 小时、24 本，共 16 MB。可在「播放与外观 → 网络」清除。退出登录会清理缓存，本机下载会保留。")
            }
            Section("封面与光效") {
              Text("播放器默认跟随封面取色，黑白封面和缺少封面时沿用主题色。在「更多」或「播放与外观 → 外观」可关闭取色，也可选暖色黑底的夜间播放器。")
              Text("在外观设置预览玻璃背景、调整声音光效。光效使用本机正在播放的音频，无需麦克风。经典模式、夜间播放器、降低透明度、减弱动效或音源不支持时会停用。")
            }
          }.readerPage("浏览与外观")
        }
        NavigationLink("播放、定时与睡前回听") {
          List {
            Section("播放器") {
              Text("双击封面左侧后退，右侧快进，中间播放或暂停。长按添加书签。可在「播放与外观 → 播放」开关封面手势。左下角可选择系统音频输出。")
              Text("点当前时间精确跳转，点全书百分比切换时间轴，点右侧时间切换剩余时长和总时长。倍速面板可单独记住本书速度。")
              Text("拖动进度条可预览目标章节，松手后跳转。刚才跳错了？12 秒内点「更多 → 撤销跳转」可回到原位置。连续点快进或后退可一起撤销。")
              Text("在「播放与外观 → 播放」可分别设置快进、后退的秒数。想只打开播放器看进度，可以关闭「点开播放器时续播」。")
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
            Section("收藏单集") {
              Text("在「书架 → 收藏」点一条单集，从这集开始连播。右侧菜单可选「只播放这一集」。集数后的「+」表示还有后续收藏，播到页尾会继续加载。")
              Text("按集定时和「再听一集」都可跨页。手动编辑、搜索、加入书单或重开应用时，只使用已加载的内容。想继续自动翻页，可撤销编辑或从收藏列表重新点选。")
            }
            Section("选集连播") {
              Text("在书单里点加号，选择专辑后勾选集数。也可以搜索 5-12，再点「全选结果」。长专辑用「快选」可按顺序加选。点底部「已选」查看所有勾选和原速时长。")
              Text("拖动书单中的组首可以移动整组选集。调整第一组后会回到顶部。另一台设备先改过书单时，请核对新顺序再拖动。")
              Text("已在播放时，可从专辑、选集或书单选择「下一项播放」或「添加到连播末尾」。点播放器右上角的列表可查看、搜索或切换。")
              Text("在「当前连播」左滑或长按调整接下来的内容。点右上角的菜单可拖动排序、清空接下来，或将全部或从当前项起的内容加入书单。调整顺序不会改动原书单。")
              Text("重开应用后，在底栏「播放」继续上次连播。首页进度与本机选集吻合时，也可以在首页点「继续选集」。")
            }
            Section("片段复听") {
              Text("音频准备好后，在播放器的「更多」选择「片段复听」。可选刚才 30 秒，或标记起点 A 和终点 B。片段至少 2 秒，选集时限制在当前音轨。")
              Text("最后一遍结束后继续顺序播放。手动跳出片段或点复听条上的关闭按钮可提前结束。复听和按章节定时会互相替换，按分钟定时可同时使用。")
            }
            Section("字幕与音效") {
              Text("点封面右下角的字幕按钮，导入本机的 SRT、VTT 或 LRC 文件。可按整书或单集校时，点对应句子即可跳转。")
              Text("长按句子可选择「为本句添加书签」，带入句子和校时后的位置。时长达到 2 秒的句子还可复听。右上角可调整字号或让跟读时保持亮屏。")
              Text("兼容的本机、直放和重封装文件支持音效。HLS 转码采用原声。快节奏仅加速持续静音。")
            }
          }.readerPage("收听技巧")
        }
        NavigationLink("找书、书签、足迹与每日目标") {
          List {
            Section("找书") {
              Text("有许可有效的下载时，选择「本机」可按书名、作者或演播者查找。恢复联网后可手动切回「书目」。本机搜索词不会自动填入站点搜索。")
              Text("点搜索栏可查看最近搜索，长按某个词可单独删除。目录和选集支持输入多个集数或范围，例如 2、5-12、18。")
            }
            Section("书签与笔记") {
              Text("在「播放与外观 → 播放」开启「长按封面直接保存书签」即可快速记下位置。未联网时先保存在本机，联网后再同步。")
              Text("在「我的 → 我的书签」搜索或筛选，点导出按钮保存为文本。可选是否包含待同步的笔记。文本含明文笔记，请保存到可信位置。")
            }
            Section("收听记录") {
              Text("「我的 → 收听历史」默认显示未听完的书，左右滑动可以切换到已听完。从首页或书架点「已听完」可直接查看。离线时显示这台 iPhone 上的收听记录。")
              Text("在「书架 → 在听」长按书目，可从最近在听移除。进度、书签、统计和本机记录都会保留。再次播放后可能重新出现。")
              Text("点「我的」里的今日收听或「收听历史 → 足迹日历」，可设置每日目标、对比近两周和选择日期回听。已同步时长包含其他设备，下方书目来自这台 iPhone。")
            }
          }.readerPage("找书与记录")
        }
        NavigationLink("锁屏、灵动岛与耳机") {
          List {
            Section("系统播放器") {
              Text("开始播放后，可在锁屏或控制中心暂停、切换章节和调整进度。支持灵动岛的机型可长按顶部播放区域展开操作。")
              Text("站点支持单集收藏时，Audnext 会向系统提供当前音轨的收藏操作。是否显示爱心取决于 iOS 和接入的设备。")
              Text("在「播放与外观 → 播放」可允许系统播放器添加书签。显示哪些操作由 iOS 和外接设备决定。开启锁屏隐私后，系统只显示 Audnext，并隐藏封面、收藏和书签。")
              Text("耳机切换键可改为后退和快进。这个设置也适用于系统的上一首和下一首。混音时其他播放器可能接管系统媒体控制。")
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
            Text("在多音轨专辑选择「选集下载」，按标题或范围选中想听的集数。点「追加下载」可补齐整本。下载在前台进行，切到后台保存断点，回来后继续。")
            Text("目录和批量选集可打开「仅看本机可听」。已有完整单集时可点「播放已下载」。新下载的后续集数会接上。自己选的单集和调整过的连播顺序会保留。")
            Text("点「本机下载」右上角的菜单可复核许可、检查本机音频或整理空间。检查可以离线进行。发现缺失或损坏时可联网修复，其他许可有效的单集仍可听。")
            Text("播放异常时可在「我的 → 连接检查」分别检查站点、登录和书目权限。若有进度冲突，请在「我的 → 进度同步」选择续听位置。")
            Text("选择「我的」中的「服务器与账号」可切换账号、删除本机记录或暂停局域网连接。")
          }.readerPage("网络和离线收听")
        }
        NavigationLink("找回密码与账号续期") {
          List {
            Section("忘记密码") {
              Text("连接站点后点「找回密码」，输入用户名和 43 位一次性恢复码。恢复码可向站点管理员或已绑定的 Telegram 机器人获取。")
              Text("重设密码后，所有设备都需要重新登录。如果提交后断网，先试用新密码登录。")
            }
            Section("会员到期") {
              Text("到期后 7 天内，在支持续期的站点可从登录页点「账号续期」。输入用户名和当前密码，再预览续期码或查询积分价格。登录后可用「我的 → 积分与会员」。")
              Text("确认前核对账号、天数、花费和预计有效期。若没收到回执，先核对会员期限和积分流水，或重试原申请，避免重复扣费。")
            }
          }.readerPage("找回密码与账号续期")
        }
        if let url = URL(string: "https://docs.audnext.com/docs/reader/ios/") {
          Link("iPhone 安装与升级指南", destination: url)
        }
        if let url = URL(string: "https://docs.audnext.com/docs/reader/ios-player/") {
          Link("播放与离线收听图解", destination: url)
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
    let number = info?["CFBundleShortVersionString"] as? String ?? "0.0.6"
    let build = info?["CFBundleVersion"] as? String ?? "6"
    return "\(number) (\(build))"
  }

  private var license: String {
    guard let url = Bundle.main.url(forResource: "MPL-2.0", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return "https://mozilla.org/MPL/2.0/" }
    return text
  }
}
