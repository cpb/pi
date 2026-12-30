// Pairing on real WebKit, with only synthetic sign-ins on loopback. The paste boundary rejects HTTP; here the
// stand-in supplies the document and the redeem directly (DirectLinkTests checks what a real link posts).

import Foundation
import Testing
import WebKit

@testable import PiKit

@Suite(.serialized, .timeLimit(.minutes(1)), .app) @MainActor struct DirectPairingTests {
	private nonisolated static let unsigned =
		"HTTP/1.1 401 Unauthorized\r\nContent-Type: text/plain\r\nContent-Length: 12\r\nConnection: close\r\n\r\nUnauthorized"

	private nonisolated static let issued =
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 28\r\nConnection: close\r\n\r\n"
		+ #"{"token":"test-sign-in-123"}"#

	@Test func aSecondPageUsesTheKeptSignInAndForgettingClearsItEvenWhileThatPageIsOpen() async throws {
		let pi = try RecordingServer { request in
			if request.hasPrefix("POST /_pi-roam/sign-in/link/ "),
				request.hasSuffix(#"{"token":"test-person.test-secret"}"#)
			{
				return Self.issued
			}
			if request.hasPrefix("GET /_pi-roam/signed-in "),
				request.lowercased().contains("\r\nauthorization: bearer test-sign-in-123\r\n")
			{
				return "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
			}
			return Self.unsigned
		}
		defer { pi.close() }
		let origin = URL(string: "http://127.0.0.1:\(pi.port)")!
		let url = URL(string: "\(origin)/_pi-roam/sign-in/link/#test-person.test-secret")!
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let pairing = DirectPairing(source: source)
		let id = pairing.storeID
		try await pairing.signIn(on: origin) { page in
			#expect(await PageSignIn.checkKept(on: origin, in: page) == .none)
			return await PageSignIn.redeem(url, on: origin, in: page)
		}
		#expect(await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
		let forgetting: Task<Void, Never>
		do {
			var configuration = WebPage.Configuration()
			configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
			let page = WebPage(configuration: configuration)
			for try await _ in page.load(origin.appending(path: TestPi.signedIn)) {}
			#expect(await PageSignIn.checkKept(on: origin, in: page) == .valid("test-sign-in-123"))
			#expect(pi.requests.filter { $0.hasPrefix("POST ") }.count == 1)
			#expect(pi.requests.allSatisfy { !$0.hasPrefix("GET ") || !$0.contains("test-secret") })
			forgetting = Task { await source.forget(id) }
			try await until("the old window's local storage is clear") {
				try await page.callJavaScript("return localStorage.getItem('pi.sign-in') === null") as? Bool == true
			}
		}
		await forgetting.value
		#expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
	}

	@Test(arguments: [DirectPairing.Failure.refused, .failed])
	func aRefusedLinkOrAnInvalidSignInLeavesNoStore(_ failure: DirectPairing.Failure) async throws {
		let pi = try RecordingServer { request in
			guard request.hasPrefix("POST ") else { return Self.unsigned }
			if failure == .failed { return Self.issued }  // Its check will answer 401.
			return "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
		}
		defer { pi.close() }
		let origin = URL(string: "http://127.0.0.1:\(pi.port)")!
		let url = URL(string: "\(origin)/_pi-roam/sign-in/link/#test-person.test-secret")!
		let saved = TestDefaults()
		defer { saved.done() }
		let pairing = DirectPairing(source: DirectSource(defaults: saved.defaults))
		let id = pairing.storeID
		await #expect(throws: failure) {
			try await pairing.signIn(on: origin) { page in
				await PageSignIn.redeem(url, on: origin, in: page)
			}
		}
		#expect(pi.requests.filter { $0.hasPrefix("POST ") }.count == 1)
		#expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
	}

	@Test func theSignInDocumentCannotRedirectThePairing() async throws {
		let other = try RecordingServer { _ in Self.unsigned }
		defer { other.close() }
		let pi = try RecordingServer { _ in
			"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(other.port)/_pi-roam/signed-in\r\n"
				+ "Content-Length: 0\r\nConnection: close\r\n\r\n"
		}
		defer { pi.close() }
		let origin = URL(string: "http://127.0.0.1:\(pi.port)")!
		let saved = TestDefaults()
		defer { saved.done() }
		let pairing = DirectPairing(source: DirectSource(defaults: saved.defaults))
		let id = pairing.storeID
		await #expect(throws: DirectPairing.Failure.failed) {
			try await pairing.signIn(on: origin) { _ in
				Issue.record("tried to redeem after a redirect")
				return .failed
			}
		}
		#expect(other.requests.isEmpty)
		#expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
	}

	@Test func anInterruptedPairingThatNeverOpenedItsStoreLeavesNothingToRetry() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let id = DirectSource(defaults: saved.defaults).reserveStore()
		let launch = DirectSource(defaults: saved.defaults)
		await launch.resumeCleanup()
		#expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
		#expect(saved.defaults.object(forKey: DirectSource.pendingKey) == nil)
	}

	@Test func cancellationWhileOpeningPostsNothingAndRemovesTheStore() async throws {
		let pi = try TestPi()
		defer { pi.close() }
		pi.holdSignInDocument(true)
		let saved = TestDefaults()
		defer { saved.done() }
		let attempt = DirectPairing(source: DirectSource(defaults: saved.defaults))
		let id = attempt.storeID
		let pairing = Task {
			try await attempt.signIn(on: pi.origin) { _ in
				Issue.record("tried to redeem after cancellation")
				return .failed
			}
		}
		try await until("the sign-in document was requested") { pi.pages == [TestPi.signedIn] }
		pairing.cancel()
		await #expect(throws: CancellationError.self) { try await pairing.value }
		#expect(await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(id))
		#expect(saved.defaults.object(forKey: DirectSource.pendingKey) == nil)
	}
}
