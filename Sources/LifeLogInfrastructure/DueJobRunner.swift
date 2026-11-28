import Foundation
import LifeLogDomain
import LifeLogUseCases

/// 期限が来た処理ジョブを再開する役。
///
/// 起動時・前面への復帰時・BGProcessingTask などから呼ぶ想定（呼ぶ場所はアプリ側で決める）。
/// 区間の入力（音声・フレーム・保存済みの文字起こし）は、保存先から loadInput で読み直す。
/// 入力が見つからない区間のジョブは inputMissing で終端失敗にする。
public struct DueJobRunner: Sendable {
  private let pipeline: ProcessingPipeline
  private let loadInput: @Sendable (_ segmentID: UUID) async throws -> SegmentProcessingInput?
  private let now: @Sendable () -> Date

  public init(
    pipeline: ProcessingPipeline,
    loadInput: @escaping @Sendable (_ segmentID: UUID) async throws -> SegmentProcessingInput?,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.pipeline = pipeline
    self.loadInput = loadInput
    self.now = now
  }

  /// jobs のうち期限が来たものを順に再開し、それぞれの結果を返す。
  /// 途中でタスクがキャンセルされたら、残りは再開せずに返す（次の機会に拾う）。
  public func runDueJobs(_ jobs: [ProcessingJob]) async -> [ProcessingPipeline.Outcome] {
    var outcomes: [ProcessingPipeline.Outcome] = []
    for job in DueJobPlanner.dueJobs(jobs, now: now()) {
      if Task.isCancelled { break }
      let input: SegmentProcessingInput
      do {
        // 読み込みの一時的な失敗は、このジョブを今回は見送る（状態は変えない）。
        guard let loaded = try await loadInput(job.segmentID) else {
          outcomes.append(
            await pipeline.resume(job: job, input: SegmentProcessingInput()))
          continue
        }
        input = loaded
      } catch {
        continue
      }
      outcomes.append(await pipeline.resume(job: job, input: input))
    }
    return outcomes
  }
}
