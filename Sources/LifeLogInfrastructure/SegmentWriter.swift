import CryptoKit
import Foundation
import LifeLogDomain

public enum SegmentWriterError: Error, Equatable, Sendable {
  case segmentAlreadyOpen
  case noOpenSegment
  case ioFailure(String)
}

/// 確定した区間と成果物の組。
public struct FinalizedSegment: Equatable, Sendable {
  public var segment: Segment
  public var artifact: Artifact

  public init(segment: Segment, artifact: Artifact) {
    self.segment = segment
    self.artifact = artifact
  }
}

/// 区間ファイルへの書き込み境界。1区間 = 1ファイルとし、閉じる時点で
/// SHA-256 とサイズを確定させる。
public protocol SegmentWriting: AnyObject {
  /// この writer が対象とするセッション。Coordinator は開始時に一致を検証する。
  var sessionID: UUID { get }
  func openSegment(sequence: Int, startOffsetMs: Int64) throws
  func append(_ data: Data) throws
  @discardableResult
  func closeSegment(endOffsetMs: Int64) throws -> FinalizedSegment?
  /// 開いている区間を破棄する。クローズ失敗時の後始末用で、例外は投げない。
  func abandonSegment()
}

/// ファイルシステム実装。セッションディレクトリ直下に segment-000.<ext> の形で書く。
/// ファイル名に人物名や会話内容を含めない（計画書の命名規則）。
public final class FileSegmentWriter: SegmentWriting {
  public let sessionID: UUID
  private let directory: URL
  private let kind: ArtifactKind
  private let fileExtension: String
  private let mimeType: String
  private let fileManager: FileManager

  private var handle: FileHandle?
  private var hasher: SHA256?
  private var byteCount: Int64 = 0
  private var openSegmentState: Segment?
  private var openFileName: String?

  public init(
    sessionID: UUID,
    directory: URL,
    kind: ArtifactKind,
    fileExtension: String,
    mimeType: String,
    fileManager: FileManager = .default
  ) {
    self.sessionID = sessionID
    self.directory = directory
    self.kind = kind
    self.fileExtension = fileExtension
    self.mimeType = mimeType
    self.fileManager = fileManager
  }

  public func openSegment(sequence: Int, startOffsetMs: Int64) throws {
    guard handle == nil else { throw SegmentWriterError.segmentAlreadyOpen }
    do {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      throw SegmentWriterError.ioFailure("createDirectory: \(error.localizedDescription)")
    }
    let fileName = String(format: "segment-%03d.%@", sequence, fileExtension)
    let fileURL = directory.appendingPathComponent(fileName)
    guard fileManager.createFile(atPath: fileURL.path, contents: nil) else {
      throw SegmentWriterError.ioFailure("createFile: \(fileName)")
    }
    do {
      handle = try FileHandle(forWritingTo: fileURL)
    } catch {
      throw SegmentWriterError.ioFailure("open: \(error.localizedDescription)")
    }
    hasher = SHA256()
    byteCount = 0
    openFileName = fileName
    openSegmentState = Segment(
      id: UUID(),
      sessionID: sessionID,
      sequence: sequence,
      startOffsetMs: startOffsetMs,
      durationMs: 0,
      status: .recording,
      gapReason: nil
    )
  }

  public func append(_ data: Data) throws {
    guard let handle, var hasher else { throw SegmentWriterError.noOpenSegment }
    do {
      try handle.write(contentsOf: data)
    } catch {
      throw SegmentWriterError.ioFailure("write: \(error.localizedDescription)")
    }
    hasher.update(data: data)
    self.hasher = hasher
    byteCount += Int64(data.count)
  }

  @discardableResult
  public func closeSegment(endOffsetMs: Int64) throws -> FinalizedSegment? {
    guard let handle, let hasher, var segment = openSegmentState, let fileName = openFileName
    else {
      return nil
    }
    do {
      try handle.close()
    } catch {
      throw SegmentWriterError.ioFailure("close: \(error.localizedDescription)")
    }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    segment.durationMs = max(0, endOffsetMs - segment.startOffsetMs)
    segment.status = .finalized
    let artifact = Artifact(
      id: UUID(),
      segmentID: segment.id,
      kind: kind,
      relativePath: fileName,
      sha256: digest,
      sizeBytes: byteCount,
      mimeType: mimeType
    )
    self.handle = nil
    self.hasher = nil
    self.openSegmentState = nil
    self.openFileName = nil
    return FinalizedSegment(segment: segment, artifact: artifact)
  }

  public func abandonSegment() {
    try? handle?.close()
    handle = nil
    hasher = nil
    openSegmentState = nil
    openFileName = nil
  }
}
