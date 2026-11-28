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
/// ただし突然の切断では streamingStopped が先行するとは限らない
/// （disconnected だけが届く実装があり得る）。受信側はその前提で扱うこと。
/// 実装はどのスレッドから呼ばれても安全でなければならない（実アダプタは
/// キャプチャキュー等の別スレッドからイベントを配送するため）。
/// ハンドラ側の契約: ハンドラはブロックせず、別スレッドの同期待ちをしないこと
/// （配送は同期的に行われるため、待ち合わせるとデッドロックし得る）。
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
///
/// 並行性: 状態はロックで保護し、状態の読み取りも同じロックを通す。
/// ハンドラはスナップショットを取り、ロックの外で配送する（ハンドラが
/// アダプタを再入してもデッドロックしない）。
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
  private let lock = NSLock()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var frameSequence = 0
  private var _isConnected = false
  private var _isStreaming = false

  public var isConnected: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _isConnected
  }

  public var isStreaming: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _isStreaming
  }

  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  public func addEventHandler(_ handler: @escaping (CaptureEvent) -> Void) {
    lock.lock()
    handlers.append(handler)
    lock.unlock()
  }

  public func setDataHandler(_ handler: ((Data) -> Void)?) {
    lock.lock()
    dataHandler = handler
    lock.unlock()
  }

  private func emit(_ event: CaptureEvent) {
    lock.lock()
    let snapshot = handlers
    lock.unlock()
    for handler in snapshot {
      handler(event)
    }
  }

  public func connect() throws {
    lock.lock()
    if _isConnected {
      lock.unlock()
      throw CaptureError.alreadyConnected
    }
    _isConnected = true
    lock.unlock()
    emit(.connected(deviceName: configuration.deviceName))
  }

  public func disconnect() {
    lock.lock()
    guard _isConnected else {
      lock.unlock()
      return
    }
    let wasStreaming = _isStreaming
    _isStreaming = false
    _isConnected = false
    lock.unlock()
    if wasStreaming {
      emit(.streamingStopped)
    }
    emit(.disconnected(reason: "userRequested"))
  }

  public func startStreaming() throws {
    lock.lock()
    let connected = _isConnected
    lock.unlock()
    guard connected else { throw CaptureError.notConnected }
    guard configuration.cameraPermissionGranted else {
      emit(.permissionDenied(.camera))
      throw CaptureError.permissionDenied(.camera)
    }
    if let reason = configuration.streamFailureReason {
      emit(.streamFailed(reason: reason))
      throw CaptureError.streamFailed(reason: reason)
    }
    lock.lock()
    _isStreaming = true
    lock.unlock()
    emit(.streamingStarted)
  }

  public func stopStreaming() {
    lock.lock()
    guard _isStreaming else {
      lock.unlock()
      return
    }
    _isStreaming = false
    lock.unlock()
    emit(.streamingStopped)
  }

  /// ストリーミング中だけフレームを1枚流す。流せたら true。
  @discardableResult
  public func emitFrame(byteCount: Int) -> Bool {
    lock.lock()
    guard _isStreaming else {
      lock.unlock()
      return false
    }
    frameSequence += 1
    let sequence = frameSequence
    lock.unlock()
    emit(.frameReceived(sequence: sequence, byteCount: byteCount))
    return true
  }

  /// 実データ付きでフレームを流す。データハンドラへ渡してからイベントを発行する。
  @discardableResult
  public func emitFrameData(_ data: Data) -> Bool {
    lock.lock()
    guard _isStreaming else {
      lock.unlock()
      return false
    }
    let handler = dataHandler
    frameSequence += 1
    let sequence = frameSequence
    lock.unlock()
    handler?(data)
    emit(.frameReceived(sequence: sequence, byteCount: data.count))
    return true
  }

  /// 接続が切れた状況を模擬する（Bluetooth 切断など）。
  public func simulateDisconnect(reason: String) {
    lock.lock()
    guard _isConnected else {
      lock.unlock()
      return
    }
    _isStreaming = false
    _isConnected = false
    lock.unlock()
    emit(.disconnected(reason: reason))
  }

  public func capturePhoto() throws -> Int {
    guard isStreaming else { throw CaptureError.notStreaming }
    emit(.photoCaptured(byteCount: configuration.photoByteCount))
    return configuration.photoByteCount
  }
}
