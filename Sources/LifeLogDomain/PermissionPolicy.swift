/// 許可ポリシー。撮影・録音・外部送信を分離し、外部送信の初期値は無効。
/// 計画書 第2節・第10節に基づく。
public struct PermissionPolicy: Codable, Equatable, Sendable {
  /// 写真・映像の撮影を許可するか
  public var captureAllowed: Bool
  /// 音声の録音を許可するか
  public var recordingAllowed: Bool
  /// Drive 等への外部送信を許可するか
  public var externalSendAllowed: Bool

  public init(
    captureAllowed: Bool = false,
    recordingAllowed: Bool = false,
    externalSendAllowed: Bool = false
  ) {
    self.captureAllowed = captureAllowed
    self.recordingAllowed = recordingAllowed
    self.externalSendAllowed = externalSendAllowed
  }

  /// 既定ポリシー。全て無効から始め、利用者が明示的に有効化する。
  public static let `default` = PermissionPolicy()

  /// 指定モードに必要な許可が揃っているか。
  public func allows(mode: RecordingMode) -> Bool {
    switch mode {
    case .continuousVideo:
      return captureAllowed && recordingAllowed
    case .intervalPhoto:
      return captureAllowed && recordingAllowed
    case .audioOnly:
      return recordingAllowed
    case .quickCapture:
      return captureAllowed || recordingAllowed
    case .phoneOnly:
      return captureAllowed && recordingAllowed
    }
  }
}
