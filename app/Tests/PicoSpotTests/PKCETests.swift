import Foundation
import Testing
@testable import PicoSpot

@Suite struct PKCETests {
    // RFC 7636 Appendix B test vector.
    @Test func rfc7636ChallengeVector() {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        #expect(
            OAuthPKCEClient.challenge(for: verifier)
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    @Test func generatedVerifierLengthAndCharset() {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

        let defaultVerifier = OAuthPKCEClient.generateVerifier()
        #expect(defaultVerifier.count == 64)
        #expect(defaultVerifier.allSatisfy { allowed.contains($0) })

        let customVerifier = OAuthPKCEClient.generateVerifier(length: 128)
        #expect(customVerifier.count == 128)
        #expect(customVerifier.allSatisfy { allowed.contains($0) })
    }

    @Test func generatedVerifiersAreUnique() {
        let verifiers = Set((0..<32).map { _ in OAuthPKCEClient.generateVerifier() })
        #expect(verifiers.count == 32)
    }

    @Test func makePKCEProducesConsistentPairAndState() {
        let pair = OAuthPKCEClient.makePKCE()
        #expect(pair.verifier.count == 64)
        #expect(pair.challenge == OAuthPKCEClient.challenge(for: pair.verifier))
        #expect(pair.state.count == 32)
        #expect(pair.state.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })

        let other = OAuthPKCEClient.makePKCE()
        #expect(pair.verifier != other.verifier)
        #expect(pair.state != other.state)
    }

    @Test func authorizationURLQueryParameters() throws {
        let pair = PKCEPair(
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
            challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            state: "test-state-123"
        )
        let url = try #require(OAuthPKCEClient.authorizationURL(clientID: "client-abc", pkce: pair))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )

        #expect(components.scheme == "https")
        #expect(components.host == "accounts.spotify.com")
        #expect(components.path == "/authorize")
        #expect(items["response_type"] == "code")
        #expect(items["client_id"] == "client-abc")
        #expect(items["redirect_uri"] == OAuthPKCEClient.redirectURI)
        #expect(items["redirect_uri"] == "http://127.0.0.1:8898/login")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == pair.challenge)
        #expect(items["state"] == pair.state)
        #expect(items["scope"] == OAuthPKCEClient.scopes.joined(separator: " "))

        let scopes = (items["scope"] ?? "").split(separator: " ").map(String.init)
        #expect(
            Set(scopes) == Set([
                "user-read-playback-state",
                "user-modify-playback-state",
                "user-read-currently-playing",
                "user-read-recently-played",
                "user-library-read",
                "user-library-modify",
                "playlist-read-private",
                "playlist-read-collaborative",
            ])
        )
    }

    @Test func callbackStateIsValidatedBeforeError() throws {
        let wrongState = try #require(URL(string: "http://127.0.0.1:8898/login?error=access_denied&state=wrong"))
        #expect(throws: OAuthError.stateMismatch) {
            try OAuthPKCEClient.authorizationCode(from: wrongState, expectedState: "expected")
        }

        let matchingStateDenied = try #require(
            URL(string: "http://127.0.0.1:8898/login?error=access_denied&state=expected")
        )
        #expect(throws: OAuthError.authorizationDenied("access_denied")) {
            try OAuthPKCEClient.authorizationCode(from: matchingStateDenied, expectedState: "expected")
        }

        let valid = try #require(URL(string: "http://127.0.0.1:8898/login?code=abc&state=expected"))
        #expect(try OAuthPKCEClient.authorizationCode(from: valid, expectedState: "expected") == "abc")

        let missingCode = try #require(URL(string: "http://127.0.0.1:8898/login?state=expected"))
        #expect(throws: OAuthError.missingCode) {
            try OAuthPKCEClient.authorizationCode(from: missingCode, expectedState: "expected")
        }
    }

    @Test func formEncodingSortsKeysAndEncodesValues() {
        let encoded = OAuthPKCEClient.formEncoded([
            "grant_type": "authorization_code",
            "code": "a b+c/d",
            "redirect_uri": "http://127.0.0.1:8898/login",
        ])
        #expect(
            encoded
                == "code=a%20b%2Bc%2Fd&grant_type=authorization_code&redirect_uri=http%3A%2F%2F127.0.0.1%3A8898%2Flogin"
        )
    }
}
