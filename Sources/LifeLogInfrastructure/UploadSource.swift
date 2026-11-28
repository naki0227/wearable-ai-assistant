import Foundation

/// アップロードする中身。resumable upload はチャンク単位で送るので、
/// 中身全体ではなく「どこから何バイト」を読めればよい。
///
/// ファイルを丸ごとメモリに載せないため、および background URLSession
/// （ファイルからのアップロードしか受け付けない）へ移れるようにするための境界。
public protocol UploadSource: Sendable {
  /// 中身の総バイト数。アップロード開始時に Drive へ申告する値。
  var byteCount: Int { get }
  /// offset から length バイトを読む。読めたバイト数が length に満たない場合は
  /// 中身が途中で変わったとみなし、`DriveUploadError.sourceChanged` を投げる。
  func read(offset: Int, length: Int) throws -> Data
}

/// メモリ上のデータ。manifest のような小さな中身とテスト用。
public struct DataUploadSource: UploadSource {
  private let data: Data

  public init(_ data: Data) {
    self.data = data
  }

  public var byteCount: Int { data.count }

  public func read(offset: Int, length: Int) throws -> Data {
    guard offset >= 0, length >= 0, offset + length <= data.count else {
      throw DriveUploadError.sourceChanged
    }
    let start = data.startIndex + offset
    return data.subdata(in: start..<(start + length))
  }
}

/// ローカルファイル。必要な範囲だけを FileHandle で読む。
///
/// サイズは作成時に固定する。アップロード中にファイルが伸び縮みすると、
/// Drive へ申告した総バイト数と中身が食い違うため、読めた量が足りなければ失敗にする。
/// 呼び出しのたびに開いて閉じるので、状態を持たず、どのスレッドから呼んでもよい。
public struct FileUploadSource: UploadSource {
  public let fileURL: URL
  public let byteCount: Int

  public init(fileURL: URL) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    guard let size = (attributes[.size] as? NSNumber)?.intValue else {
      throw DriveUploadError.sourceChanged
    }
    self.fileURL = fileURL
    self.byteCount = size
  }

  public func read(offset: Int, length: Int) throws -> Data {
    guard offset >= 0, length >= 0, offset + length <= byteCount else {
      throw DriveUploadError.sourceChanged
    }
    if length == 0 {
      return Data()
    }
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    let chunk = try handle.read(upToCount: length) ?? Data()
    guard chunk.count == length else {
      throw DriveUploadError.sourceChanged
    }
    return chunk
  }
}
