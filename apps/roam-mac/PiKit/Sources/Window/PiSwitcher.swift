// The Pi switcher: a toolbar menu at the window's leading edge, after the window buttons, Back and Forward and Home
// (`ToolbarItem(placement: .navigation)`, PiWindow.swift), always shown, also with one Pi: the window's Pi's state dot,
// its name and a chevron. It opens the menu of Pis (PiMenuContent.swift) with the window's Pi checked: a pick switches
// the window to that Pi; ⌥ held as it is picked opens it in a new window instead. It is the bar's, above the page and
// its cover, so a window whose Pi does not answer can switch.
//
// The menu reads the pick's event before setting the binding: with ⌥ it opens another window. For Add Connection…
// that decision is made at the pick too, not when the sign-in finishes.
//
// The page learns its rectangle as the region `pi-switcher`, measured as the window buttons are (ToolbarControl.swift):
// the marker is on the menu, not in its label, which SwiftUI puts in no view of the window.

import AppKit
import SwiftUI

/// The switcher of the window whose value is `value`.
struct PiSwitcher: View {
	@Binding var value: PiWindow.Value
	/// The app's directory of Pis (the app gives it), if any.
	@Environment(PiDirectory.self) private var directory: PiDirectory?

	var body: some View {
		let pi = directory?.pi(value.pi)
		let name = pi?.name ?? value.pi.name
		Menu {
			if let directory {
				PiMenuContent(directory: directory, pick: .window($value.pi), menu: .switcher)
			}
		} label: {
			HStack(spacing: 6) {
				PiStateDot(state: pi?.state ?? .unknown, pulsing: true)
				Text(verbatim: name)
				Image(systemName: "chevron.down")
					.font(.caption2.weight(.semibold))
					.foregroundStyle(.secondary)
			}
			// The dot clear of the capsule's rounded end.
			.padding(.leading, 4)
		}
		.menuIndicator(.hidden)
		.toolbarControl(.piSwitcher)
		.accessibilityLabel(Text("Switch Pi", bundle: .module))
		.accessibilityValue(Text(verbatim: Self.value(name, pi?.state ?? .unknown)))
	}

	/// What accessibility says of the switcher, closed: its Pi's name and its state's words, "dev, Starting" (the dots
	/// of a starting and a running Pi are both green).
	static func value(_ name: String, _ state: Pi.State) -> String {
		String(
			localized: "Pi switcher's value", defaultValue: "\(name), \(state.words)", bundle: .module,
			comment: "The Pi switcher's value: the Pi's name, its state")
	}

	/// Captures Add Connection… at the pick, not the unrelated event current once pairing finishes.
	///
	/// If the switcher's window closes or switches meanwhile, open a new window instead.
	static func afterPairing(
		selection: Binding<Pi.ID>, window: NSWindow?, event: NSEvent?, open: @escaping @MainActor (Pi.ID) -> Void
	) -> @MainActor (Pi.ID) -> Void {
		if PiMenuContent.asksForNewWindow(event) { return open }
		let before = selection.wrappedValue
		return { [weak window] id in
			guard let window, window.isVisible, selection.wrappedValue == before else { return open(id) }
			selection.wrappedValue = id
			window.makeKeyAndOrderFront(nil)
		}
	}

	/// What a pick does.
	enum Pick: Equatable {
		/// The window switches to the Pi.
		case switchTo(Pi.ID)
		/// A new window opens on the Pi.
		case open(Pi.ID)
	}

	/// What a pick of `picked` in the switcher of a window on `current` does, made with `event` (the pick's own): with
	/// ⌥ held a new window opens on it, else the window switches to it; its own Pi changes nothing.
	static func pick(_ picked: Pi.ID, in current: Pi.ID, with event: NSEvent?) -> Pick? {
		if PiMenuContent.asksForNewWindow(event) { return .open(picked) }
		return picked == current ? nil : .switchTo(picked)
	}
}
