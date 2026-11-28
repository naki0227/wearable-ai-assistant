// 参照実装: Meta Wearables DAT iOS SDK 1.1.0 を CaptureAdapter 境界へ接続する実アダプタの雛形。
//
// 注意（未検証）:
// - このファイルは SwiftPM パッケージのビルド対象に含まれず、CI でもコンパイルしていない。
// - API 呼び出しは 2026-11-28 に公式リポジトリ meta/meta-wearables-dat-ios の
//   samples/CameraAccess を実読して写した（調査: docs/research/meta-dat-sdk.md）。
// - Xcode プロジェクト作成時に実 SDK でコンパイル確認し、フレーム受け取りの
//   Publisher の正確な型・名前を VideoCaptureHandler と突き合わせて確定すること。
// - 前提: Info.plist の MWDAT 設定（AppLinkURLScheme 等）と Developer Mode、
//   Wearables Developer Center へのアプリ登録（本人の作業）。
//
// import MWDATCore
// import MWDATCamera
//
// final class MetaDATCaptureAdapter: CaptureAdapter {
//   private let wearables: WearablesInterface = Wearables.shared
//   private var session: DeviceSession?
//   private var camera: Camera?
//   private var handlers: [(CaptureEvent) -> Void] = []
//
//   // 登録: アプリ未登録なら startRegistration() で Meta AI を開く（URL コールバックは
//   // Wearables.handleUrl で処理する）。registrationStateStream() で .registered を待つ。
//
//   // 接続（セッション開始）:
//   //   let selector = AutoDeviceSelector(wearables: wearables)
//   //   let session = try wearables.createSession(deviceSelector: selector)  // 未登録時は DeviceSessionError.notRegistered
//   //   try session.start()
//
//   // ストリーム開始: 権限を確認してから addCamera する。
//   //   guard try await wearables.checkPermissionStatus(.camera) == .granted else {
//   //     // requestPermission は Meta AI 遷移を伴う場合があるため、UI で確認を挟む
//   //     _ = try await wearables.requestPermission(.camera)
//   //   }
//   //   let config = StreamConfiguration(videoCodec: .hvc1, resolution: .low, frameRate: 24)
//   //   let camera = try session.addCamera(config: config)
//   //   camera.stream.start()
//   //   失敗理由は StreamError.thermalHot / .batteryLow / .peakPowerLimit を
//   //   CaptureEvent.streamFailed / gapReason へ写像する。
//
//   // 写真: stream.capturePhoto(format: .jpeg)
//   // 停止: camera.stop()（セッションは維持）、終了: session.stop()
//   // フレーム: VideoCaptureHandler 相当の購読をここへ接続する（型は実 SDK で確定）。
// }
