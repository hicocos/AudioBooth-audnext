import Foundation

struct AvatarUpload: Sendable {
  let jpeg: Data
  let permit: String?

  init(jpeg: Data, permit: String?) throws {
    guard (4...131_072).contains(jpeg.count), jpeg.starts(with: [0xff, 0xd8]),
      jpeg.suffix(2).elementsEqual([0xff, 0xd9])
    else { throw ReaderError.explanation("需要小于 128 KB 的 JPEG 头像。") }
    if let permit, !Credentials.valid(permit) { throw ReaderError.invalidResponse }
    self.jpeg = jpeg
    self.permit = permit
  }
}

extension ReaderAPI {
  func avatar(_ id: ReaderID) async throws -> Data {
    let jpeg = try await data(Request(.get, "me/avatar/\(id)"))
    guard jpeg.count <= 131_072 && jpeg.starts(with: [0xff, 0xd8]) else { throw ReaderError.invalidResponse }
    return jpeg
  }

  /// The challenge proof and image never share a request. The single-use
  /// grant is scoped to a session and is never written to disk.
  func saveAvatar(jpeg: Data, proof: VerificationProof?) async throws -> ReaderID {
    struct Authorization: Encodable { let geetest: VerificationProof? }
    struct Permit: Decodable { let uploadToken: String? }
    struct Receipt: Decodable { let avatarId: ReaderID }
    try proof?.validate()
    _ = try AvatarUpload(jpeg: jpeg, permit: nil)
    let payload = try Wire.encode(Authorization(geetest: proof))
    let permit: Permit = try await send(Request(.post, "me/avatar/authorize", body: payload))
    try Task.checkCancellation()
    let image = try AvatarUpload(jpeg: jpeg, permit: permit.uploadToken)
    let result: Receipt = try await send(Request(.put, "me/avatar", avatar: image))
    guard !result.avatarId.isEmpty else { throw ReaderError.invalidResponse }
    return result.avatarId
  }

  func removeAvatar() async throws {
    try await perform(Request(.delete, "me/avatar", status: 204))
  }
}
