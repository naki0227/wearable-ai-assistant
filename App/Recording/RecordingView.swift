// 記録画面（PR 03）。入力ソースとモードを選び、RecordingCoordinator で開始・停止する。
// 外部送信は常時無効（ポリシーの externalSendAllowed は false のまま）。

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

  private var documentsDirectory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  func start() {
    let sessionID = UUID()
    let newAdapter: CaptureAdapter =
      source == .iPhone ? PhoneAudioCaptureAdapter() : FakeCaptureAdapter()
    let isAudio = mode == .audioOnly || mode == .phoneOnly
    let writer = FileSegmentWriter(
      sessionID: sessionID,
      directory: documentsDirectory.appendingPathComponent(
        "LifeLog/\(sessionID.uuidString)"),
      kind: isAudio ? .audio : .other,
      fileExtension: isAudio ? "pcm" : "bin",
      mimeType: isAudio ? "audio/L16" : "application/octet-stream"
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
        if viewModel.source == .iPhone && viewModel.mode != .audioOnly {
          Text("iPhone ソースで現在使えるのは音声のみです")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
      Section("記録") {
        Text(viewModel.statusText)
        if viewModel.isRecording {
          Button("停止", role: .destructive) { viewModel.stop() }
        } else {
          Button("記録開始") { viewModel.start() }
            .disabled(viewModel.source == .iPhone && viewModel.mode != .audioOnly)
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
