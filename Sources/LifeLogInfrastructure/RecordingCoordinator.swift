import Foundation
import LifeLogDomain
import LifeLogUseCases

/// 記録の実行を束ねる協調役。状態遷移（UseCases）、入力（CaptureAdapter）、
/// 区間ファイル（SegmentWriting）、永続化（SessionStoring）を接続する。
/// 時刻は単調時計（経過秒）を注入し、テストでは偽時計で境界を再現する。
public final class RecordingCoordinator {
  private let store: SessionStoring
  private let adapter: CaptureAdapter
  private let writer: SegmentWriting
  private let policy: PermissionPolicy
  private let monotonicNow: () -> TimeInterval
  private let wallNow: () -> Date

  public private(set) var session: RecordingSession?
  public private(set) var finalizedSegments: [FinalizedSegment] = []
  /// データハンドラ内では throw できないため、書き込み失敗はここに保持する。
  public private(set) var lastWriteError: Error?

  private var rotator = SegmentRotator()
  private var startMonotonic: TimeInterval = 0
  private var isStopping = false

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
      if case .disconnected(let reason) = event,
        !self.isStopping,
        self.session?.state == .recording
      {
        self.handleInterruption(reason: reason)
      }
    }
  }

  private var elapsedMs: Int64 {
    Int64(max(0, monotonicNow() - startMonotonic) * 1000)
  }

  public func start(
    sessionID: UUID = UUID(),
    mode: RecordingMode,
    source: CaptureSource
  ) throws {
    guard session == nil else {
      throw LifeLogError.invalidTransition(from: session?.state ?? .idle, to: .starting)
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
    do {
      try adapter.connect()
      try adapter.startStreaming()
    } catch {
      current = (try? SessionStateMachine.transition(current, to: .failed, at: wallNow())) ?? current
      session = current
      try? store.save(SessionRecord(session: current, segments: []))
      throw error
    }
    current = try SessionStateMachine.transition(current, to: .recording, at: wallNow())
    session = current
    startMonotonic = monotonicNow()
    rotator = SegmentRotator()
    finalizedSegments = []
    lastWriteError = nil
    try writer.openSegment(sequence: 0, startOffsetMs: 0)
    adapter.setDataHandler { [weak self] data in
      self?.handleData(data)
    }
    try store.save(SessionRecord(session: current, segments: []))
  }

  private func handleData(_ data: Data) {
    guard session?.state == .recording else { return }
    do {
      if rotator.advance(toElapsedMs: elapsedMs) {
        let boundary = rotator.currentStartOffsetMs
        if let finished = try writer.closeSegment(endOffsetMs: boundary) {
          finalizedSegments.append(finished)
        }
        try writer.openSegment(sequence: rotator.currentSequence, startOffsetMs: boundary)
      }
      try writer.append(data)
    } catch {
      lastWriteError = error
    }
  }

  private func handleInterruption(reason: String) {
    guard var current = session, current.state == .recording else { return }
    adapter.setDataHandler(nil)
    if var finished = try? writer.closeSegment(endOffsetMs: elapsedMs) {
      finished.segment.gapReason = reason
      finished.segment.status = .interrupted
      finalizedSegments.append(finished)
    }
    current =
      (try? SessionStateMachine.transition(current, to: .interrupted, at: wallNow())) ?? current
    session = current
    try? store.save(
      SessionRecord(session: current, segments: finalizedSegments.map(\.segment))
    )
  }

  @discardableResult
  public func stop() throws -> SessionManifest {
    guard var current = session else {
      throw LifeLogError.invalidTransition(from: .idle, to: .stopping)
    }
    current = try SessionStateMachine.transition(current, to: .stopping, at: wallNow())
    session = current
    isStopping = true
    adapter.stopStreaming()
    adapter.disconnect()
    adapter.setDataHandler(nil)
    if let finished = try writer.closeSegment(endOffsetMs: elapsedMs) {
      finalizedSegments.append(finished)
    }
    current = try SessionStateMachine.transition(current, to: .finalized, at: wallNow())
    session = current
    isStopping = false
    try store.save(SessionRecord(session: current, segments: finalizedSegments.map(\.segment)))
    return makeManifest(session: current)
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
