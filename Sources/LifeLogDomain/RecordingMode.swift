/// 記録モード。計画書 第6節の5モードに対応する。
public enum RecordingMode: String, Codable, CaseIterable, Sendable {
  /// 連続録画＋音声
  case continuousVideo
  /// 間欠撮影＋連続音声（省電力）
  case intervalPhoto
  /// 音声のみ
  case audioOnly
  /// 写真 / 短い動画 / 音声メモ
  case quickCapture
  /// iPhone 単体・ファイル取り込み
  case phoneOnly
}

/// 記録ソース。グラス・iPhone・取り込み・Mock を区別し、Mock の結果を
/// 実機の結果と混同しないために manifest へ必ず記録する。
public enum CaptureSource: String, Codable, CaseIterable, Sendable {
  case metaGlasses
  case iPhone
  case fileImport
  case mock
}
