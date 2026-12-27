import Foundation

/// Probe only the reader endpoints. Never reserve a playback slot, start a
/// download or send server details to another service for diagnostics.
enum ConnectionCheck: CaseIterable, Hashable, Sendable {
  case site, account, playback

  struct Result: Equatable, Sendable {
    enum State: Sendable { case ok, notice, issue }
    let state: State
    let detail: String
    init(_ state: State, _ detail: String) {
      self.state = state
      self.detail = detail
    }
  }

  func run(
    on server: Site,
    api: ReaderAPI,
    item: ReaderID?,
    library: ReaderID?,
    timeout: Duration = .seconds(10)
  ) async -> Result {
    guard server.origin == api.identity.origin, server.permitted else {
      return Result(.issue, server.permitted ? "站点与登录账号不匹配。" : "局域网连接已暂停。")
    }
    return await withTaskGroup(of: Result.self) { group in
      group.addTask {
        do {
          try Task.checkCancellation()
          switch self {
          case .site:
            let rules = try await server.rules()
            guard rules.webPlayback else { return Result(.notice, "站点可访问，尚未开放同源播放。") }
            return Result(.ok, rules.name + " · 站点响应正常")
          case .account:
            let account = try await api.account()
            return Result(.ok, account.username + " · 登录有效")
          case .playback:
            let id: ReaderID
            if let item {
              id = item
            } else {
              let page = try await api.books(CatalogFilter(library: library), limit: 1)
              guard let first = page.items.first else { return Result(.notice, "当前书库没有可供检查的音频。") }
              id = first.id
            }
            let book = try await api.book(id)
            guard book.canPlay else { return Result(.notice, "《\(book.title)》暂不可播放，请核对书库授权。") }
            return Result(.ok, "《\(book.title)》已获播放授权")
          }
        } catch {
          return Result(.issue, ReaderError.message(error))
        }
      }
      group.addTask {
        try? await Task.sleep(for: timeout)
        return Result(.issue, "连接超时，请检查当前网络能否访问站点。")
      }
      let first = await group.next()
      group.cancelAll()
      return first ?? Result(.issue, "检查已取消。")
    }
  }
}
