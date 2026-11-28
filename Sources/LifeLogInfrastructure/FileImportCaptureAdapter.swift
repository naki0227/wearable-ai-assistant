import Foundation

/// ファイル入力アダプタ（CaptureSource.fileImport）。
/// 既存の録音・録画ファイルをチャンクとして流し込み、通常の記録と同じ
/// 区間分割・manifest の経路に載せる。実ファイルの内容はテストでは合成データのみ。
///
/// 読み込みは専用キューで非同期に行う（呼び出し側のキューを塞がない）。
/// 停止・切断で読み込みは中断される。開始時に記録したファイルサイズと
/// 実読みバイト数が一致しない場合は、取り込み中の変更として失敗にする。
public final class FileImportCaptureAdapter: CaptureAdapter {
  private let fileURL: URL
  private let chunkSize: Int
  private let readQueue = DispatchQueue(label: "wearablelifelog.fileimport")
  private let lock = NSLock()
  private var handlers: [(CaptureEvent) -> Void] = []
  private var dataHandler: ((Data) -> Void)?
  private var frameSequence = 0
  private var _isConnected = false
  private var _isStreaming = false
  private var cancelled = false
  private var expectedSize: Int64 = 0
  private var _importCompleted = false
  private var completionSemaphore: DispatchSemaphore?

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

  /// 取り込みの読み込みが終わったか（成功・失敗・中断いずれでも true）。
  public var importCompleted: Bool {
    lock.lock()
    defer { lock.unlock() }
    return _importCompleted
  }

  public init(fileURL: URL, chunkSize: Int = 64 * 1024) {
    self.fileURL = fileURL
    self.chunkSize = max(1, chunkSize)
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
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    } catch {
      throw CaptureError.streamFailed(reason: "fileNotFound")
    }
    lock.lock()
    if _isConnected {
      lock.unlock()
      throw CaptureError.alreadyConnected
    }
    _isConnected = true
    expectedSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    lock.unlock()
    emit(.connected(deviceName: fileURL.lastPathComponent))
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
    cancelled = true
    lock.unlock()
    if wasStreaming {
      emit(.streamingStopped)
    }
    emit(.disconnected(reason: "userRequested"))
  }

  /// 読み込みは非同期で始める。完了は importCompleted /
  /// waitForImportCompletion で確認できる。
  public func startStreaming() throws {
    lock.lock()
    guard _isConnected else {
      lock.unlock()
      throw CaptureError.notConnected
    }
    guard !_isStreaming else {
      lock.unlock()
      throw CaptureError.streamFailed(reason: "alreadyStreaming")
    }
    _isStreaming = true
    cancelled = false
    _importCompleted = false
    let semaphore = DispatchSemaphore(value: 0)
    completionSemaphore = semaphore
    lock.unlock()
    emit(.streamingStarted)
    readQueue.async { [weak self] in
      self?.pump()
    }
  }

  public func stopStreaming() {
    lock.lock()
    guard _isStreaming else {
      lock.unlock()
      return
    }
    _isStreaming = false
    cancelled = true
    lock.unlock()
    emit(.streamingStopped)
  }

  public func capturePhoto() throws -> Int {
    throw CaptureError.streamFailed(reason: "photoNotSupportedOnFileImport")
  }

  /// 取り込みの読み込み完了を待つ（テスト・取り込み専用 UI 用）。
  @discardableResult
  public func waitForImportCompletion(timeout: TimeInterval) -> Bool {
    lock.lock()
    let semaphore = completionSemaphore
    lock.unlock()
    guard let semaphore else { return importCompleted }
    return semaphore.wait(timeout: .now() + timeout) == .success
  }

  private func finishImport() {
    lock.lock()
    _importCompleted = true
    let semaphore = completionSemaphore
    lock.unlock()
    semaphore?.signal()
  }

  private func failImport(reason: String) {
    lock.lock()
    _isStreaming = false
    lock.unlock()
    emit(.streamFailed(reason: reason))
    finishImport()
  }

  private func isCancelled() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  private func pump() {
    if expectedSize == 0 {
      failImport(reason: "emptyFile")
      return
    }
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: fileURL)
    } catch {
      failImport(reason: "fileReadFailed")
      return
    }
    defer { try? handle.close() }
    var bytesRead: Int64 = 0
    while true {
      if isCancelled() {
        finishImport()
        return
      }
      let chunk: Data
      do {
        chunk = try handle.read(upToCount: chunkSize) ?? Data()
      } catch {
        failImport(reason: "fileReadFailed")
        return
      }
      if chunk.isEmpty {
        if bytesRead != expectedSize {
          failImport(reason: "fileChangedDuringImport")
        } else {
          finishImport()
        }
        return
      }
      bytesRead += Int64(chunk.count)
      lock.lock()
      let handler = dataHandler
      frameSequence += 1
      let sequence = frameSequence
      lock.unlock()
      handler?(chunk)
      emit(.frameReceived(sequence: sequence, byteCount: chunk.count))
    }
  }
}
