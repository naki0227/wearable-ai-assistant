import Foundation
import LifeLogDomain
import LifeLogUseCases

/// 記録の実行を束ねる協調役。状態遷移（UseCases）、入力（CaptureAdapter）、
/// 区間ファイル（SegmentWriting）、永続化（SessionStoring）を接続する。
///
/// 実行文脈: 内部状態は専用の直列キューでのみ触る。アダプタのデータ/イベントは
/// 別スレッド（音声タップ等）から届くため、ハンドラはキューへ投入するだけにし、
/// 公開 API はキューの同期実行で直列化する（レビュー指摘への対応）。
/// 時刻は単調時計（経過秒）を注入し、テストでは偽時計で境界を再現する。
public final class RecordingCoordinator {
  private let store: SessionStoring
  private let adapter: CaptureAdapter
  private let writer: SegmentWriting
  private let policy: PermissionPolicy
  private let monotonicNow: () -> TimeInterval
  private let wallNow: () -> Date
  private let queue = DispatchQueue(label: "jp.enludus.lifelog.coordinator")

  public private(set) var session: RecordingSession?
  public private(set) var finalizedSegments: [FinalizedSegment] = []
  /// 書き込み失敗など、記録を失敗扱いにした最後のエラー。
  public private(set) var lastWriteError: Error?
  /// 状態が変わるたびに呼ばれる（UI の追随用）。キューの文脈で呼ばれるため、
  /// UI 側はメインスレッドへ移して使うこと。
  public var onStateChange: ((SessionState) -> Void)?

  private var rotator = SegmentRotator()
  private var startMonotonic: TimeInterval = 0
  private var bytesInCurrentSegment: Int64 = 0
  private var isStopping = false
  private var isTerminating = false

  public init(
    store: SessionStoring,
    adapter: CaptureAdapter,
    writer: SegmentWriting,
    policy: PermissionPolicy = .default,
    monotonicNow: @escaping () -> TimeInterval,
    wallNow: @escaping () -> Date = Date.init
  ) {
    self.store = store
    self.adapter = adapter
    self.writer = writer
    self.policy = policy
    self.monotonicNow = monotonicNow
    self.wallNow = wallNow

    adapter.addEventHandler { [weak self] event in
      guard let self else { return }
      self.queue.async {
        if case .disconnected(let reason) = event,
          !self.isStopping,
          !self.isTerminating,
          self.session?.state == .recording
        {
          self.handleInterruption(reason: reason)
        }
      }
    }
  }

  private var elapsedMs: Int64 {
    Int64(max(0, monotonicNow() - startMonotonic) * 1000)
  }

  /// キューに溜まった非同期処理（データ・イベント）を処理し終えるまで待つ。
  /// テストと UI の同期用。キューの中からは呼ばないこと。
  public func flushPendingWork() {
    queue.sync {}
  }

  // MARK: - Start

  public func start(
    sessionID: UUID = UUID(),
    mode: RecordingMode,
    source: CaptureSource
  ) throws {
    try queue.sync {
      try startOnQueue(sessionID: sessionID, mode: mode, source: source)
    }
  }

  private func startOnQueue(sessionID: UUID, mode: RecordingMode, source: CaptureSource) throws {
    guard session == nil else {
      throw LifeLogError.invalidTransition(from: session?.state ?? .idle, to: .starting)
    }
    guard writer.sessionID == sessionID else {
      throw LifeLogError.sessionIDMismatch
    }
    try SessionStateMachine.validateStart(mode: mode, policy: policy)
    var current = RecordingSession(
      id: sessionID,
      startedAtUTC: wallNow(),
      mode: mode,
      captureSource: source,
      state: .idle,
      policyVersion: 1
    )
    current = try SessionStateMachine.transition(current, to: .starting, at: wallNow())
    session = current
    onStateChange?(current.state)
    try store.save(SessionRecord(session: current, segments: []))

    // データハンドラはアダプタ開始前に登録する（開始直後の取りこぼし防止）。
    // ハンドラ側は状態が .starting / .recording の間だけ受け付ける。
    startMonotonic = monotonicNow()
    rotator = SegmentRotator()
    finalizedSegments = []
    bytesInCurrentSegment = 0
    lastWriteError = nil
    isTerminating = false
    adapter.setDataHandler { [weak self] data in
      guard let self else { return }
      self.queue.async { self.handleData(data) }
    }

    do {
      try writer.openSegment(sequence: 0, startOffsetMs: 0)
      try adapter.connect()
      try adapter.startStreaming()
    } catch {
      // 開始の後半で失敗したら、開始したものを全部巻き戻す。
      adapter.setDataHandler(nil)
      adapter.disconnect()
      writer.abandonSegment()
      current =
        (try? SessionStateMachine.transition(current, to: .failed, at: wallNow())) ?? current
      session = current
      onStateChange?(current.state)
      try? store.save(SessionRecord(session: current, segments: []))
      throw error
    }
    current = try SessionStateMachine.transition(current, to: .recording, at: wallNow())
    session = current
    onStateChange?(current.state)
    try? store.save(SessionRecord(session: current, segments: []))
  }

  // MARK: - Data / interruption (on queue)

  private func handleData(_ data: Data) {
    guard let state = session?.state, state == .recording || state == .starting else { return }
    do {
      // 複数境界を一度に跨いだ場合は境界ごとに閉じる。データが無い区間は
      // 欠落として gapReason を付け、区間番号の連続性を保つ。
      let target = rotator.sequence(atElapsedMs: elapsedMs)
      while rotator.currentSequence < target {
        let boundary = rotator.currentStartOffsetMs + rotator.segmentDurationMs
        if var finished = try writer.closeSegment(endOffsetMs: boundary) {
          if bytesInCurrentSegment == 0 {
            finished.segment.gapReason = "noDataReceived"
          }
          finalizedSegments.append(finished)
        }
        rotator.advance(toElapsedMs: boundary)
        try writer.openSegment(
          sequence: rotator.currentSequence, startOffsetMs: boundary)
        bytesInCurrentSegment = 0
      }
      try writer.append(data)
      bytesInCurrentSegment += Int64(data.count)
    } catch {
      handleWriteFailure(error)
    }
  }

  private func handleWriteFailure(_ error: Error) {
    lastWriteError = error
    guard var current = session,
      current.state == .recording || current.state == .starting
    else { return }
    isTerminating = true
    adapter.setDataHandler(nil)
    adapter.stopStreaming()
    adapter.disconnect()
    writer.abandonSegment()
    current =
      (try? SessionStateMachine.transition(current, to: .failed, at: wallNow())) ?? current
    session = current
    onStateChange?(current.state)
    try? store.save(SessionRecord(session: current, segments: finalizedSegments.map(\.segment)))
  }

  private func handleInterruption(reason: String) {
    guard var current = session, current.state == .recording else { return }
    isTerminating = true
    adapter.setDataHandler(nil)
    if var finished = try? writer.closeSegment(endOffsetMs: elapsedMs) {
      finished.segment.gapReason = reason
      finished.segment.status = .interrupted
      finalizedSegments.append(finished)
    }
    current =
      (try? SessionStateMachine.transition(current, to: .interrupted, at: wallNow())) ?? current
    session = current
    onStateChange?(current.state)
    try? store.save(
      SessionRecord(session: current, segments: finalizedSegments.map(\.segment))
    )
  }

  // MARK: - Stop / manifest

  @discardableResult
  public func stop() throws -> SessionManifest {
    try queue.sync {
      try stopOnQueue()
    }
  }

  private func stopOnQueue() throws -> SessionManifest {
    guard var current = session else {
      throw LifeLogError.invalidTransition(from: .idle, to: .stopping)
    }
    current = try SessionStateMachine.transition(current, to: .stopping, at: wallNow())
    session = current
    onStateChange?(current.state)
    isStopping = true
    defer { isStopping = false }
    adapter.stopStreaming()
    adapter.disconnect()
    adapter.setDataHandler(nil)
    do {
      if let finished = try writer.closeSegment(endOffsetMs: elapsedMs) {
        finalizedSegments.append(finished)
      }
    } catch {
      // クローズ失敗で .stopping に固まらないよう、.failed へ倒して保存する。
      writer.abandonSegment()
      current =
        (try? SessionStateMachine.transition(current, to: .failed, at: wallNow())) ?? current
      session = current
      onStateChange?(current.state)
      try? store.save(
        SessionRecord(session: current, segments: finalizedSegments.map(\.segment)))
      throw error
    }
    current = try SessionStateMachine.transition(current, to: .finalized, at: wallNow())
    session = current
    onStateChange?(current.state)
    try store.save(SessionRecord(session: current, segments: finalizedSegments.map(\.segment)))
    return makeManifest(session: current)
  }

  /// 現在のセッションの manifest を返す（中断・失敗後の確認用）。未開始なら nil。
  public func currentManifest() -> SessionManifest? {
    queue.sync {
      session.map { makeManifest(session: $0) }
    }
  }

  private func makeManifest(session: RecordingSession) -> SessionManifest {
    SessionManifest(
      sessionID: session.id,
      captureSource: session.captureSource,
      mode: session.mode,
      startedAtUTC: session.startedAtUTC,
      endedAtUTC: session.endedAtUTC,
      timeZoneIdentifier: "Asia/Tokyo",
      segments: finalizedSegments.map { finalized in
        ManifestSegment(
          sequence: finalized.segment.sequence,
          startOffsetMs: finalized.segment.startOffsetMs,
          durationMs: finalized.segment.durationMs,
          gapReason: finalized.segment.gapReason,
          artifacts: [
            ManifestArtifact(
              kind: finalized.artifact.kind,
              relativePath: finalized.artifact.relativePath,
              sha256: finalized.artifact.sha256,
              sizeBytes: finalized.artifact.sizeBytes,
              mimeType: finalized.artifact.mimeType
            )
          ]
        )
      },
      sharingApproved: false
    )
  }
}
