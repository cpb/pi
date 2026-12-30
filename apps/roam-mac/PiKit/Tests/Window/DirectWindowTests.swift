// A direct window checks the saved session, but cannot replace it itself. The checks use a stand-in page; the
// restoration and removal test needs a window to see SwiftUI actually release each store's web view.

import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
import WebKit

@testable import PiKit

@Suite(.timeLimit(.minutes(1))) @MainActor struct DirectWindowTests {
	/// A window using the real direct connection and a stand-in for its sign-in document.
	///
	/// No network requests.
	private func opening(
		_ pi: StandInPi, in source: DirectSource? = nil, _ body: (PageModel, StandInView) async throws -> Void
	) async throws {
		let route = Pi.Route.direct(origin: pi.origin.absoluteString, storeID: pi.store)
		let (connection, storeID) = route.connection()
		let page = StandInPage()
		let outbox = BridgeOutbox()
		outbox.page = page
		outbox.update(SafeAreas())
		let model = PageModel(WindowMachine(), connection: connection, storeID: storeID, outbox: outbox)
		let view = StandInView(pi)
		model.attach(view)
		model.direct = source?.health(for: route)
		let run = Task { await model.run() }
		var failure: (any Error)?
		do {
			try await until("the sign-in document asked for") { view.loads == ["open /_pi-roam/signed-in"] }
			try await body(model, view)
		} catch { failure = error }
		run.cancel()
		await run.value
		if let failure { throw failure }
	}

	/// Opens the sign-in document and starts checking the kept sign-in.
	private func checking(
		_ pi: StandInPi, in source: DirectSource? = nil, _ body: (PageModel, StandInView) async throws -> Void
	) async throws {
		try await opening(pi, in: source) { model, view in
			view.address = PageRoute.signInDocument(on: pi.origin)
			model.committed()
			model.finished()
			try await body(model, view)
		}
	}

	@Test func theDirectoryFollowsTheDirectPageThroughAnOfflineReloadAndRecovery() async throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let directory = PiDirectory(sources: [source])
		let pi = StandInPi(origin: URL(string: "https://pi.example")!)
		pi.stored = "accepted"
		pi.accepted = ["accepted"]
		let id = Pi.ID.direct(storeID: pi.store)
		source.add(DirectEntry(origin: pi.origin.absoluteString, storeID: pi.store))
		try await opening(pi, in: source) { model, view in
			// The origin is known and the request has started, but nothing has answered.
			#expect(directory.pi(id)?.state == .unknown)
			view.address = PageRoute.signInDocument(on: pi.origin)
			model.committed()
			model.finished()
			try await until("the root asked for") { view.loads.last == "load /" }
			#expect(directory.pi(id)?.state == .running)
			view.address = URL(string: "https://pi.example/")
			model.committed()
			model.finished()
			let hello = try #require(model.state.latestHello)
			model.take(.ready(sequence: hello))
			#expect(model.state.isShown)
			await source.refresh()
			#expect(directory.pis(of: source).first?.state == .running)
			#expect(DirectSource(defaults: saved.defaults).listing.pis.first?.state == .unknown)

			model.reload()
			#expect(view.loads.last == "reload")
			model.navigationStarted()
			model.failed(.beforeCommit(URLError(.notConnectedToInternet)))
			#expect(model.state == .waitingForPi)
			#expect(directory.pi(id)?.state == .notAnswering)
			model.reload()
			try await until("another sign-in request") { view.loads.last == "open /_pi-roam/signed-in" }
			model.take(.ready(sequence: hello))
			await source.refresh()
			#expect(directory.pi(id)?.state == .notAnswering)

			view.address = PageRoute.signInDocument(on: pi.origin)
			model.committed()
			model.finished()
			try await until("the root asked for again") { view.loads.last == "load /" }
			view.address = URL(string: "https://pi.example/")
			model.committed()
			model.finished()
			let fresh = try #require(model.state.latestHello)
			model.take(.ready(sequence: fresh))
			#expect(model.state.isShown)
			#expect(directory.pi(id)?.state == .running)
			#expect(pi.checks == ["accepted", "accepted"])
		}
	}

	@Test func aLateFailureCannotUndoAnotherWindowsAnswerOrChangeAReplacement() async throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let pi = StandInPi(origin: URL(string: "https://pi.example")!)
		pi.stored = "accepted"
		pi.accepted = ["accepted"]
		let original = DirectEntry(origin: pi.origin.absoluteString, storeID: pi.store)
		source.add(original)
		try await opening(pi, in: source) { older, _ in
			try await checking(pi, in: source) { newer, view in
				try await until("the root asked for") { view.loads.last == "load /" }
				view.address = URL(string: "https://pi.example/")
				newer.committed()
				newer.finished()
				let first = try #require(newer.state.latestHello)
				newer.take(.ready(sequence: first))
				#expect(source.listing.pis.first?.state == .running)
				older.failed(.beforeCommit(URLError(.timedOut)))
				#expect(older.state == .waitingForPi)
				#expect(source.listing.pis.first?.state == .running)
				older.reload()
				try await until("the older window asking again") { older.state.origin != nil }
				older.failed(.beforeCommit(URLError(.cannotConnectToHost)))
				#expect(older.state.trouble == .unreachable)
				#expect(source.listing.pis.first?.state == .notAnswering)

				// Only a fresh load with the latest hello restores green, not the saved address or a stale ready.
				newer.reload()
				newer.navigationStarted()
				newer.committed()
				newer.finished()
				let hello = try #require(newer.state.latestHello)
				newer.take(.ready(sequence: first))
				#expect(source.listing.pis.first?.state == .notAnswering)
				newer.take(.ready(sequence: hello))
				#expect(source.listing.pis.first?.state == .running)

				let replacement = DirectEntry(origin: original.origin, storeID: UUID())
				source.add(replacement)
				newer.navigationStarted()
				newer.failed(.beforeCommit(URLError(.networkConnectionLost)))
				#expect(source.listing.pis.first?.id == .direct(storeID: replacement.storeID))
				#expect(source.listing.pis.first?.state == .unknown)
			}
		}
	}

	@Test(arguments: [nil, "revoked"] as [String?])
	func aMissingOrRefusedSessionSignsOutWithoutRedeemingOrRetrying(_ stored: String?) async throws {
		let pi = StandInPi(origin: URL(string: "https://pi.example")!)
		pi.stored = stored
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		source.add(DirectEntry(origin: pi.origin.absoluteString, storeID: pi.store))
		try await checking(pi, in: source) { model, view in
			try await until("signed out") { model.state == .signedOut(origin: pi.origin) }
			#expect(source.listing.pis.first?.state == .running)
			#expect(!model.state.isLoading && model.state.reload == nil)
			#expect(!model.machine.canIssueSignInLink)
			#expect(view.scripts == 1)
			#expect(pi.checks == (stored.map { [$0] } ?? []))
			#expect(pi.posts == 0)
			#expect(!view.shown.contains(.waitingForPi))
			model.signIn()
			#expect(model.state == .signedOut(origin: pi.origin))
		}
	}

	@Test func aValidSessionLoadsThePageAndThePageCanSignItOut() async throws {
		let pi = StandInPi(origin: URL(string: "https://pi.example")!)
		pi.stored = "accepted"
		pi.accepted = ["accepted"]
		try await checking(pi) { model, view in
			try await until("the root asked for") { view.loads.last == "load /" }
			#expect(pi.checks == ["accepted"] && pi.posts == 0)
			view.address = URL(string: "https://pi.example/")
			model.committed()
			model.finished()
			let hello = try #require(model.state.latestHello)
			model.take(.ready(sequence: hello))
			#expect(model.state.isShown)
			model.take(.signedOut(sequence: hello))
			#expect(model.state == .signedOut(origin: pi.origin))
			#expect(!model.machine.canIssueSignInLink)
		}
	}

	@Test func aFailedCheckWaitsForTheServerInsteadOfAskingForAnotherLink() async throws {
		let pi = StandInPi(origin: URL(string: "https://pi.example")!)
		pi.answers = false
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		source.add(DirectEntry(origin: pi.origin.absoluteString, storeID: pi.store))
		try await checking(pi, in: source) { model, _ in
			try await until("waiting for the Pi") { model.state == .waitingForPi }
			#expect(model.state.reload == .askAgain)
			#expect(source.listing.pis.first?.state == .notAnswering)
			let id = Pi.ID.direct(storeID: pi.store)
			let remote = Pi(id: id, name: "https://pi.example", state: .unknown, routes: [])
			let directory = PiDirectory(sources: [StandInSource(.loaded([remote]))])
			#expect(NamedPiLine(id, in: directory) == .notAnswering(name: "https://pi.example"))
		}
	}
}

extension OnScreen {
	@Suite @MainActor struct DirectWindowSelectionTests {
		@Test func restoringReplacingAndForgettingDoNotLeaveAWindowOnAnOldStore() async throws {
			_ = NSApplication.shared
			let local = try TestPi()
			defer { local.close() }
			let fallback = Pi(
				id: .defaultPi, name: "default", state: .running,
				routes: [.socket(dataDirectory: local.dataDirectory)])
			// A socket of the test's own that never answers. The page need not load to observe its store.
			let (socket, port) = try Loopback.listening()
			defer { Darwin.close(socket) }
			let original = DirectEntry(origin: "https://127.0.0.1:\(port)", storeID: UUID())
			let replacement = DirectEntry(origin: original.origin, storeID: UUID())
			let suite = UUID().uuidString
			let defaults = try #require(UserDefaults(suiteName: suite))
			defer { defaults.removePersistentDomain(forName: suite) }
			DirectSource(defaults: defaults).add(original)
			let direct = DirectSource(defaults: defaults)
			let directory = PiDirectory(sources: [StandInSource(.loaded([fallback])), direct])
			#expect(NamedPiLine(.local(name: "dev"), in: PiDirectory(sources: [direct])) == nil)
			let windows = OpenWindows()
			let saved = try JSONEncoder().encode(PiWindow.Value(pi: .direct(storeID: original.storeID)))
			let scene = PiWindowTests.Scene(try JSONDecoder().decode(PiWindow.Value.self, from: saved))
			let window = NSWindow(
				contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
				styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
			window.isReleasedWhenClosed = false
			window.contentViewController = NSHostingController(
				rootView: PiWindowTests.Host(scene: scene).environment(directory).environment(windows))
			window.orderBack(nil)
			var failure: (any Error)?
			do {
				try await until("the restored page in the saved store") {
					window.contentView?.anyWebView?.configuration.websiteDataStore.identifier == original.storeID
				}
				weak var page = window.contentView?.anyWebView
				direct.add(replacement)
				scene.value.pi = .direct(storeID: replacement.storeID)
				try await until("the switcher's explicit pick wins and the old page is released") {
					page == nil
						&& window.contentView?.anyWebView?.configuration.websiteDataStore.identifier
							== replacement.storeID
				}
				page = window.contentView?.anyWebView
				direct.remove(replacement.storeID)
				try await until("the forgotten page gone and the window showing the default Pi") {
					page == nil && scene.value.pi == .defaultPi && windows.values == [scene.value]
						&& window.contentView?.anyWebView?.url?.port == local.port
				}
				page = window.contentView?.anyWebView
				scene.value.pi = .direct(storeID: original.storeID)
				try await until("a stale pick also returns to the default Pi") { scene.value.pi == .defaultPi }
				#expect(page != nil && page === window.contentView?.anyWebView)
			} catch { failure = error }
			window.close()
			window.contentViewController = nil
			await DirectPairing.forget(original.storeID)
			await DirectPairing.forget(replacement.storeID)
			try await local.removeStore()
			if let failure { throw failure }
		}
	}
}
