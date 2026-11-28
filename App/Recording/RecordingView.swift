// 記録画面（PR 03）。入力ソースとモードを選び、RecordingCoordinator で開始・停止する。
// 外部送信は常時無効（ポリシーの externalSendAllowed は false のまま）。

import AVFoundation
import LifeLogDomain
import LifeLogInfrastructure
import SwiftUI

@MainActor
final class RecordingViewModel: ObservableObject {
  @Published var source: CaptureSource = .mock
  @Published var mode: RecordingMode = .audioOnly
  @Published var isRecording = false
  @Published var statusText = "待機中"
  @Published var lastResult: String?

  private var coordinator: RecordingCoordinator?
  private var adapter: CaptureAdapter?
  private var mockTimer: Timer?
  private var lastSessionID: UUID?

  private var documentsDirectory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  private var usesIPhoneCamera: Bool {
    source == .iPhone && (mode == .continuousVideo || mode == .phoneOnly)
  }

  /// 開始ボタン用。iPhone ソースでは先に権限（カメラ/マイク）を要求する。
  func startTapped() {
    Task {
      if source == .iPhone {
        let granted: Bool
        if usesIPhoneCamera {
          switch AVCaptureDevice.authorizationStatus(for: .video) {
          case .authorized:
            granted = true
          case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .video)
          default:
            granted = false
          }
        } else {
          granted = await AVAudioApplication.requestRecordPermission()
        }
        guard granted else {
          statusText = "権限の許可が必要です（設定アプリで許可してください）"
          return
        }
      }
      start()
    }
  }

  /// 記録が確定したときにセッション ID を渡すフック（処理配線用）。
  var onSessionFinalized: ((UUID) -> Void)?

  func start() {
    let sessionID = UUID()
    lastSessionID = sessionID
    let newAdapter: CaptureAdapter
    if source == .iPhone {
      newAdapter =
        usesIPhoneCamera ? PhoneCameraCaptureAdapter() : PhoneAudioCaptureAdapter()
    } else {
      newAdapter = FakeCaptureAdapter()
    }
    let isAudio = mode == .audioOnly
    let writer = FileSegmentWriter(
      sessionID: sessionID,
      directory: documentsDirectory.appendingPathComponent(
        "LifeLog/\(sessionID.uuidString)"),
      kind: usesIPhoneCamera ? .frame : (isAudio ? .audio : .other),
      fileExtension: usesIPhoneCamera ? "frames" : (isAudio ? "pcm" : "bin"),
      mimeType: usesIPhoneCamera
        ? "application/x-lifelog-frames" : (isAudio ? "audio/L16" : "application/octet-stream")
    )
    let store = FileSessionStore(
      directory: documentsDirectory.appendingPathComponent("LifeLog/index"))
    let newCoordinator = RecordingCoordinator(
      store: store,
      adapter: newAdapter,
      writer: writer,
      policy: PermissionPolicy(captureAllowed: true, recordingAllowed: true),
      monotonicNow: { ProcessInfo.processInfo.systemUptime }
    )
    newCoordinator.onStateChange = { [weak self, weak newCoordinator] state in
      Task { @MainActor in
        guard let self else { return }
        if state == .interrupted || state == .failed {
          self.mockTimer?.invalidate()
          self.mockTimer = nil
          self.isRecording = false
          self.statusText =
            state == .interrupted ? "記録が中断されました" : "記録が失敗しました"
          if let count = newCoordinator?.currentManifest()?.segments.count {
            self.lastResult = "確定済みの区間 \(count) 件は保存されています（外部送信は無効）"
          }
          self.adapter = nil
        }
      }
    }
    do {
      try newCoordinator.start(sessionID: sessionID, mode: mode, source: source)
      adapter = newAdapter
      coordinator = newCoordinator
      isRecording = true
      statusText = "記録中"
      lastResult = nil
      if let fake = newAdapter as? FakeCaptureAdapter {
        // Mock ソースでは 1 秒ごとに疑似データを流し、区間の確定を目視できるようにする。
        mockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
          fake.emitFrameData(Data([0, 0, 0, 0]))
        }
      }
    } catch {
      statusText = "開始できませんでした: \(error.localizedDescription)"
    }
  }

  func stop() {
    mockTimer?.invalidate()
    mockTimer = nil
    guard let coordinator else { return }
    do {
      let manifest = try coordinator.stop()
      lastResult = "区間 \(manifest.segments.count) 件を確定しました（外部送信は無効）"
      statusText = "停止済み"
      if let lastSessionID {
        onSessionFinalized?(lastSessionID)
      }
    } catch {
      statusText = "停止時に問題がありました: \(error.localizedDescription)"
    }
    isRecording = false
    self.coordinator = nil
    adapter = nil
  }
}

struct RecordingView: View {
  @StateObject private var viewModel = RecordingViewModel()
  @EnvironmentObject private var processing: AppProcessingService

  var body: some View {
    List {
      Section("入力") {
        Picker("ソース", selection: $viewModel.source) {
          Text("Mock（疑似グラス）").tag(CaptureSource.mock)
          Text("iPhone").tag(CaptureSource.iPhone)
        }
        .disabled(viewModel.isRecording)
        Picker("モード", selection: $viewModel.mode) {
          ForEach(RecordingMode.allCases, id: \.self) { mode in
            Text(mode.displayName).tag(mode)
          }
        }
        .disabled(viewModel.isRecording)
        if viewModel.source == .iPhone
          && (viewModel.mode == .continuousVideo || viewModel.mode == .phoneOnly)
        {
          Text("映像はフレームストリーム形式（JPEG 列・音声なし）で記録されます")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        if viewModel.source == .iPhone
          && viewModel.mode != .audioOnly
          && viewModel.mode != .continuousVideo
          && viewModel.mode != .phoneOnly
        {
          Text("iPhone ソースで使えるのは音声のみ・常時映像・スマホのみです")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      Section("記録") {
        Text(viewModel.statusText)
        if viewModel.isRecording {
          Button("停止", role: .destructive) { viewModel.stop() }
        } else {
          Button("記録開始") { viewModel.startTapped() }
            .disabled(
              viewModel.source == .iPhone
                && viewModel.mode != .audioOnly
                && viewModel.mode != .continuousVideo
                && viewModel.mode != .phoneOnly
            )
        }
        if let lastResult = viewModel.lastResult {
          Text(lastResult)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      Section("プライバシー") {
        Text("外部送信: 無効（初期値）")
      }
    }
    .navigationTitle("Wearable LifeLog")
    .onAppear {
      viewModel.onSessionFinalized = { sessionID in
        Task { await processing.processSession(sessionID: sessionID) }
      }
    }
  }
}

extension RecordingMode {
  var displayName: String {
    switch self {
    case .continuousVideo: return "常時映像"
    case .intervalPhoto: return "間隔写真"
    case .audioOnly: return "音声のみ"
    case .quickCapture: return "クイック撮影"
    case .phoneOnly: return "スマホのみ"
    }
  }
}
