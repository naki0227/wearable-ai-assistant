import Foundation

/// キャプチャ権限の種別。グラス側の権限（DAT）と iOS 側の権限は別物だが、
/// アダプタ境界では「何の権限が拒否されたか」を種別で表す。
public enum CapturePermission: String, Codable, Equatable, Sendable {
  case camera
  case microphone
}

/// キャプチャアダプタが発行するイベント。接続・権限・切断・フレーム・写真を
/// UseCase が観測できる形に寄せ、SDK 固有の型を境界の外へ漏らさない。
public enum CaptureEvent: Equatable, Sendable {
  case connected(deviceName: String)
  case disconnected(reason: String)
  case permissionDenied(CapturePermission)
  case streamingStarted
  case streamingStopped
  case frameReceived(sequence: Int, byteCount: Int)
  case photoCaptured(byteCount: Int)
  case streamFailed(reason: String)
}

public enum CaptureError: Error, Equatable, Sendable {
  case notConnected
  case alreadyConnected
  case permissionDenied(CapturePermission)
  case notStreaming
  case streamFailed(reason: String)
}

/// 記録入力の境界（ADR-002）。Meta DAT / iPhone / Mock の実装がこの背後に並ぶ。
/// 実装はイベントを handler へ同期的に届ける。順序は発行順を保証すること。
/// 実装はどのスレッドから呼ばれても安全でなければならない（実アダプタは
/// キャプチャキュー等の別スレッドからイベントを配送するため）。
public protocol CaptureAdapter: AnyObject {
  var isConnected: Bool { get }
  var isStreaming: Bool { get }
  func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void)
  /// 実データ（音声・映像チャンク）の受け渡し先。イベントはメタ情報のみを運び、
  /// 本体データはこのハンドラで別に渡す（RecordingCoordinator が区間ファイルへ書く）。
  func setDataHandler(_ handler: ((Data) -> Void)?)
  func connect() throws
  func disconnect()
  func startStreaming() throws
  func stopStreaming()
  /// ストリーミング中に写真を撮り、転送されたバイト数を返す。
  func capturePhoto() throws -> Int
}

/// テスト・先行開発用の Fake。公式 Mock Device Kit が使えるようになるまでの間、
/// 接続・権限拒否・切断・フレーム受信の振る舞いを CI で検証するために使う。
/// この Fake の成功は実機・公式 Mock の成功ではない（計画書の報告ルール）。
public final class FakeCaptureAdapter: CaptureAdapter {
  public struct Configuration: Sendable {
    public var deviceName: String
    public var cameraPermissionGranted: Bool
    public var photoByteCount: Int
    /// 設定すると startStreaming がこの理由で失敗する（熱・電池等の模擬）
    public var streamFailureReason: String?

    public init(
      deviceName: String = "Mock Glasses",
      cameraPermissionGranted: Bool = true,
      photoByteCount: Int = 2048,
      streamFailureReason: String? = nil
    ) {
      self.deviceName = deviceName
      self.cameraPermissionGranted = cameraPermissionGranted
      self.photoByteCount = photoByteCount
      self.streamFailureReason = streamFailureReason
    }
  }

  private let configuration: Configuration
  /// 状態とハンドラは再帰ロックで保護する（イベント配送中にハンドラが
  /// アダプタを再入してもデッドロックしないように再帰型を使う）。
  private let lock = NSRecursiveLock()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var frameSequence = 0
  public private(set) var isConnected = false
  public private(set) var isStreaming = false

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  public func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void) {
    lock.lock()
    defer { lock.unlock() }
    handlers.append(handler)
  }

  public func setDataHandler(_ handler: ((Data) -> Void)?) {
    lock.lock()
    defer { lock.unlock() }
    dataHandler = handler
  }

  private func emit(_ event: CaptureEvent) {
    for handler in handlers {
      handler(event)
    }
  }

  public func connect() throws {
    lock.lock()
    defer { lock.unlock() }
    guard !isConnected else { throw CaptureError.alreadyConnected }
    isConnected = true
    emit(.connected(deviceName: configuration.deviceName))
  }

  public func disconnect() {
    lock.lock()
    defer { lock.unlock() }
    guard isConnected else { return }
    if isStreaming {
      isStreaming = false
      emit(.streamingStopped)
    }
    isConnected = false
    emit(.disconnected(reason: "userRequested"))
  }

  public func startStreaming() throws {
    lock.lock()
    defer { lock.unlock() }
    guard isConnected else { throw CaptureError.notConnected }
    guard configuration.cameraPermissionGranted else {
      emit(.permissionDenied(.camera))
      throw CaptureError.permissionDenied(.camera)
    }
    if let reason = configuration.streamFailureReason {
      emit(.streamFailed(reason: reason))
      throw CaptureError.streamFailed(reason: reason)
    }
    isStreaming = true
    emit(.streamingStarted)
  }

  public func stopStreaming() {
    lock.lock()
    defer { lock.unlock() }
    guard isStreaming else { return }
    isStreaming = false
    emit(.streamingStopped)
  }

  /// ストリーミング中だけフレームを1枚流す。流せたら true。
  @discardableResult
  public func emitFrame(byteCount: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard isStreaming else { return false }
    frameSequence += 1
    emit(.frameReceived(sequence: frameSequence, byteCount: byteCount))
    return true
  }

  /// 実データ付きでフレームを流す。データハンドラへ渡してからイベントを発行する。
  @discardableResult
  public func emitFrameData(_ data: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard isStreaming else { return false }
    dataHandler?(data)
    frameSequence += 1
    emit(.frameReceived(sequence: frameSequence, byteCount: data.count))
    return true
  }

  /// 接続が切れた状況を模擬する（Bluetooth 切断など）。
  public func simulateDisconnect(reason: String) {
    lock.lock()
    defer { lock.unlock() }
    guard isConnected else { return }
    isStreaming = false
    isConnected = false
    emit(.disconnected(reason: reason))
  }

  public func capturePhoto() throws -> Int {
    lock.lock()
    defer { lock.unlock() }
    guard isStreaming else { throw CaptureError.notStreaming }
    emit(.photoCaptured(byteCount: configuration.photoByteCount))
    return configuration.photoByteCount
  }
}
