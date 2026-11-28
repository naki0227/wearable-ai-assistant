import BackgroundTasks
import Foundation
import LifeLogDomain
import LifeLogInfrastructure

/// アプリ側の処理配線（PR #21 の残件）。
///
/// - ジョブは onJobUpdate のたびに FileProcessingJobStore へ永続化する。
///   processSegment は長い再試行を retryScheduled で返すため、保存しないと
///   ジョブが消える。
/// - 起動時・前面復帰時・BGProcessingTask から DueJobRunner.runDueJobs を呼び、
///   期限が来たジョブを SegmentInputLoader で読み直して再開する。
/// - BGProcessingTask の実行には Info.plist の
///   BGTaskSchedulerPermittedIdentifiers と UIBackgroundModes(processing) が
///   必要で、署名設定と合わせて有効化する（docs/hardware-validation.md 参照）。
@MainActor
final class AppProcessingService: ObservableObject {
  static let backgroundTaskIdentifier = "com.enludus.wearablelifelog.processing"

  // ストアと実行ガードはプロセス内で共有する。BG ハンドラが別インスタンスを
  // 作っても、同じストア（同じ NSLock）とガードを共有しないと、saveJob の
  // 読み→更新→書きが交錯して相手の更新を消してしまう（lost update）。
  private static let sharedRootDirectory: URL = FileManager.default.urls(
    for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("LifeLog", isDirectory: true)
  private static let sharedSessionStore = FileSessionStore(
    directory: sharedRootDirectory.appendingPathComponent("index", isDirectory: true))
  private static let sharedJobStore = FileProcessingJobStore(
    directory: sharedRootDirectory.appendingPathComponent("jobs", isDirectory: true))
  private static var isRunningDueJobs = false

  private var jobStore: FileProcessingJobStore { Self.sharedJobStore }
  private var sessionStore: FileSessionStore { Self.sharedSessionStore }
  private var rootDirectory: URL { Self.sharedRootDirectory }

  private func makePipeline() -> ProcessingPipeline {
    let store = jobStore
    return ProcessingPipeline(
      transcriber: SpeechTranscriberAdapter(),
      onJobUpdate: { job in
        try? store.saveJob(job)
      })
  }

  private func makeLoader() -> SegmentInputLoader {
    SegmentInputLoader(
      sessionStore: sessionStore, jobStore: jobStore, rootDirectory: rootDirectory)
  }

  /// 記録が確定したセッションの全区間を処理し、文字起こしを保存する。
  func processSession(sessionID: UUID) async {
    guard
      let record = try? sessionStore.loadAll().first(where: { $0.session.id == sessionID })
    else { return }
    let pipeline = makePipeline()
    let loader = makeLoader()
    for segment in record.segments {
      guard let input = try? loader.loadInput(segmentID: segment.id) else { continue }
      let outcome = await pipeline.processSegment(
        segmentID: segment.id,
        audioData: input.audioData,
        frameDataList: input.frameDataList,
        baseOffsetMs: input.baseOffsetMs)
      if let transcript = outcome.transcript {
        try? jobStore.saveTranscript(transcript)
      }
    }
  }

  /// 期限が来たジョブを再開する。起動時・前面復帰時・BG タスクから呼ぶ。
  func runDueJobs() async {
    guard !Self.isRunningDueJobs else { return }
    Self.isRunningDueJobs = true
    defer { Self.isRunningDueJobs = false }
    guard let jobs = try? jobStore.loadJobs() else { return }
    let loader = makeLoader()
    let runner = DueJobRunner(
      pipeline: makePipeline(),
      loadInput: { segmentID in try loader.loadInput(segmentID: segmentID) })
    let outcomes = await runner.runDueJobs(jobs)
    for outcome in outcomes {
      if let transcript = outcome.transcript {
        try? jobStore.saveTranscript(transcript)
      }
    }
  }

  // MARK: - BGProcessingTask

  /// App 起動の早い段階（App.init）で呼ぶ。plist 未設定の環境では登録が
  /// false を返すだけで、アプリは落とさない。
  static func registerBackgroundTask() {
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: backgroundTaskIdentifier, using: nil
    ) { task in
      guard let processingTask = task as? BGProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      // setTaskCompleted は1回だけ呼べるため、完了側と期限切れ側で先着にする。
      let completion = BGCompletionClaim()
      let work = Task { @MainActor in
        let service = AppProcessingService()
        await service.runDueJobs()
        if completion.claim() {
          processingTask.setTaskCompleted(success: !Task.isCancelled)
        }
      }
      processingTask.expirationHandler = {
        work.cancel()
        if completion.claim() {
          processingTask.setTaskCompleted(success: false)
        }
      }
      scheduleBackgroundTask()
    }
  }

  static func scheduleBackgroundTask() {
    let request = BGProcessingTaskRequest(identifier: backgroundTaskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }
}

/// BGTask の setTaskCompleted を二重に呼ばないための先着フラグ。
private final class BGCompletionClaim: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }
}
