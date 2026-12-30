import Foundation
import Testing

@testable import AudnextCore

private func quota(_ reason: String, body: Int, header: Int? = nil) throws -> ReaderError {
  let data = Data(
    """
    {"code":"QUOTA_EXCEEDED","message":"PRIVATE","details":{"reason":"\(reason)","retry_after_seconds":\(body)}}
    """.utf8
  )
  do { _ = try Response(429, data: data, retryAfter: header).check(201) } catch let failure as ReaderError {
    return failure
  }
  Issue.record("An error was expected")
  return .invalidResponse
}

@Test func feedbackAndRequestUseTheReportedWaitWithoutUntrustedText() throws {
  for (seconds, text) in [
    (1, "1 秒"), (59, "59 秒"), (60, "1 分钟"), (61, "2 分钟"), (3_600, "1 小时"),
    (3_601, "1 小时 1 分钟"), (86_400, "24 小时"),
  ] {
    let error = try quota("feedback", body: seconds)
    let display = ReaderError.message(error)
    #expect(display.contains("反馈") && display.contains("求书") && display.contains(text))
    #expect(!display.contains("PRIVATE") && error.code == "QUOTA_EXCEEDED")
  }
  #expect(ReaderError.message(try quota("feedback", body: 61, header: 2)).contains("2 秒"))
  #expect(ReaderError.message(try quota("feedback", body: 61, header: 0)).contains("2 分钟"))
  #expect(!ReaderError.message(try quota("feedback", body: -1)).contains("-1"))
  #expect(!ReaderError.message(try quota("feedback", body: 86_401)).contains("86401"))
}

@Test func quotaAdviceIsSpecificToTheBlockedOperation() throws {
  for (reason, label) in [("devices", "设备名额"), ("active_playback", "播放名额"), ("active_downloads", "下载名额")] {
    let error = try quota(reason, body: 1, header: 1)
    #expect(ReaderError.message(error).contains(label))
    #expect(!ReaderError.message(error).contains("1 秒") && error.retryDelay == nil)
  }
  #expect(ReaderError.message(ReaderError.server(409, "DOWNLOAD_NOT_READY")).contains("单集"))
  let throttled = Response(503, data: Data(#"{"code":"BUSY","details":{"retry_after_seconds":23}}"#.utf8))
  #expect(throws: ReaderError.retryLater(code: "BUSY", seconds: 23)) { try throttled.check(200) }
}
