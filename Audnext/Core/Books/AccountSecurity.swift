import Foundation

struct SecurityEvent: Decodable, Identifiable, Sendable {
  let eventId: Int64
  let action: String
  let occurredAt: Date
  var id: Int64 { eventId }

  var label: String {
    switch action {
    case "renewal_code_redeemed": "兑换续期码"
    case "signed_in": "登录成功"
    case "signed_out": "退出登录"
    case "password_changed": "修改密码"
    case "device_revoked": "撤销设备"
    case "other_devices_revoked": "退出其他设备"
    case "password_reset_issued": "签发恢复码"
    case "account_joined", "account_created": "创建账号"
    case "email_verified": "验证邮箱"
    case "email_removed": "移除邮箱"
    case "email_challenge": "申请邮箱验证"
    case "membership_renewed_with_points": "使用积分续期"
    case "membership_reward_claimed": "领取积分奖励"
    case "membership_extended_by_administrator": "管理员延长会员期限"
    case "membership_points_adjusted": "管理员调整积分"
    case "telegram_bound": "绑定 Telegram"
    case "telegram_unbound": "解除 Telegram 绑定"
    case "administrator_revoked_devices": "管理员撤销设备"
    case "download_group_changed": "下载权限分组变更"
    case "library_grant_changed": "书库权限更新"
    default: "其他账号操作"
    }
  }
}

struct PasswordChange: Encodable, Sendable {
  private let currentPassword: String
  private let newPassword: String

  init(current: String, new: String, confirmation: String) throws {
    guard (1...1024).contains(current.unicodeScalars.count), !current.contains("\0") else {
      throw ReaderError.explanation("请填写当前密码。")
    }
    guard (12...1024).contains(new.unicodeScalars.count), !new.contains("\0"),
      new.rangeOfCharacter(from: .newlines) == nil
    else {
      throw ReaderError.explanation("新密码应为 12 至 1024 个字符，不能包含换行。")
    }
    guard new.utf8.elementsEqual(confirmation.utf8) else {
      throw ReaderError.explanation("两次输入的新密码不一致。")
    }
    guard !new.utf8.elementsEqual(current.utf8) else {
      throw ReaderError.explanation("请使用与当前密码不同的新密码。")
    }
    currentPassword = current
    newPassword = new
  }
}

extension ReaderAPI {
  func securityEvents(before cursor: String?) async throws -> Page<SecurityEvent> {
    var before: Int64?
    if let cursor {
      guard let id = Int64(cursor), id > 0 else { throw ReaderError.invalidResponse }
      before = id
    }
    let query = before.map { ["before": String($0)] } ?? [:]
    let rows: [SecurityEvent] = try await get("me/security-events", query: query)
    guard rows.count <= 50 else { throw ReaderError.invalidResponse }
    var bound = before ?? 9_007_199_254_740_992
    for event in rows {
      guard event.id > 0, event.id < bound, !event.action.isEmpty else { throw ReaderError.invalidResponse }
      bound = event.id
    }
    return Page(items: rows, nextCursor: rows.count == 50 ? String(bound) : nil)
  }

  func logoutOtherDevices() async throws {
    try await perform(Request(.post, "me/logout-others", status: 204))
  }
}
