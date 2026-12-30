// The Add Connection panel's steps. Only the secure field and then the pending confirmation hold a device link.
// Nothing reaches its server until the person confirms the exact address and, when needed, the replacement.

import Foundation
import Observation

/// One attempt at adding a Pi, with a fresh paste after a failure.
@MainActor
@Observable
final class DirectConnectionForm {
	enum Step: Equatable {
		case paste
		case confirm(origin: String, replacing: DirectEntry?)
		case connecting
		case closed
	}

	var text = ""
	private(set) var step = Step.paste
	private(set) var error: String?
	@ObservationIgnored private var pending: DirectLink?
	let source: DirectSource

	init(source: DirectSource) {
		self.source = source
	}

	/// Continue: clear the field even on a bad paste, never quoting it in an error.
	func review() {
		guard step == .paste else { return }
		defer { text = "" }
		guard let link = DirectLink(text) else {
			error = String(
				localized: "Paste a complete HTTPS device link, including the part after #.", bundle: .module)
			return
		}
		error = nil
		pending = link
		step = .confirm(origin: link.origin, replacing: entry(at: link.origin))
	}

	func cancel() {
		text = ""
		pending = nil
		step = .closed
	}

	/// Connect or Replace: take the link once.
	///
	/// Only a successful sign-in replaces the old connection.
	func connect(
		pair: @MainActor (DirectLink) async throws -> DirectEntry,
		forget: @MainActor (UUID) async -> Void,
		open: @MainActor (Pi.ID) -> Void
	) async {
		guard case .confirm(let origin, let old) = step, let link = pending else { return }
		pending = nil
		// The person can forget a connection in another menu while the panel is open, even during the exchange.
		guard entry(at: origin) == old else { return changed() }
		step = .connecting
		let added: DirectEntry
		do {
			added = try await pair(link)
		} catch {
			guard step == .connecting else { return }
			// Never display an underlying request error: it may include sensitive text.
			self.error = (error as? DirectPairing.Failure ?? .failed).errorDescription
			step = .paste
			return
		}
		guard step == .connecting, entry(at: origin) == old else {
			await forget(added.storeID)
			if step == .connecting { changed() }
			return
		}
		source.add(added)
		step = .closed
		open(.direct(storeID: added.storeID))
		if let old { await forget(old.storeID) }
	}

	private func entry(at origin: String) -> DirectEntry? {
		source.entries.first { $0.origin == origin }
	}

	private func changed() {
		error = String(localized: "This connection changed. Try again with a new device link.", bundle: .module)
		step = .paste
	}
}
