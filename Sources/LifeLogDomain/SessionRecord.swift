/// 永続化の単位。セッションとその区間をまとめて保存・復旧する。
public struct SessionRecord: Codable, Equatable, Sendable {
  public var session: RecordingSession
  public var segments: [Segment]

  public init(session: RecordingSession, segments: [Segment]) {
    self.session = session
    self.segments = segments
  }
}
