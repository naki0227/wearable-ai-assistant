import Foundation
import LifeLogDomain

/// セッション永続化の境界。本番は SwiftData 等へ差し替え可能にし、
/// テストと先行実装では InMemory / File の実装を使う。
/// 実装はどのスレッドから呼ばれても安全でなければならない（キャプチャ系の
/// コールバックと UI の両方から触るため）。同梱実装はロックで直列化している。
public protocol SessionStoring: Sendable {
  func save(_ record: SessionRecord) throws
  func loadAll() throws -> [SessionRecord]
}

/// テスト・Fake 用のインメモリ実装（production の永続化とは分離する）。
public final class InMemorySessionStore: SessionStoring {
  private var records: [UUID: SessionRecord] = [:]
  private let lock = NSLock()

  public init() {}

  public func save(_ record: SessionRecord) throws {
    lock.lock()
    defer { lock.unlock() }
    records[record.session.id] = record
  }

  public func loadAll() throws -> [SessionRecord] {
    lock.lock()
    defer { lock.unlock() }
    return records.values.sorted { $0.session.startedAtUTC < $1.session.startedAtUTC }
  }
}

/// JSON ファイル実装。書き込みは atomic に行い、中途半端なファイルを
/// 正常なレコードとして読まない（壊れたファイルは読み飛ばす）。
public final class FileSessionStore: SessionStoring {
  private let directory: URL
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder
  private let lock = NSLock()

  public init(directory: URL) {
    self.directory = directory
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    self.encoder = encoder
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    self.decoder = decoder
  }

  public func save(_ record: SessionRecord) throws {
    lock.lock()
    defer { lock.unlock() }
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    let data = try encoder.encode(record)
    let file = directory.appendingPathComponent("\(record.session.id).json")
    try data.write(to: file, options: [.atomic])
  }

  public func loadAll() throws -> [SessionRecord] {
    try loadAllWithReport().records
  }

  /// 壊れていて読み飛ばしたファイル名も返す版。読み飛ばし自体は継続するが、
  /// 呼び出し側がデータ消失に気づけるようにする（Issue #9 の指摘）。
  public func loadAllWithReport() throws -> (records: [SessionRecord], skippedFileNames: [String]) {
    lock.lock()
    defer { lock.unlock() }
    guard FileManager.default.fileExists(atPath: directory.path) else {
      return ([], [])
    }
    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    var records: [SessionRecord] = []
    var skipped: [String] = []
    for file in files where file.pathExtension == "json" {
      if let data = try? Data(contentsOf: file),
        let record = try? decoder.decode(SessionRecord.self, from: data)
      {
        records.append(record)
      } else {
        skipped.append(file.lastPathComponent)
      }
    }
    return (
      records.sorted { $0.session.startedAtUTC < $1.session.startedAtUTC },
      skipped.sorted()
    )
  }
}

/// どちらの実装も NSLock で全状態を保護しているため、スレッド安全として扱う。
extension InMemorySessionStore: @unchecked Sendable {}
extension FileSessionStore: @unchecked Sendable {}
