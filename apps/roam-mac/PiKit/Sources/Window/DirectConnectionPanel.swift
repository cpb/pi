// The menus' Add Connection: a single panel even with several windows or none (the menu bar item). As with
// AlertWindow, no modal session: the rest of the app keeps working. Never restore a paste or a pending sign-in.

import AppKit
import SwiftUI

/// The app's Add Connection panel, from paste to opening the Pi.
@MainActor
final class DirectConnectionPanel: NSObject, NSWindowDelegate {
	private static var current: DirectConnectionPanel?
	private let panel = NSPanel(
		contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
	private let form: DirectConnectionForm
	private var task: Task<Void, Never>?

	/// Bring an existing panel forward, else ask for a link and open the new Pi with `open`.
	static func show(_ source: DirectSource, open: @escaping @MainActor (Pi.ID) -> Void) {
		NSApp.activate()
		let controller = current ?? DirectConnectionPanel(source: source, open: open)
		current = controller
		controller.panel.makeKeyAndOrderFront(nil)
	}

	private init(source: DirectSource, open: @escaping @MainActor (Pi.ID) -> Void) {
		form = DirectConnectionForm(source: source)
		super.init()
		panel.delegate = self
		panel.title = String(localized: "Connect to a Pi", bundle: .module)
		panel.isRestorable = false
		panel.isReleasedWhenClosed = false
		panel.level = .floating
		panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
		let view = DirectConnectionView(
			form: form,
			cancel: { [weak self] in self?.panel.close() },
			connect: { [weak self] in self?.connect(open) })
		let host = NSHostingController(rootView: view)
		panel.contentViewController = host
		panel.setContentSize(host.view.fittingSize)
		panel.center()
	}

	private func connect(_ open: @escaping @MainActor (Pi.ID) -> Void) {
		guard task == nil else { return }
		task = Task { [form, weak self] in
			await form.connect(pair: form.source.pair, forget: form.source.forget) { id in
				open(id)
				self?.panel.close()
			}
			self?.task = nil
		}
	}

	func windowWillClose(_ notification: Notification) {
		if form.step != .closed {
			form.cancel()
			task?.cancel()
		}
		Self.current = nil
	}
}

private struct DirectConnectionView: View {
	@Bindable var form: DirectConnectionForm
	let cancel: () -> Void
	let connect: () -> Void
	@FocusState private var focused: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			switch form.step {
			case .paste:
				Text("Paste a one-time device link from the Pi you want to connect to.", bundle: .module)
				HStack {
					SecureField(String(localized: "Device link", bundle: .module), text: $form.text)
						.focused($focused)
						.onAppear { focused = true }
					Button(LocalizedStringResource("Paste", bundle: #bundle)) {
						form.text = NSPasteboard.general.string(forType: .string) ?? ""
						focused = true
					}
				}
				if let error = form.error {
					Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
				}
			case .confirm(let origin, let old):
				Text("Only connect if you trust this address:", bundle: .module)
				Text(verbatim: origin)
					.font(.system(.body, design: .monospaced).weight(.semibold))
					.fixedSize(horizontal: false, vertical: true)
				if old != nil {
					Text(
						"This replaces the saved sign-in on this Mac. You may be signing in as someone else.",
						bundle: .module)
				}
			case .connecting:
				HStack {
					ProgressView().controlSize(.small)
					Text("Connecting…", bundle: .module)
				}
			case .closed: EmptyView()
			}
			HStack {
				Spacer()
				Button(LocalizedStringResource("Cancel", bundle: #bundle), action: cancel)
					.keyboardShortcut(.cancelAction)
				switch form.step {
				case .paste:
					Button(LocalizedStringResource("Continue", bundle: #bundle)) {
						form.review()
						focused = form.step == .paste
					}
					.keyboardShortcut(.defaultAction)
					.disabled(form.text.isEmpty)
				case .confirm(_, let old):
					// A held Return on Continue must never confirm the address or replace a sign-in.
					if old != nil {
						Button(LocalizedStringResource("Replace", bundle: #bundle), role: .destructive, action: connect)
					} else {
						Button(LocalizedStringResource("Connect", bundle: #bundle), action: connect)
							.buttonStyle(.borderedProminent)
					}
				case .connecting, .closed: EmptyView()
				}
			}
		}
		.padding(20)
		.frame(width: 420, alignment: .leading)
		.fixedSize(horizontal: false, vertical: true)
	}
}

/// Forget only the sign-in the person chose, even if it was replaced while the alert was open.
@MainActor
enum ForgetConnection {
	private static let window = AlertWindow()

	static func confirm(_ entry: DirectEntry, in source: DirectSource) {
		if let shown = window.shown {
			NSApp.activate()
			shown.alert.window.makeKeyAndOrderFront(nil)
			return
		}
		window.show(alert(for: entry)) { response, _ in
			guard response == .alertSecondButtonReturn else { return }
			source.remove(entry.storeID)
			Task { await source.forget(entry.storeID) }
		}
	}

	static func alert(for entry: DirectEntry) -> NSAlert {
		let alert = NSAlert()
		alert.window.isRestorable = false
		alert.messageText = String(localized: "Forget \(entry.origin)?", bundle: .module)
		alert.informativeText = String(
			localized: "This removes the sign-in from this Mac only. It doesn’t revoke access on the server.",
			bundle: .module)
		alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
		alert.addButton(withTitle: String(localized: "Forget", bundle: .module)).hasDestructiveAction = true
		return alert
	}
}
