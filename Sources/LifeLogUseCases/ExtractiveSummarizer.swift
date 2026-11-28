import Foundation
import LifeLogDomain

/// 抽出型の要約器（純粋ロジック、決定的）。
/// 文字起こし区間を文単位に分け、語の頻度で文をスコア付けして上位を選ぶ。
/// 生成型（Foundation Models）へ差し替える場合も、この結果を検証用の
/// ベースラインとして残す。日本語は分かち書きがないため、句読点で文を切り、
/// スコアは文字バイグラムの頻度で近似する。
public struct ExtractiveSummarizer: Sendable {
  public init() {}

  /// transcript の文から最大 maxSentences 文を選んで要約を作る。
  public func summarize(_ transcript: Transcript, maxSentences: Int = 3) -> SummaryResult {
    let sentences: [(index: Int, text: String)] = transcript.segments.enumerated().flatMap {
      (segmentIndex, segment) in
      splitSentences(segment.text).map { (index: segmentIndex, text: $0) }
    }
    guard !sentences.isEmpty, maxSentences > 0 else {
      return SummaryResult(text: "", sourceSegmentIndexes: [])
    }
    if sentences.count <= maxSentences {
      return SummaryResult(
        text: sentences.map(\.text).joined(separator: " "),
        sourceSegmentIndexes: Array(Set(sentences.map(\.index))).sorted()
      )
    }
    var bigramFrequency: [String: Int] = [:]
    for sentence in sentences {
      for bigram in Set(bigrams(of: sentence.text)) {
        bigramFrequency[bigram, default: 0] += 1
      }
    }
    let scored = sentences.enumerated().map { (position, sentence) -> (position: Int, score: Int) in
      let score = Set(bigrams(of: sentence.text)).reduce(0) {
        $0 + (bigramFrequency[$1] ?? 0)
      }
      return (position, score)
    }
    let chosenPositions = scored
      .sorted { lhs, rhs in
        lhs.score != rhs.score ? lhs.score > rhs.score : lhs.position < rhs.position
      }
      .prefix(maxSentences)
      .map(\.position)
      .sorted()
    return SummaryResult(
      text: chosenPositions.map { sentences[$0].text }.joined(separator: " "),
      sourceSegmentIndexes: Array(Set(chosenPositions.map { sentences[$0].index })).sorted()
    )
  }

  private func splitSentences(_ text: String) -> [String] {
    var sentences: [String] = []
    var current = ""
    for character in text {
      current.append(character)
      if character == "。" || character == "！" || character == "？"
        || character == "." || character == "!"
      {
        let trimmed = current.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
          sentences.append(trimmed)
        }
        current = ""
      }
    }
    let tail = current.trimmingCharacters(in: .whitespaces)
    if !tail.isEmpty {
      sentences.append(tail)
    }
    return sentences
  }

  private func bigrams(of text: String) -> [String] {
    let characters = Array(text.filter { !$0.isWhitespace })
    guard characters.count >= 2 else { return [] }
    return (0..<(characters.count - 1)).map {
      String(characters[$0...($0 + 1)])
    }
  }
}
