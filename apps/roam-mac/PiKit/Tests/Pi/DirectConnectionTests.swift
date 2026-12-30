// A direct route gives only its paired store and origin, never another sign-in. An identity restored without the
// source's route can open neither the old store nor a page. No requests or WebKit.

import Foundation
import Testing

@testable import PiKit

@Suite(.timeLimit(.minutes(1))) struct DirectConnectionTests {
	@Test func aDirectRouteReusesItsStoreButCannotIssueASignInLink() async throws {
		let store = UUID()
		let route = Pi.Route.direct(origin: "https://studio.example:8443", storeID: store)
		let (connection, storeID) = route.connection()
		#expect(storeID == store)
		let origin = try await connection.origin()
		#expect(origin.absoluteString == "https://studio.example:8443")
		#expect(connection.waiting == .backingOff(first: .seconds(5), cap: .seconds(60)))
		#expect(!connection.canIssueSignInLink)
		await #expect(throws: DirectSignInRequired.self) { try await connection.signInLink(for: origin) }
		#expect(connection.loss(at: URL(string: "https://gateway.example/pi/forward")!, from: origin) == nil)
		await connection.keepUp()
	}

	@Test func theStoredIdentityAloneCanOpenNeitherAPageNorThePairedStore() async throws {
		let store = UUID()
		let id = Pi.ID.direct(storeID: store)
		let data = try JSONEncoder().encode(id)
		let stored = try JSONSerialization.jsonObject(with: data) as? [String: [String: String]]
		#expect(stored == ["direct": ["storeID": store.uuidString]])
		let restored = try JSONDecoder().decode(Pi.ID.self, from: data)
		#expect(restored == id)
		#expect(restored.presumedRoute() == .direct(origin: "", storeID: store))
		let (connection, storeID) = restored.presumedRoute().connection()
		#expect(storeID != store)
		await #expect(throws: URLError.self) { try await connection.origin() }
	}

	@Test func aBadRouteCannotSupplyAnOriginOrAnInvalidStoreID() async {
		let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
		for route in [
			Pi.Route.direct(origin: "https://studio.example", storeID: zero),
			.direct(origin: "http://studio.example", storeID: UUID()),
			.direct(origin: "https://studio.example/_pi-roam/sign-in/link/#user.secret", storeID: UUID()),
		] {
			let (connection, storeID) = route.connection()
			#expect(storeID != zero)
			await #expect(throws: URLError.self) { try await connection.origin() }
		}
	}
}
