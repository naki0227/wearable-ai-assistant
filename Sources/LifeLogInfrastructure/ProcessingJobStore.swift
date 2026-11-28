import Foundation
import LifeLogDomain

/// 処理ジョブと文字起こしの永続化境界。
/// ProcessingPipeline は onJobUpdate で途中状態を通知するだけなので、
/// 再起動後に DueJobRunner が拾えるよう、保存はこの境界の後ろに置く。
public protocol ProcessingJobStoring: Sendable {
  /// ジョブを ID で upsert する。
  func saveJob(_ job: ProcessingJob) throws
  func loadJobs() throws -> [ProcessingJob]
  /// 要約ジョブの再開に使う文字起こしを保存する。
  func saveTranscript(_ transcript: Transcript) throws
  func loadTranscript(segmentID: UUID) throws -> Transcript?
}

/// ファイル実装。jobs.json（配列）にジョブを、transcripts/<segmentID>.json に
/// 文字起こしを置く。書き込みは原子的（.atomic）に行う。
public final class FileProcessingJobStore: ProcessingJobStoring, @unchecked Sendable {
  private let directory: URL
  private let lock = NSLock()
  private let encoder: JSONEncoder
  private let decoder: JSONDecoder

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

  private var jobsFile: URL { directory.appendingPathComponent("jobs.json") }
  private var transcriptsDirectory: URL {
    directory.appendingPathComponent("transcripts", isDirectory: true)
  }

  public func saveJob(_ job: ProcessingJob) throws {
    lock.lock()
    defer { lock.unlock() }
    var jobs = try loadJobsUnlocked()
    if let index = jobs.firstIndex(where: { $0.id == job.id }) {
      jobs[index] = job
    } else {
      jobs.append(job)
    }
    try write(jobs, to: jobsFile)
  }

  public func loadJobs() throws -> [ProcessingJob] {
    lock.lock()
    defer { lock.unlock() }
    return try loadJobsUnlocked()
  }

  private func loadJobsUnlocked() throws -> [ProcessingJob] {
    guard FileManager.default.fileExists(atPath: jobsFile.path) else { return [] }
    let data = try Data(contentsOf: jobsFile)
    return try decoder.decode([ProcessingJob].self, from: data)
  }

  public func saveTranscript(_ transcript: Transcript) throws {
    lock.lock()
    defer { lock.unlock() }
    let file = transcriptsDirectory
      .appendingPathComponent("\(transcript.segmentID).json")
    try write(transcript, to: file)
  }

  public func loadTranscript(segmentID: UUID) throws -> Transcript? {
    lock.lock()
    defer { lock.unlock() }
    let file = transcriptsDirectory.appendingPathComponent("\(segmentID).json")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    let data = try Data(contentsOf: file)
    return try decoder.decode(Transcript.self, from: data)
  }

  private func write<T: Encodable>(_ value: T, to file: URL) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try encoder.encode(value)
    try data.write(to: file, options: [.atomic])
  }
}
