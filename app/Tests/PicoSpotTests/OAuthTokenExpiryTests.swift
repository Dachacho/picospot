import Foundation
import Testing
@testable import PicoSpot

@Suite struct OAuthTokenExpiryTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func nilExpiryNeedsRefresh() {
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: nil, now: now))
    }

    @Test func tokenOutsideLeewayDoesNotNeedRefresh() {
        let expiresAt = now.addingTimeInterval(121)
        #expect(!OAuthPKCEClient.needsRefresh(expiresAt: expiresAt, now: now))
    }

    @Test func tokenExactlyAtLeewayBoundaryNeedsRefresh() {
        let expiresAt = now.addingTimeInterval(120)
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: expiresAt, now: now))
    }

    @Test func tokenInsideLeewayNeedsRefresh() {
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: now.addingTimeInterval(119.999), now: now))
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: now.addingTimeInterval(60), now: now))
    }

    @Test func expiredTokenNeedsRefresh() {
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: now.addingTimeInterval(-1), now: now))
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: now, now: now))
    }

    @Test func customLeewayIsRespected() {
        let expiresAt = now.addingTimeInterval(60)
        #expect(!OAuthPKCEClient.needsRefresh(expiresAt: expiresAt, now: now, leeway: 30))
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: expiresAt, now: now, leeway: 60))
        #expect(OAuthPKCEClient.needsRefresh(expiresAt: expiresAt, now: now, leeway: 300))
    }
}
