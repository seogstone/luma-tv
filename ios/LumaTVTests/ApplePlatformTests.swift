#if os(iOS) && !SWIFT_PACKAGE
import AVFoundation
import Security
import XCTest
@testable import LumaTV

final class ApplePlatformTests: XCTestCase {
    func testDeviceOnlyStorageAndSignOut() throws {
        let account = "test-" + UUID().uuidString
        let vault = Keychain(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: try XCTUnwrap(Bundle.main.bundleIdentifier) + ".library",
            kSecAttrAccount as String: account
        ]
        defer { SecItemDelete(query as CFDictionary) }
        var state = try vault.read()
        XCTAssertNil(state.service)
        state.service = try Service(kind: .playlist, address: "https://authorised.invalid/list")
        state.selection = .local
        try vault.write(state)
        let stored = try vault.read()
        XCTAssertEqual(stored.installation, state.installation)
        XCTAssertEqual(stored.service, state.service)

        var request = query
        request[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(request as CFDictionary, &result), errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

        state.remove(.local)
        try vault.write(state)
        XCTAssertNil(try vault.read().service)
    }

    func testBundledSampleDecodesWithAVFoundation() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Sample", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        XCTAssertTrue(playable)
        XCTAssertGreaterThan(duration.seconds, 9)
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))
        XCTAssertEqual(frame.image.width, 768)
        XCTAssertEqual(frame.image.height, 432)
    }
}
#endif
