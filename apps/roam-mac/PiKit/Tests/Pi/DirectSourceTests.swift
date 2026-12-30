// Saved direct connections: immediate restoration, one sign-in per origin, and no link or ambiguous store in a
// listing. User defaults are the test's own. No Pi is contacted.

import Foundation
import Testing

@testable import PiKit

@Suite @MainActor struct DirectSourceTests {
	@Test func onlyTheOriginAndStoreAreKeptAndTheListingIsReadyBeforeRefresh() throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let entry = DirectEntry(origin: "https://studio.example:9443", storeID: UUID())
		let id = Pi.ID.direct(storeID: entry.storeID)
		#expect(source.listing == .loaded([]))
		source.add(entry)
		let data = try #require(saved.defaults.data(forKey: DirectSource.entriesKey))
		let stored = try JSONSerialization.jsonObject(with: data) as? [[String: String]]
		#expect(stored == [["origin": entry.origin, "storeID": entry.storeID.uuidString]])
		let restored = DirectSource(defaults: saved.defaults)
		#expect(restored.lists(id))
		#expect(!restored.lists(.defaultPi))
		#expect(!restored.lists(.radius(gateway: entry.origin, organization: "org", server: "studio")))
		#expect(
			restored.listing
				== .loaded([
					Pi(
						id: id, name: entry.origin, state: .unknown,
						routes: [.direct(origin: entry.origin, storeID: entry.storeID)])
				]))
	}

	@Test func replacingChangesTheIdentityAndRemovingThePreviousOneLeavesItsReplacement() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: "https://studio.example", storeID: UUID())
		let other = DirectEntry(origin: "https://studio.example:8443", storeID: UUID())
		let new = DirectEntry(origin: old.origin, storeID: UUID())
		source.add(old)
		source.add(other)
		let reader = DirectSource(defaults: saved.defaults)
		#expect(reader.entries == [old, other])
		source.add(new)
		source.remove(old.storeID)
		#expect(source.entries == [new, other])
		await reader.refresh()
		#expect(reader.entries == [new, other])
		source.remove(new.storeID)
		#expect(DirectSource(defaults: saved.defaults).entries == [other])
	}

	@Test func addingRejectsLinksAndCannotMoveAStoreToAnotherOrigin() throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let entry = DirectEntry(origin: "https://studio.example", storeID: UUID())
		source.add(entry)
		source.add(DirectEntry(origin: "https://other.example", storeID: entry.storeID))
		source.add(DirectEntry(origin: "https://studio.example/_pi-roam/sign-in/link/#user.secret", storeID: UUID()))
		#expect(source.entries == [entry])
		let data = try #require(saved.defaults.data(forKey: DirectSource.entriesKey))
		#expect(!String(decoding: data, as: UTF8.self).contains("secret"))
	}

	@Test func malformedAndAmbiguousSavedEntriesCannotOpenAStore() async throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let valid = DirectEntry(origin: "https://studio.example", storeID: UUID())
		let repeated = UUID()
		let entries = [
			valid,
			DirectEntry(origin: "http://127.0.0.1:8799", storeID: UUID()),
			DirectEntry(origin: "HTTPS://UNEXPECTED.example:443", storeID: UUID()),
			DirectEntry(origin: "https://pi.example/?token=secret", storeID: UUID()),
			DirectEntry(origin: "https://pi.example#secret", storeID: UUID()),
			DirectEntry(origin: "https://zero.example", storeID: DirectEntry.zero),
			DirectEntry(origin: "https://one.example", storeID: repeated),
			DirectEntry(origin: "https://two.example", storeID: repeated),
			DirectEntry(origin: "https://duplicate.example", storeID: UUID()),
			DirectEntry(origin: "https://duplicate.example", storeID: UUID()),
		]
		saved.defaults.set(try JSONEncoder().encode(entries), forKey: DirectSource.entriesKey)
		let source = DirectSource(defaults: saved.defaults)
		#expect(source.entries == [valid])
		saved.defaults.set(Data("not JSON".utf8), forKey: DirectSource.entriesKey)
		await source.refresh()
		#expect(source.entries.isEmpty)
	}
}

extension OnScreen {
	@Suite @MainActor struct DirectDirectoryTests {
		@Test func directConnectionsAreSeparateFromThisMacAndHaveNoLocalStart() throws {
			let saved = TestDefaults()
			defer { saved.done() }
			let local = try StandInRuntime()
			defer { local.done() }
			let starts = local.localPis()
			let source = DirectSource(defaults: saved.defaults)
			let thisMac = StandInSource(.loaded([.standIn("default")]))
			let directory = PiDirectory(sources: [thisMac, source], localPis: starts)
			#expect(directory.direct === source)
			let entry = DirectEntry(origin: "https://pi.example", storeID: UUID())
			let id = Pi.ID.direct(storeID: entry.storeID)
			source.add(entry)
			let direct = try #require(directory.pi(id))
			#expect(directory.pis(of: source) == [direct])
			#expect(directory.onHere.map(\.id) == [.defaultPi])
			#expect(starts.start(of: id) == nil)
			#expect(id.command == nil)
			source.remove(entry.storeID)
			#expect(directory.pi(id) == nil)
		}
	}
}
