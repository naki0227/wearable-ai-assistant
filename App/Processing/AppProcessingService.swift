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

  private let jobStore: FileProcessingJobStore
  private let sessionStore: FileSessionStore
  private let rootDirectory: URL
  private var isRunningDueJobs = false

  init() {
    let documents = FileManager.default.urls(
      for: .documentDirectory, in: .userDomainMask)[0]
    rootDirectory = documents.appendingPathComponent("LifeLog", isDirectory: true)
    sessionStore = FileSessionStore(
      directory: rootDirectory.appendingPathComponent("index", isDirectory: true))
    jobStore = FileProcessingJobStore(
      directory: rootDirectory.appendingPathComponent("jobs", isDirectory: true))
  }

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
    guard !isRunningDueJobs else { return }
    isRunningDueJobs = true
    defer { isRunningDueJobs = false }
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
      let work = Task { @MainActor in
        let service = AppProcessingService()
        await service.runDueJobs()
        processingTask.setTaskCompleted(success: true)
      }
      processingTask.expirationHandler = { work.cancel() }
      scheduleBackgroundTask()
    }
  }

  static func scheduleBackgroundTask() {
    let request = BGProcessingTaskRequest(identifier: backgroundTaskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }
}
