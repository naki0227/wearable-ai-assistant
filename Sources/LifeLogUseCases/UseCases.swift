/// LifeLogUseCases: 記録の状態遷移、区間分割、再試行、共有ゲート、起動時復旧。
/// 副作用（SDK・ファイル・通信）は protocol 境界の向こう側に置き、
/// ここでは純粋な判断と状態変更だけを扱う（計画書 第5節）。
/// 永続化の実装は LifeLogInfrastructure、AI 処理と Drive 同期は後続 PR で追加する。
public enum LifeLogUseCases {
  /// PR 02 でユースケース群を実体化した時点の版数。
  public static let version = 2
}
