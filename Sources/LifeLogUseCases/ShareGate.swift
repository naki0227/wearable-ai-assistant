import LifeLogDomain

/// 外部送信のゲート。ポリシーの外部送信許可と、セッション単位の共有承認の
/// 両方が揃わない限りアップロードできない（ADR-004）。
public enum ShareGate {
  public static func canUpload(
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) -> Bool {
    policy.externalSendAllowed && sharingApproved
  }

  public static func validateUpload(
    policy: PermissionPolicy,
    sharingApproved: Bool
  ) throws {
    guard canUpload(policy: policy, sharingApproved: sharingApproved) else {
      throw LifeLogError.uploadNotApproved
    }
  }
}
