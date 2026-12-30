import Foundation

/// Keep response bodies, credentials and resource URLs out of user-facing errors.
enum ReaderError: LocalizedError, Equatable, Sendable {
  case invalidSite
  case invalidLocalAddress
  case localPaused
  case invalidResponse
  case invalidSession
  case loginRequired
  case network
  case unavailable
  case storage
  case insufficientSpace
  case progress
  case mediaChanged
  case offlineExpired
  case downloadDenied
  case damagedAudio
  case missingTrack
  case retryLater(code: String, seconds: Int, reason: String? = nil)
  case explanation(String)
  case server(Int, String, reason: String? = nil)

  var invalidatesEntry: Bool {
    switch self {
    case .unavailable, .mediaChanged, .server(409, "MEDIA_VERSION_CHANGED", _), .server(404, _, _): true
    default: false
    }
  }

  var deniesBook: Bool {
    switch self {
    case .server(403, _, _), .server(404, _, _), .server(410, _, _): true
    default: false
    }
  }

  var removesPreview: Bool {
    switch self {
    case .loginRequired, .invalidSession, .server(401, _, _), .server(403, _, _), .server(404, _, _),
      .server(410, _, _):
      true
    default: false
    }
  }

  var isUnauthorized: Bool { if case .server(401, _, _) = self { return true }; return false }
  var isForbidden: Bool { if case .server(403, _, _) = self { return true }; return false }

  var code: String? {
    if case .retryLater(let code, _, _) = self { return code }
    if case .server(_, let code, _) = self { return code }
    return nil
  }

  var retryDelay: Int? {
    if case .retryLater(_, let seconds, _) = self { return seconds }
    if case .server(429, _, nil) = self { return 15 }
    return nil
  }

  /// Offline grants remain subject to local expiry and cached site rules.
  /// Only a connection outage or a plain reverse-proxy failure qualifies.
  var permitsOfflineFallback: Bool {
    switch self {
    case .network, .localPaused, .server(502, "", nil), .server(504, "", nil): true
    default: false
    }
  }

  var canRetry: Bool {
    switch self {
    case .network, .server(408, _, _), .server(500...599, _, _): true
    default: false
    }
  }

  var errorDescription: String? {
    switch self {
    case .invalidLocalAddress: return "HTTP 只允许手动输入局域网私有 IP 和可选端口。公网或域名请使用 HTTPS。"
    case .localPaused: return "局域网 HTTP 连接已暂停，请在可信 Wi-Fi 或有线网络上重新确认。"
    case .invalidSite: return "请输入 HTTPS 站点地址，例如 https://books.example.org，请勿填写子路径。"
    case .invalidResponse: return "站点返回的数据不完整，请刷新后重试。"
    case .invalidSession: return "未收到与当前站点匹配的登录凭据，请检查站点或反向代理设置。"
    case .loginRequired: return "登录已失效，请重新登录。"
    case .network: return "暂时无法连接站点，请检查地址、网络和 HTTPS 证书。"
    case .unavailable: return "当前账号暂时无法播放这本书，请检查站点策略和书库授权。"
    case .insufficientSpace: return "本机可用空间不足，释放空间后可继续下载。"
    case .storage: return "无法安全保存本机数据，请检查设备可用空间和解锁状态。"
    case .mediaChanged: return "音频版本或文件已变化，请移除旧副本后重新下载。"
    case .offlineExpired: return "离线许可已过期或设备时间异常，请联网检查许可。"
    case .downloadDenied: return "站点或当前账号没有授权下载这本书。"
    case .missingTrack: return "这一集还没有下载。请选择已下载的单集，或联网后补充下载。"
    case .damagedAudio: return "文件校验失败，请联网修复下载。"
    case .progress: return "进度回执不匹配，已保留本机记录。请稍后重试。"
    case .retryLater(_, let seconds, let reason):
      let cause = reason == "feedback" ? "反馈和求书已达到 24 小时限额" : "站点繁忙"
      return "\(cause)，请在 \(Self.wait(seconds))后重试。"
    case .explanation(let text): return text
    case .server(let status, let code, let reason):
      switch code {
      case "DEVICE_CHANGED": return "本机设备登记已失效，可以重新登记后再登录。"
      case "CURRENT_PASSWORD_INCORRECT": return "当前密码不正确，请重新输入。"
      case "REGISTRATION_CLOSED": return "站点已关闭注册。"
      case "EMAIL_VERIFICATION_INVALID", "EMAIL_CODE_INVALID": return "邮箱验证码有误或已过期，请重新获取。"
      case "EMAIL_RESTRICTED": return "此邮箱不符合站点要求，请换一个邮箱。"
      case "EMAIL_VERIFICATION_DISABLED": return "站点已关闭注册邮箱验证，请重新连接站点。"
      case "HAN_CHARACTERS_NOT_ALLOWED": return "用户名和密码不能包含汉字。"
      case "EMAIL_CODE_REQUIRED": return "请输入六位邮箱验证码。"
      case "REGISTRATION_EMAIL_FAILED": return "验证码发送失败，请核对邮箱或联系站点管理员。"
      case "INVALID_REGISTRATION": return "用户名和密码至少各 6 个字符。"
      case "INVITE_REQUIRED": return "请填写邀请码。"
      case "INVITE_INVALID": return "邀请码有误，请核对后重试。"
      case "INVITE_DESIGNATED": return "这个邀请码仅供指定用户名使用。"
      case "INVITE_REVOKED": return "这个邀请码已被撤回，请联系管理员获取新码。"
      case "INVITE_USED": return "邀请码已使用。如果已注册，请直接登录。"
      case "USERNAME_TAKEN", "USERNAME_EXISTS": return "用户名已被使用，请选择其他名称。"
      case "EMAIL_IN_USE": return "邮箱已被使用。"
      case "INVALID_AVATAR": return "请重新选择图片并裁剪为正方形头像。"
      case "GEETEST_REQUIRED": return "请先完成人机验证。"
      case "GEETEST_CHANGED", "GEETEST_FAILED": return "验证已失效，请重新验证。"
      case "GEETEST_UNAVAILABLE": return "验证服务暂时不可用，请稍后重试。"
      case "TELEGRAM_BINDING_REQUIRED": return "请填写机器人私聊提供的 Telegram 绑定码。"
      case "TELEGRAM_ALREADY_BOUND": return "此账号已绑定，请重新登录。"
      case "TELEGRAM_CHANGED": return "站点的 Telegram 设置已变化，请刷新后再确认。"
      case "TELEGRAM_PROOF_INVALID": return "绑定码无效或已过期，请重新获取。"
      case "TELEGRAM_COMMUNITY_REQUIRED": return "请在 Telegram 机器人中加入指定社群，点「我已加入，重新检查」后重试。"
      case "QUOTA_EXCEEDED" where reason == "devices":
        return "设备名额已满。请在网页登录页替换已退出的设备，或在其他已登录设备撤销旧设备。"
      case "QUOTA_EXCEEDED" where reason == "active_playback":
        return "播放名额已满。请先停止其他设备的播放，或在播放器的「更多」中选择「停止并释放名额」。"
      case "QUOTA_EXCEEDED" where reason == "active_downloads":
        return "下载名额已满。请检查本机和其他设备正在进行的下载，等已有任务结束后再试。"
      case "QUOTA_EXCEEDED" where reason == "feedback": return "反馈和求书已达到 24 小时限额，请稍后再试。"
      case "QUOTA_EXCEEDED": return "站点使用名额已满，请稍后重试。"
      case "SITE_MAINTENANCE": return "站点正在维护，请稍后再来。"
      case "MEMBERSHIP_EXPIRED": return "账号已到期。在资料保留期内，可从登录页选择「账号续期」。"
      case "RENEWAL_CODE_FORMAT": return "请输入 R- 开头、含 12 位字母或数字的完整续期码。"
      case "RENEWAL_CODE_INVALID": return "续期码已失效、用完或不适用于此账号，请核对后重试。"
      case "RENEWAL_PREVIEW_CHANGED": return "预览已过期或会员期限有变，请重新预览后确认。"
      case "RENEWAL_USER_LIMIT": return "此账号已达到这批续期码的使用上限。"
      case "MEMBERSHIP_PERMANENT": return "当前账号长期有效，无需续期。"
      case "POINTS_DISABLED": return "站点暂未开放积分服务。"
      case "INSUFFICIENT_POINTS": return "积分余额不足。"
      case "POINTS_PRICE_CHANGED": return "续期所需积分已上涨，请刷新价格后重新确认。"
      case "REWARD_DAY_CHANGED": return "已跨日，请刷新今日任务。"
      case "REWARD_UNAVAILABLE": return "该任务已暂停。"
      case "POINTS_BALANCE_LIMIT": return "当前积分已达到站点上限。"
      case "DOWNLOAD_NOT_READY": return "整本下载尚未就绪。可以去书库网页查看已就绪的单集，或联系管理员。"
      case "DIRECT_UNSUPPORTED": return "此书无法整本直放，请在播放设置中选择自动模式。"
      case "MEDIA_VERSION_CHANGED": return "音频版本已更新，请刷新书目后重新选集。"
      case "RESUME_POSITION_REQUIRED": return "无法自动续播，请在目录中选择起始章节。"
      case "APP_PLAYBACK_REQUIRED", "MEDIA_CHANNEL_RESTRICTED": return "此站点未开放同源播放，需要管理员配置专用播放入口。"
      case "MEDIA_UNAVAILABLE", "MEDIA_GONE": return "音频暂时不可用，请刷新书目后重试。"
      case "PLAYBACK_TARGET_CHANGED": return "播放位置已变化，请重新选择章节。"
      case "SESSION_CLOSED", "SESSION_SUSPENDED": return "播放会话已过期，请重新播放。"
      case "PLAYBACK_PREPARATION_FAILED": return "音频准备失败，请稍后重试。"
      case "REVISION_MISMATCH", "CONFLICT_RESOLVED": return "其他设备已修改此记录，请刷新后再确认。"
      case "SYNC_RECEIPT_EXPIRED", "SYNC_WINDOW_EXPIRED": return "同步期限已过，本机记录已保留。"
      case "REQUEST_LIMIT": return "已有三张求书单待处理，请在其中一张处理后再提交。"
      case "REQUEST_DUPLICATE": return "相同的求书单已提交，可在“我的反馈”查看。"
      case "RATE_LIMITED": return "操作过于频繁，请稍后重试。"
      default:
        switch status {
        case 401: return "账号或密码不正确，请重试。"
        case 403: return "当前账号没有访问权限。"
        case 404: return "找不到这项内容，可能已被移除。"
        case 409: return "记录已变化，请刷新后重试。"
        case 429: return "请求过于频繁，请稍后再试。"
        case 500...599: return "站点暂时不可用，请稍后重试。"
        default: return "站点未接受请求，请核对后重试。"
        }
      }
    }
  }

  private static func wait(_ seconds: Int) -> String {
    if seconds < 60 { return "\(seconds) 秒" }
    let minutes = seconds / 60 + (seconds.isMultiple(of: 60) ? 0 : 1)
    if minutes < 60 { return "\(minutes) 分钟" }
    let remainder = minutes % 60
    return "\(minutes / 60) 小时" + (remainder == 0 ? "" : " \(remainder) 分钟")
  }

  static func message(_ error: Error) -> String {
    (error as? Self)?.errorDescription ?? "操作未完成，请重试。"
  }
}
