import XCTest

@testable import LifeLogDomain

final class DomainModelTests: XCTestCase {
  func testManifestJSONRoundTripPreservesValues() throws {
    let sessionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let started = Date(timeIntervalSince1970: 1_764_000_000)
    let ended = Date(timeIntervalSince1970: 1_764_000_900)
    let manifest = SessionManifest(
      sessionID: sessionID,
      captureSource: .mock,
      mode: .intervalPhoto,
      startedAtUTC: started,
      endedAtUTC: ended,
      timeZoneIdentifier: "Asia/Tokyo",
      segments: [
        ManifestSegment(
          sequence: 1,
          startOffsetMs: 0,
          durationMs: 300_000,
          artifacts: [
            ManifestArtifact(
              kind: .audio,
              relativePath: "segments/000001/audio.m4a",
              sha256: "abc123",
              sizeBytes: 1024,
              mimeType: "audio/mp4"
            )
          ]
        ),
        ManifestSegment(
          sequence: 2,
          startOffsetMs: 300_000,
          durationMs: 250_000,
          gapReason: "interrupted",
          artifacts: []
        ),
      ],
      sharingApproved: false
    )

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(manifest)

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(SessionManifest.self, from: data)

    XCTAssertEqual(decoded, manifest)
    XCTAssertEqual(decoded.segments.count, 2)
    XCTAssertEqual(decoded.segments[1].gapReason, "interrupted")
    XCTAssertEqual(decoded.captureSource, .mock)
  }

  func testDefaultPolicyDeniesExternalSend() {
    let policy = PermissionPolicy.default
    XCTAssertFalse(policy.externalSendAllowed)
    XCTAssertFalse(policy.captureAllowed)
    XCTAssertFalse(policy.recordingAllowed)
  }

  func testPolicyAllowsChecksModeRequirements() {
    let audioOnly = PermissionPolicy(recordingAllowed: true)
    XCTAssertTrue(audioOnly.allows(mode: .audioOnly))
    XCTAssertFalse(audioOnly.allows(mode: .continuousVideo))

    let full = PermissionPolicy(captureAllowed: true, recordingAllowed: true)
    XCTAssertTrue(full.allows(mode: .continuousVideo))
    XCTAssertFalse(full.externalSendAllowed)
  }

  func testRecordingModeHasExactlyFiveCases() {
    XCTAssertEqual(RecordingMode.allCases.count, 5)
    XCTAssertEqual(
      Set(RecordingMode.allCases),
      [.continuousVideo, .intervalPhoto, .audioOnly, .quickCapture, .phoneOnly]
    )
  }

  func testInvalidManifestJSONThrows() {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    XCTAssertThrowsError(
      try decoder.decode(SessionManifest.self, from: Data("{}".utf8))
    )
  }
}
