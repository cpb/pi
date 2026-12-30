// The File menu's window: New Window (⌘N) opens a window on the Pi of the window in front, else on the default Pi.
// Another Pi opens in a new window from the switcher (with ⌥) and the Dock's menu (PiMenuContent.swift). Commands are
// outside every window's environment: they get the open windows and the directory for Add Connection… through their
// initializer. A newly added Pi opens in a new window.

import SwiftUI

/// The File menu's commands for opening a window or adding a connection.
public struct PiCommands: Commands {
	private let windows: OpenWindows
	private let directory: PiDirectory
	private let openPairedPi: PairedPiOpener
	/// The Pi of the window in front, if a window of the app is.
	@FocusedValue(\.windowPi) private var windowPi
	@Environment(\.openWindow) private var openWindow

	/// The commands opening windows among `windows` and adding a Pi to `directory`.
	public init(windows: OpenWindows, directory: PiDirectory, openPairedPi: PairedPiOpener) {
		self.windows = windows
		self.directory = directory
		self.openPairedPi = openPairedPi
	}

	/// New Window and Add Connection… in place of File's first group.
	public var body: some Commands {
		let open = OpenPiAction(openWindow: openWindow, windows: windows)
		CommandGroup(replacing: .newItem) {
			Button(String(localized: "New Window", bundle: .module)) { open(windowPi ?? .defaultPi) }
				.keyboardShortcut("n")
			if let source = directory.direct {
				Button(LocalizedStringResource("Add Connection…", bundle: #bundle)) {
					DirectConnectionPanel.show(source) { openPairedPi($0) }
				}
			}
		}
	}
}

/// Opens a newly paired Pi even if the last window closed while the person signed in.
///
/// Like the menu bar item, use the scenes' opener and bring the app back from the background first.
public struct PairedPiOpener {
	let windowOpener: WindowOpener
	let windows: OpenWindows
	let background: Background

	@MainActor var action: OpenPiAction? {
		windowOpener.openWindow.map { OpenPiAction(openWindow: $0, windows: windows, background: background) }
	}

	/// Opens a new window on `pi`.
	@MainActor public func callAsFunction(_ pi: Pi.ID) {
		action?(pi)
	}
}

extension PiAppDelegate {
	/// The opener for the Add Connection panel, shared by all menus.
	public var pairedPiOpener: PairedPiOpener {
		PairedPiOpener(windowOpener: windowOpener, windows: windows, background: background)
	}
}

extension EnvironmentValues {
	/// Opens the paired Pi from the switcher or Dock, even after the menu's window is gone.
	@Entry public var openPairedPi: PairedPiOpener?
}
