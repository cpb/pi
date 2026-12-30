// Recreate the source at each quit boundary. The test's own defaults and a recorder instead of WebKit: no real
// stores are opened or removed.

import Foundation
import Testing

@testable import PiKit

@Suite @MainActor struct DirectCleanupTests {
	@Test func quittingDuringPairingLeavesOnlyThatProvisionalStoreForTheNextLaunch() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let previous = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: "https://studio.example", storeID: UUID())
		previous.add(old)
		let interrupted = DirectPairing(source: previous)
		var deleted: [UUID] = []
		let launch = DirectSource(defaults: saved.defaults) { id in
			deleted.append(id)
			return true
		}
		let active = DirectPairing(source: launch)
		await launch.resumeCleanup()
		#expect(launch.entries == [old])
		#expect(deleted == [interrupted.storeID])
		#expect(saved.defaults.stringArray(forKey: DirectSource.pendingKey) == [active.storeID.uuidString])
	}

	@Test(arguments: [false, true])
	func quittingEitherSideOfTheReplacementWriteAlwaysProtectsTheSavedStore(_ committed: Bool) async throws {
		let saved = TestDefaults()
		defer { saved.done() }
		let previous = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: "https://studio.example", storeID: UUID())
		previous.add(old)
		let new = DirectEntry(origin: old.origin, storeID: previous.reserveStore())
		// Immediately around the entries write both IDs are marked: one retired and one provisional.
		saved.defaults.set([old.storeID.uuidString, new.storeID.uuidString], forKey: DirectSource.pendingKey)
		if committed { saved.defaults.set(try JSONEncoder().encode([new]), forKey: DirectSource.entriesKey) }
		var deleted: [UUID] = []
		let launch = DirectSource(defaults: saved.defaults) { id in
			deleted.append(id)
			return true
		}
		await launch.resumeCleanup()
		#expect(launch.entries == [committed ? new : old])
		#expect(deleted == [committed ? old.storeID : new.storeID])
		#expect(saved.defaults.object(forKey: DirectSource.pendingKey) == nil)
	}

	@Test func replacementAndRemovalSurviveQuitAndFailedCleanupRetriesAtTheFollowingLaunch() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let previous = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: "https://studio.example", storeID: previous.reserveStore())
		previous.add(old)
		let new = DirectEntry(origin: old.origin, storeID: previous.reserveStore())
		previous.add(new)
		#expect(saved.defaults.stringArray(forKey: DirectSource.pendingKey) == [old.storeID.uuidString])
		previous.remove(new.storeID)
		var attempted: [UUID] = []
		let launch = DirectSource(defaults: saved.defaults) { id in
			attempted.append(id)
			return id == old.storeID
		}
		await launch.resumeCleanup()
		#expect(launch.entries.isEmpty)
		#expect(Set(attempted) == [old.storeID, new.storeID])
		#expect(saved.defaults.stringArray(forKey: DirectSource.pendingKey) == [new.storeID.uuidString])
		var deleted: [UUID] = []
		let retry = DirectSource(defaults: saved.defaults) { id in
			deleted.append(id)
			return true
		}
		await retry.resumeCleanup()
		#expect(deleted == [new.storeID])
		#expect(saved.defaults.object(forKey: DirectSource.pendingKey) == nil)
	}

	@Test func unreadableEntriesAndUnmarkedStoresNeverAuthorizeADeletion() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let interrupted = UUID()
		saved.defaults.set([interrupted.uuidString, DirectEntry.zero.uuidString], forKey: DirectSource.pendingKey)
		saved.defaults.set(Data("not JSON".utf8), forKey: DirectSource.entriesKey)
		let launch = DirectSource(defaults: saved.defaults) { _ in
			Issue.record("cannot establish that this store is safe to remove")
			return false
		}
		await launch.resumeCleanup()
		#expect(saved.defaults.stringArray(forKey: DirectSource.pendingKey) == [interrupted.uuidString])
		saved.defaults.removeObject(forKey: DirectSource.entriesKey)
		await launch.forget(UUID())
		await launch.forget(DirectEntry.zero)
	}
}
