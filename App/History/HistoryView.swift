import LifeLogDomain
import LifeLogInfrastructure
import SwiftUI

/// 記録履歴。ローカルの FileSessionStore（Documents/LifeLog/index）を読む。
/// 実メディアは表示しない（プライバシー方針）。状態と区間のメタ情報のみ。
struct HistoryView: View {
  @State private var records: [SessionRecord] = []
  @State private var loadError: String?

  var body: some View {
    Group {
      if let loadError {
        ContentUnavailableView(
          "読み込めませんでした",
          systemImage: "exclamationmark.triangle",
          description: Text(loadError)
        )
      } else if records.isEmpty {
        ContentUnavailableView(
          "記録がありません",
          systemImage: "clock",
          description: Text("記録タブから記録を始めると、ここに履歴が表示されます。")
        )
      } else {
        List(records, id: \.session.id) { record in
          VStack(alignment: .leading, spacing: 4) {
            Text(record.session.startedAtUTC, style: .date)
              .font(.headline)
            Text(
              "\(record.session.mode.rawValue) / 状態: \(record.session.state.rawValue) / 区間 \(record.segments.count) 件"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            if record.segments.contains(where: { $0.gapReason != nil }) {
              Text("欠落区間あり")
                .font(.caption)
                .foregroundStyle(.orange)
            }
          }
        }
      }
    }
    .navigationTitle("履歴")
    .onAppear {
      load()
    }
    .refreshable {
      load()
    }
  }

  private func load() {
    do {
      let baseDirectory = try FileManager.default.url(
        for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      )
      .appendingPathComponent("LifeLog", isDirectory: true)
      let store = FileSessionStore(
        directory: baseDirectory.appendingPathComponent("index", isDirectory: true)
      )
      records = try store.loadAll().sorted {
        $0.session.startedAtUTC > $1.session.startedAtUTC
      }
      loadError = nil
    } catch {
      loadError = "履歴の読み込みに失敗しました。"
      records = []
    }
  }
}
