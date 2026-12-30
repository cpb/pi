// The one-time sign-in before a direct connection goes into the directory. A new store even for a replacement:
// neither a refused link nor another person's sign-in should touch what the old connection's windows hold.

import Foundation
import OSLog
import WebKit

extension DirectSource {
	/// Returns only what can be saved, once the Pi has accepted the sign-in kept in WebKit.
	func pair(_ link: DirectLink) async throws -> DirectEntry {
		let pairing = DirectPairing(source: self)
		try await pairing.signIn(on: URL(string: link.origin)!) { page in await link.redeem(in: page) }
		return DirectEntry(origin: link.origin, storeID: pairing.storeID)
	}
}

/// Pairs a Pi in the same persistent store its windows will use (PageHost.swift).
@MainActor
struct DirectPairing {
	private let source: DirectSource
	let storeID: UUID

	init(source: DirectSource) {
		self.source = source
		storeID = source.reserveStore()
	}

	enum Failure: LocalizedError, Equatable {
		case refused
		case failed

		var errorDescription: String? {
			switch self {
			case .refused:
				String(
					localized:
						"This device link was refused. It may have expired or already been used. Make a new link and try again.",
					bundle: .module)
			case .failed:
				String(
					localized:
						"Couldn’t sign in. Check the Pi’s address and your connection, then try again with a new device link.",
					bundle: .module)
			}
		}
	}

	/// Opens the Pi's sign-in document in a fresh store, redeems once and checks what the next window will read.
	func signIn(on origin: URL, redeem: (WebPage) async -> Redemption) async throws {
		do {
			try Task.checkCancellation()
			let document = PageRoute.signInDocument(on: origin)
			var configuration = WebPage.Configuration()
			configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: storeID)
			let page = WebPage(configuration: configuration, navigationDecider: SignInDocument(url: document))
			defer { page.stopLoading() }
			try await open(document, in: page)
			try Task.checkCancellation()
			switch await redeem(page) {
			case .kept(let token):
				try Task.checkCancellation()
				guard await PageSignIn.checkKept(on: origin, in: page) == .valid(token) else { throw Failure.failed }
			case .refused: throw Failure.refused
			case .failed: throw Failure.failed
			}
			try Task.checkCancellation()
		} catch {
			await source.forget(storeID)
			try Task.checkCancellation()
			// Never hand a WebKit error (which may include a URL or script details) to the panel.
			throw error as? Failure ?? Failure.failed
		}
	}

	/// Bounds the whole load, not only the wait between bytes.
	///
	/// The scripts have their own timeouts (PageSignIn).
	private func open(_ document: URL, in page: WebPage) async throws {
		let timeout = Task {
			try await Task.sleep(for: CommandChannel.timeout)
			page.stopLoading()
		}
		defer { timeout.cancel() }
		try await withTaskCancellationHandler {
			for try await event in page.load(document) {
				if event == .receivedServerRedirect { throw Failure.failed }
				if event == .finished, page.url == document { return }
			}
			throw Failure.failed
		} onCancel: {
			Task { @MainActor in page.stopLoading() }
		}
	}

	/// Clears site data even while a window still holds the store.
	///
	/// WebKit can remove the store itself only once its last view goes away, which can take a request's timeout
	/// and then the network process's release.
	@discardableResult static func forget(_ storeID: UUID) async -> Bool {
		guard storeID != DirectEntry.zero else { return false }
		// Cleanup must run to completion even on a cancelled pairing task.
		return await Task {
			// The app may have quit just after removal. Don't open (and thus recreate) that store. Only check
			// for this known ID, and never treat a busy store as absent, even if its files aren't visible yet.
			do {
				try await WKWebsiteDataStore.remove(forIdentifier: storeID)
				return true
			} catch {
				if !isBusy(error as NSError), await !WKWebsiteDataStore.allDataStoreIdentifiers.contains(storeID) {
					return true
				}
			}
			let types = WKWebsiteDataStore.allWebsiteDataTypes()
			await WKWebsiteDataStore(forIdentifier: storeID).removeData(ofTypes: types, modifiedSince: .distantPast)
			let deadline = ContinuousClock.now + CommandChannel.timeout + .seconds(2)
			while true {
				do {
					try await WKWebsiteDataStore.remove(forIdentifier: storeID)
					return true
				} catch let error as NSError where isBusy(error) && ContinuousClock.now < deadline {
					try? await Task.sleep(for: .milliseconds(100))
				} catch {
					// A view that outlived the wait could have written again.
					await WKWebsiteDataStore(forIdentifier: storeID).removeData(
						ofTypes: types, modifiedSince: .distantPast)
					Logger.window.error(
						"direct: cleared site data but could not remove the store; retrying next launch")
					return false
				}
			}
		}.value
	}

	private static func isBusy(_ error: NSError) -> Bool {
		error.domain == "WKWebSiteDataStore" && error.code == 1
	}
}

/// Allow only Pi Roam's own unsigned response, not a redirect, an interactive page or a second navigation.
@MainActor
private final class SignInDocument: WebPage.NavigationDeciding {
	let url: URL
	private var requested = false

	init(url: URL) {
		self.url = url
	}

	func decidePolicy(for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences) async
		-> WKNavigationActionPolicy
	{
		guard !requested, action.target?.isMainFrame == true, !action.shouldPerformDownload,
			action.request.url == url
		else { return .cancel }
		requested = true
		preferences.allowsContentJavaScript = false
		return .allow
	}

	func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
		guard let answer = response.response as? HTTPURLResponse, answer.url == url, answer.statusCode == 401,
			answer.mimeType == "text/plain"
		else { return .cancel }
		return .allow
	}
}
