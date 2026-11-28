import Foundation
import LifeLogDomain

/// DueJobRunner の loadInput 実装。保存済みのセッション記録と区間ファイルから
/// SegmentProcessingInput を組み立てる。
///
/// 区間ファイルは FileSegmentWriter の命名（segment-<3桁>.<ext>）で
/// セッションディレクトリ（<root>/<sessionID>/）から探す。拡張子で種別を判定する:
/// pcm / wav / m4a は音声、frames は JPEG フレーム列コンテナ、jpg / jpeg は単一フレーム。
/// 区間が見つからなければ nil を返す（DueJobRunner が inputMissing で終端失敗にする）。
public struct SegmentInputLoader: Sendable {
  private let sessionStore: any SessionStoring
  private let jobStore: any ProcessingJobStoring
  private let rootDirectory: URL

  public init(
    sessionStore: any SessionStoring,
    jobStore: any ProcessingJobStoring,
    rootDirectory: URL
  ) {
    self.sessionStore = sessionStore
    self.jobStore = jobStore
    self.rootDirectory = rootDirectory
  }

  public func loadInput(segmentID: UUID) throws -> SegmentProcessingInput? {
    let records = try sessionStore.loadAll()
    for record in records {
      guard let segment = record.segments.first(where: { $0.id == segmentID }) else {
        continue
      }
      let sessionDirectory = rootDirectory
        .appendingPathComponent(record.session.id.uuidString, isDirectory: true)
      var input = SegmentProcessingInput(baseOffsetMs: segment.startOffsetMs)
      input.transcript = try jobStore.loadTranscript(segmentID: segmentID)
      if let file = segmentFile(in: sessionDirectory, sequence: segment.sequence) {
        let data = try Data(contentsOf: file)
        // データなし区間（gap や停止直前の最終区間）は 0 バイトのファイルが
        // 残る。空を「空の音声」として渡すと文字起こしが失敗ジョブを量産する
        // ため、データなしとして扱う。
        if !data.isEmpty {
          switch file.pathExtension.lowercased() {
          case "pcm", "wav", "m4a":
            input.audioData = data
          case "frames":
            input.frameDataList = Self.splitJPEGContainer(data)
          case "jpg", "jpeg":
            input.frameDataList = [data]
          default:
            break
          }
        }
      }
      return input
    }
    return nil
  }

  private func segmentFile(in directory: URL, sequence: Int) -> URL? {
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil)
    else { return nil }
    let prefix = String(format: "segment-%03d.", sequence)
    return files.first { $0.lastPathComponent.hasPrefix(prefix) }
  }

  /// JPEG フレーム列コンテナ（PR 03 の形式）を SOI/EOI マーカーで分割する。
  /// マーカーが見つからない場合は全体を1フレームとして返す。
  static func splitJPEGContainer(_ data: Data) -> [Data] {
    let bytes = [UInt8](data)
    var frames: [Data] = []
    var index = 0
    while index + 1 < bytes.count {
      guard bytes[index] == 0xFF, bytes[index + 1] == 0xD8 else {
        index += 1
        continue
      }
      var end = index + 2
      var foundEOI = false
      while end + 1 < bytes.count {
        if bytes[end] == 0xFF, bytes[end + 1] == 0xD9 {
          foundEOI = true
          break
        }
        end += 1
      }
      guard foundEOI else { break }
      frames.append(Data(bytes[index...end + 1]))
      index = end + 2
    }
    return frames.isEmpty && !data.isEmpty ? [data] : frames
  }
}
