/// 再試行ポリシー。指数バックオフ + jitter（計画書 第7節）。
/// jitter は係数を注入可能にし、テストでは決定的に検証する。
public struct RetryPolicy: Equatable, Sendable {
  public let maxAttempts: Int
  public let baseDelaySeconds: Double
  public let maxDelaySeconds: Double

  public init(
    maxAttempts: Int = 5,
    baseDelaySeconds: Double = 2,
    maxDelaySeconds: Double = 300
  ) {
    self.maxAttempts = maxAttempts
    self.baseDelaySeconds = baseDelaySeconds
    self.maxDelaySeconds = maxDelaySeconds
  }

  /// 試行回数（1 始まり）に対する遅延秒。jitter を掛けた後も cap を超えない。
  /// jitterFactor は 0〜1.5 に丸めてから使う（負数や過大な係数で壊れないように）。
  public func delaySeconds(forAttempt attempt: Int, jitterFactor: Double = 1.0) -> Double {
    let jitter = min(max(jitterFactor, 0), 1.5)
    guard attempt >= 1 else { return min(baseDelaySeconds * jitter, maxDelaySeconds) }
    var delay = baseDelaySeconds
    for _ in 1..<attempt {
      delay *= 2
      if delay >= maxDelaySeconds { break }
    }
    return min(min(delay, maxDelaySeconds) * jitter, maxDelaySeconds)
  }

  /// これ以上再試行できるか（attempts は完了した試行回数）。
  public func canRetry(completedAttempts: Int) -> Bool {
    completedAttempts < maxAttempts
  }

  /// HTTP ステータスが再試行対象か。429 と 5xx のみ再試行し、
  /// 401 は認証更新、403 は権限再確認として再試行しない（呼び出し側で分岐する）。
  public static func isRetryable(httpStatusCode: Int) -> Bool {
    httpStatusCode == 429 || (500...599).contains(httpStatusCode)
  }
}
