import Foundation
import LifeLogDomain

/// 日次レビュー候補の生成（PR 07）。その日のセッション・文字起こし・要約・
/// 観測から、Vault へ取り込む前の「候補ノート」（Markdown）を決定的に組み立てる。
/// 自動で Vault に書き込まない。取り込みは本人の確認後（計画書 PR 07 の方針）。
///
/// セッションは開始日でバケットする。日を跨いだセッションの終了時刻には
/// 「（翌日）」を付ける。埋め込むテキストの改行は空白に畳み、候補ノートの
/// 構造（見出し・箇条書き）が入力テキストで壊れないようにする。
public struct DailyReviewBuilder: Sendable {
  public struct SessionInput: Sendable {
    public let session: RecordingSession
    public let transcripts: [Transcript]
    public let summaries: [SummaryResult]
    public let observations: [FrameObservation]

    public init(
      session: RecordingSession,
      transcripts: [Transcript] = [],
      summaries: [SummaryResult] = [],
      observations: [FrameObservation] = []
    ) {
      self.session = session
      self.transcripts = transcripts
      self.summaries = summaries
      self.observations = observations
    }
  }

  public init() {}

  /// date を含む1日（timeZone 基準）の候補ノートを返す。
  public func buildNote(date: Date, timeZone: TimeZone, sessions: [SessionInput]) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let dayFormatter = DateFormatter()
    dayFormatter.calendar = calendar
    dayFormatter.timeZone = timeZone
    dayFormatter.locale = Locale(identifier: "en_US_POSIX")
    dayFormatter.dateFormat = "yyyy-MM-dd"
    let timeFormatter = DateFormatter()
    timeFormatter.calendar = calendar
    timeFormatter.timeZone = timeZone
    timeFormatter.locale = Locale(identifier: "en_US_POSIX")
    timeFormatter.dateFormat = "HH:mm"
    let dayString = dayFormatter.string(from: date)

    let daySessions = sessions
      .filter { calendar.isDate($0.session.startedAtUTC, inSameDayAs: date) }
      .sorted { $0.session.startedAtUTC < $1.session.startedAtUTC }

    var lines: [String] = []
    lines.append("---")
    lines.append("title: 日次レビュー候補 \(dayString)")
    lines.append("date: \(dayString)")
    lines.append("tags: [lifelog, daily-review-candidate]")
    lines.append("---")
    lines.append("")
    lines.append("# 日次レビュー候補 \(dayString)")
    lines.append("")
    lines.append("> 自動生成の候補です。Vault へ取り込む前に内容を確認してください。")
    lines.append("")

    if daySessions.isEmpty {
      lines.append("この日の記録はありません。")
      return lines.joined(separator: "\n") + "\n"
    }

    lines.append("## セッション")
    lines.append("")
    for input in daySessions {
      let session = input.session
      let start = timeFormatter.string(from: session.startedAtUTC)
      var end = session.endedAtUTC.map { timeFormatter.string(from: $0) } ?? "記録中"
      if let endedAt = session.endedAtUTC,
        !calendar.isDate(endedAt, inSameDayAs: session.startedAtUTC)
      {
        end += "（翌日）"
      }
      lines.append(
        "- \(start)–\(end) \(session.mode.rawValue)（\(session.captureSource.rawValue)） 状態: \(session.state.rawValue)"
      )
    }
    lines.append("")

    let summaries = daySessions.flatMap(\.summaries).filter { !$0.text.isEmpty }
    if !summaries.isEmpty {
      lines.append("## 要約候補")
      lines.append("")
      for summary in summaries {
        lines.append("- \(Self.singleLine(summary.text))")
      }
      lines.append("")
    }

    let transcriptTexts = daySessions.flatMap(\.transcripts).map(\.fullText)
      .filter { !$0.isEmpty }
    if !transcriptTexts.isEmpty {
      lines.append("## 文字起こし")
      lines.append("")
      for text in transcriptTexts {
        lines.append("- \(Self.singleLine(text))")
      }
      lines.append("")
    }

    let labels = Dictionary(
      grouping: daySessions.flatMap(\.observations), by: \.label
    )
    .map { (label: $0.key, count: $0.value.count) }
    .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
    if !labels.isEmpty {
      lines.append("## 観測ラベル")
      lines.append("")
      for entry in labels {
        lines.append("- \(Self.singleLine(entry.label)): \(entry.count) 件")
      }
      lines.append("")
    }

    lines.append("## メモ")
    lines.append("")
    lines.append("- [ ] 取り込む内容を選ぶ")
    lines.append("- [ ] 決定事項・学び・Todo があれば追記する")
    return lines.joined(separator: "\n") + "\n"
  }

  /// 改行を空白に畳み、埋め込みテキストでノート構造が壊れないようにする。
  private static func singleLine(_ text: String) -> String {
    text.components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}
