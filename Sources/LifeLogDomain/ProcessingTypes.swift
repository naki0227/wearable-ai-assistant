import Foundation

/// 文字起こしの1区間。オフセットはセッション先頭からの単調オフセット（ms）。
public struct TranscriptSegment: Codable, Equatable, Sendable {
  public let startOffsetMs: Int64
  public let endOffsetMs: Int64
  public let text: String

  public init(startOffsetMs: Int64, endOffsetMs: Int64, text: String) {
    self.startOffsetMs = startOffsetMs
    self.endOffsetMs = endOffsetMs
    self.text = text
  }
}

/// 1セグメント分の文字起こし結果。
public struct Transcript: Codable, Equatable, Sendable {
  public let segmentID: UUID
  public let segments: [TranscriptSegment]
  public var fullText: String {
    segments.map(\.text).joined(separator: " ")
  }

  public init(segmentID: UUID, segments: [TranscriptSegment]) {
    self.segmentID = segmentID
    self.segments = segments
  }
}

/// 画像フレームから得た観測（ラベルと信頼度）。
public struct FrameObservation: Codable, Equatable, Sendable {
  public let label: String
  public let confidence: Double

  public init(label: String, confidence: Double) {
    self.label = label
    self.confidence = confidence
  }
}

/// 要約結果。抽出型を基本とし、根拠（参照した文字起こし区間）を残す。
public struct SummaryResult: Codable, Equatable, Sendable {
  public let text: String
  /// 要約に使った文字起こし区間のインデックス
  public let sourceSegmentIndexes: [Int]

  public init(text: String, sourceSegmentIndexes: [Int]) {
    self.text = text
    self.sourceSegmentIndexes = sourceSegmentIndexes
  }
}
