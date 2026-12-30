// The paste boundary: exactly a device link, the same HTTPS origin for confirmation and for the post.

import Foundation
import Testing

@testable import PiKit

@Suite struct DirectLinkTests {
	@Test func onlyTheOriginIsShownAndTheScriptGetsThatSameOrigin() async throws {
		let text = "HTTPS://Pi.Example:443/_pi-roam/sign-in/link/#test-person.test-secret"
		let link = try #require(DirectLink(" \(text)\n"))
		#expect(link.origin == "https://pi.example")
		#expect(String(describing: link) == link.origin)
		#expect(!String(reflecting: link).contains("test-secret"))
		var output = ""
		dump(link, to: &output)
		#expect(!output.contains("test-secret"))

		struct Document: PageSignIn.Evaluator {
			func evaluate(_ script: String, arguments: sending [String: Any]) async throws -> Any? {
				#expect(arguments["origin"] as? String == "https://pi.example")
				#expect(arguments["link"] as? String == "/_pi-roam/sign-in/link/")
				#expect(arguments["token"] as? String == "test-person.test-secret")
				#expect(!script.contains("test-secret"))
				return "refused"
			}
		}
		#expect(await link.redeem(in: Document()) == .refused)
	}

	@Test(arguments: ["https://pi-1.example:8443", "https://192.0.2.5", "https://[2001:db8::1]:9443"])
	func thePersonAndBase64URLSecretAreNotPartOfTheOrigin(_ origin: String) {
		let token = "00000000-0000-7000-8000-000000000001.ABCDEFGHIJ_012345678-Q"
		let text = origin + "/_pi-roam/sign-in/link/#" + token
		#expect(DirectLink(text)?.origin == origin)
		#expect(DirectLink.canonicalOrigin(text) == nil)
		#expect(DirectLink.canonicalOrigin(origin) == origin)
	}

	@Test(arguments: [
		"http://127.0.0.1", "http://pi.example", "https:///", "https://", "//pi.example", "javascript:pi.example",
		"https://@pi.example", "https://user:password@pi.example", "https://pi.example@other.example",
		"https://pi.example%40other.example", "https://pi.example\\@other.example", "https://p%69.example",
		"https://pі.example", "https://pi。example", "https://pi.\nexample", "https://pi.example.",
		"https://pi..example", "https://-pi.example", "https://pi-.example", "https://127.1", "https://0x7f000001",
		"https://pi.example:", "https://pi.example:0", "https://pi.example:65536",
		"https://pi.example:99999999999999999999",
		"https://pi.example/", "https://pi.example?", "https://pi.example#", "https://pi.example/path",
	])
	func onlyBareHTTPSOriginsAreAccepted(_ text: String) {
		#expect(DirectLink.canonicalOrigin(text) == nil)
		#expect(DirectLink(text + "/_pi-roam/sign-in/link/#test-person.test-secret") == nil)
	}

	@Test(arguments: [
		"/", "/_pi-roam/sign-in/owner/#a.b", "/_pi-roam/sign-in/radius/#a.b", "/_pi-roam/sign-in/invite/#a.b",
		"/_p4/sign-in/link/#a.b", "/_pi-roam/sign-in/link#a.b", "/_pi-roam/sign-in/%6cink/#a.b",
		"/../_pi-roam/sign-in/link/#a.b", "/_pi-roam/sign-in/link/?#a.b", "/_pi-roam/sign-in/link/?next=/#a.b",
		"/_pi-roam/sign-in/link/", "/_pi-roam/sign-in/link/#", "/_pi-roam/sign-in/link/#a",
		"/_pi-roam/sign-in/link/#.b", "/_pi-roam/sign-in/link/#a.", "/_pi-roam/sign-in/link/#a.b.c",
		"/_pi-roam/sign-in/link/#a.b/", "/_pi-roam/sign-in/link/#a.%62", "/_pi-roam/sign-in/link/#a.b?next=1",
		"/_pi-roam/sign-in/link/#a.b#c", "/_pi-roam/sign-in/link/#a. b", "/_pi-roam/sign-in/link/#a.b\nmore",
	])
	func noOtherPathParametersOrMalformedToken(_ suffix: String) {
		#expect(DirectLink("https://pi.example" + suffix) == nil)
	}
}
