import Foundation
import LifeLogDomain

/// 経過時間（単調時計ベース）から現在の区間番号を決める純粋ロジック。
/// 壁時計ではなく開始からの経過 ms で判定するため、時刻変更の影響を受けない。
public struct SegmentRotator: Equatable, Sendable {
  public let segmentDurationMs: Int64
  public private(set) var currentSequence: Int

  public init(
    segmentDurationMs: Int64 = SegmentPlanner.defaultSegmentDurationMs,
    currentSequence: Int = 0
  ) {
    self.segmentDurationMs = segmentDurationMs
    self.currentSequence = currentSequence
  }

  /// 指定した経過 ms が属する区間番号。
  public func sequence(atElapsedMs elapsedMs: Int64) -> Int {
    guard elapsedMs > 0 else { return 0 }
    return Int(elapsedMs / segmentDurationMs)
  }

  /// 経過 ms を受け取り、区間境界を越えたら currentSequence を進める。
  /// 戻り値は「今回の呼び出しで境界を越えたか」。
  @discardableResult
  public mutating func advance(toElapsedMs elapsedMs: Int64) -> Bool {
    let target = sequence(atElapsedMs: elapsedMs)
    guard target > currentSequence else { return false }
    currentSequence = target
    return true
  }

  /// 現在の区間の開始オフセット ms。
  public var currentStartOffsetMs: Int64 {
    Int64(currentSequence) * segmentDurationMs
  }
}
