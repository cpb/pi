// Pis the person added directly. The directory can answer a restored window before its first refresh: the listing
// comes from user defaults, never from a request to the Pi. Only the origin and the store's identifier go there;
// the sign-in stays in the store. Signing in again replaces the entry, not the contents of another sign-in's store.
// Store IDs awaiting cleanup are recorded before creating a provisional store or dropping a saved entry. After an
// interrupted write the saved entries win: a store still in that list is never removed.

import Foundation

/// A paired Pi and the website data store made for this sign-in.
struct DirectEntry: Codable, Hashable, Sendable {
	let origin: String
	let storeID: UUID

	/// Only a canonical HTTPS origin, never a link.
	///
	/// WebKit refuses a zero store identifier with an exception.
	var validatedOrigin: URL? {
		guard storeID != Self.zero, DirectLink.canonicalOrigin(origin) == origin else { return nil }
		return URL(string: origin)
	}

	static let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
}

/// The last result a window observed for one pairing, never saved.
///
/// Only native loads, sign-in checks and the page's ready handshake tell us anything: the app neither probes
/// idle Pis nor sees the page's socket reconnect.
@MainActor
@Observable
final class DirectHealth {
	private(set) var state = Pi.State.unknown
	@ObservationIgnored private var started = 0
	@ObservationIgnored private var latest = 0

	/// Number loads across all windows: an old load timing out must not undo another window's newer answer.
	func begin() -> Int {
		started += 1
		return started
	}

	/// Only a result advances the listing, never the start of a load or a window going away.
	func report(_ state: Pi.State, load: Int) {
		guard load >= latest else { return }
		latest = load
		self.state = state
	}
}

/// The person's saved direct connections, one per origin.
@MainActor
@Observable
final class DirectSource: PiSource {
	var title: String { String(localized: "Direct Connections", bundle: .module) }
	private(set) var entries: [DirectEntry] {
		didSet {
			guard entries != oldValue else { return }
			let kept = Set(entries)
			health = health.filter { kept.contains($0.key) }
		}
	}
	private var health: [DirectEntry: DirectHealth] = [:]
	@ObservationIgnored private let defaults: UserDefaults
	static let entriesKey = "directConnections"
	static let pendingKey = "directStoresAwaitingRemoval"
	@ObservationIgnored private let deleteStore: @MainActor (UUID) async -> Bool
	@ObservationIgnored private var deleting = Set<UUID>()
	@ObservationIgnored private let interrupted: Set<UUID>

	init(
		defaults: UserDefaults = .standard,
		deleteStore: @escaping @MainActor (UUID) async -> Bool = DirectPairing.forget
	) {
		self.defaults = defaults
		self.deleteStore = deleteStore
		let saved = Self.read(defaults)
		entries = saved
		// Take the snapshot before this launch can start pairing a new store.
		interrupted = Self.pending(in: defaults).subtracting(saved.map(\.storeID))
	}

	var listing: PiListing {
		.loaded(
			entries.map { entry in
				Pi(
					id: .direct(storeID: entry.storeID), name: entry.origin, state: health[entry]?.state ?? .unknown,
					routes: [.direct(origin: entry.origin, storeID: entry.storeID)])
			})
	}

	/// A window reports only to its own pairing: on removal even a late result updates no listed Pi.
	func health(for route: Pi.Route) -> DirectHealth? {
		guard case .direct(let origin, let storeID) = route else { return nil }
		let entry = DirectEntry(origin: origin, storeID: storeID)
		guard entries.contains(entry) else { return nil }
		if let current = health[entry] { return current }
		let current = DirectHealth()
		health[entry] = current
		return current
	}

	func lists(_ id: Pi.ID) -> Bool {
		if case .direct = id { true } else { false }
	}

	func refresh() async {
		entries = Self.read(defaults)
	}

	/// Saves a fresh pairing, replacing a previous one at this origin in place.
	///
	/// A store never changes origins.
	func add(_ entry: DirectEntry) {
		guard entry.validatedOrigin != nil, !deleting.contains(entry.storeID),
			!entries.contains(where: { $0.storeID == entry.storeID })
		else { return }
		var updated = entries
		if let index = updated.firstIndex(where: { $0.origin == entry.origin }) {
			updated[index] = entry
		} else {
			updated.append(entry)
		}
		save(updated)
	}

	/// Forgets this pairing only: a replacement at the same origin has another store.
	func remove(_ storeID: UUID) {
		save(entries.filter { $0.storeID != storeID })
	}

	private func save(_ updated: [DirectEntry]) {
		guard updated != entries, let data = try? JSONEncoder().encode(updated) else { return }
		let live = Set(updated.map(\.storeID))
		let removed = Set(entries.map(\.storeID)).subtracting(live)
		if !removed.isEmpty { pending.formUnion(removed) }
		defaults.set(data, forKey: Self.entriesKey)
		entries = updated
		pending.subtract(live)
	}

	/// Records a provisional store before WebKit can put anything in it, until add or successful cleanup.
	func reserveStore() -> UUID {
		let id = UUID()
		pending.insert(id)
		return id
	}

	/// Retries only this source's unfinished work from before launch, never a pairing now under way.
	func resumeCleanup() async {
		pending.subtract(entries.map(\.storeID))
		for id in interrupted { await forget(id) }
	}

	/// Forgets only a store already marked for removal, retaining that mark if WebKit couldn't remove it.
	func forget(_ id: UUID) async {
		// Check the stored list too: an unreadable list or ambiguous entry is not proof the store is unused.
		guard pending.contains(id), !entries.contains(where: { $0.storeID == id }),
			let saved = Self.stored(defaults), !saved.contains(where: { $0.storeID == id }),
			deleting.insert(id).inserted
		else { return }
		defer { deleting.remove(id) }
		if await deleteStore(id) { pending.remove(id) }
	}

	private var pending: Set<UUID> {
		get { Self.pending(in: defaults) }
		set {
			if newValue.isEmpty {
				defaults.removeObject(forKey: Self.pendingKey)
			} else {
				defaults.set(newValue.map(\.uuidString), forKey: Self.pendingKey)
			}
		}
	}

	private static func pending(in defaults: UserDefaults) -> Set<UUID> {
		let ids = defaults.stringArray(forKey: pendingKey) ?? []
		return Set(ids.compactMap(UUID.init(uuidString:))).subtracting([DirectEntry.zero])
	}

	private static func stored(_ defaults: UserDefaults) -> [DirectEntry]? {
		guard let value = defaults.object(forKey: entriesKey) else { return [] }
		guard let data = value as? Data else { return nil }
		return try? JSONDecoder().decode([DirectEntry].self, from: data)
	}

	/// User defaults are a trust boundary: never guess which sign-in to use for a repeated store or origin.
	private static func read(_ defaults: UserDefaults) -> [DirectEntry] {
		guard let saved = stored(defaults) else { return [] }
		let stores = Dictionary(grouping: saved, by: \.storeID)
		let origins = Dictionary(grouping: saved, by: \.origin)
		return saved.filter { entry in
			stores[entry.storeID]?.count == 1 && origins[entry.origin]?.count == 1 && entry.validatedOrigin != nil
		}
	}
}
