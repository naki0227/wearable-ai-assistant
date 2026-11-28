import Foundation

/// ファイル入力アダプタ（CaptureSource.fileImport）。
/// 既存の録音・録画ファイルをチャンクとして流し込み、通常の記録と同じ
/// 区間分割・manifest の経路に載せる。実ファイルの内容はテストでは合成データのみ。
public final class FileImportCaptureAdapter: CaptureAdapter {
  private let fileURL: URL
  private let chunkSize: Int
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

  public init(fileURL: URL, chunkSize: Int = 64 * 1024) {
    self.fileURL = fileURL
    self.chunkSize = chunkSize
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
    lock.unlock()
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw CaptureError.streamFailed(reason: "fileNotFound")
    }
    lock.lock()
    _isConnected = true
    lock.unlock()
    emit(.connected(deviceName: fileURL.lastPathComponent))
  }

  public func disconnect() {
    lock.lock()
    let wasStreaming = _isStreaming
    _isStreaming = false
    _isConnected = false
    lock.unlock()
    if wasStreaming {
      emit(.streamingStopped)
    }
    emit(.disconnected(reason: "userRequested"))
  }

  /// ファイル全体をチャンクとして流し込む。流し込み自体は同期的に完了するが、
  /// ストリーミング状態は維持し、停止は呼び出し側（Coordinator.stop）が行う。
  public func startStreaming() throws {
    guard isConnected else { throw CaptureError.notConnected }
    lock.lock()
    _isStreaming = true
    lock.unlock()
    emit(.streamingStarted)
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: fileURL)
    } catch {
      emit(.streamFailed(reason: "fileReadFailed"))
      throw CaptureError.streamFailed(reason: "fileReadFailed")
    }
    defer { try? handle.close() }
    while true {
      let chunk: Data
      do {
        chunk = try handle.read(upToCount: chunkSize) ?? Data()
      } catch {
        emit(.streamFailed(reason: "fileReadFailed"))
        throw CaptureError.streamFailed(reason: "fileReadFailed")
      }
      if chunk.isEmpty { break }
      lock.lock()
      let handler = dataHandler
      frameSequence += 1
      let sequence = frameSequence
      lock.unlock()
      handler?(chunk)
      emit(.frameReceived(sequence: sequence, byteCount: chunk.count))
    }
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

  public func capturePhoto() throws -> Int {
    throw CaptureError.streamFailed(reason: "photoNotSupportedOnFileImport")
  }
}
