// A direct connection opens the saved HTTPS origin in the store used when pairing. The page checks the kept sign-in;
// only the person, with another link, can replace it. No command channel, Radius grant or background requests.

import Foundation

/// A direct connection needs a new link from the person.
struct DirectSignInRequired: Error {}

/// How a window reaches a Pi added directly.
struct DirectConnection: PiConnection, Sendable {
	let storeID: UUID
	private let address: URL?

	init(entry: DirectEntry) {
		address = entry.validatedOrigin
		// A restored identity alone (presumedRoute) must neither load a page nor reopen a removed store.
		storeID = address == nil ? UUID() : entry.storeID
	}

	var waiting: PiWait { .backingOff(first: .seconds(5), cap: .seconds(60)) }

	func origin() async throws -> URL {
		guard let address else { throw URLError(.badURL) }
		return address
	}

	var canIssueSignInLink: Bool { false }

	func signInLink(for origin: URL) async throws -> URL {
		throw DirectSignInRequired()
	}

	func keepUp() async {}

	func loss(at url: URL, from origin: URL) -> PiLoss? {
		nil
	}
}
