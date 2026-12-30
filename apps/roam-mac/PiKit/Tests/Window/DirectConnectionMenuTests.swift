// The direct section of the switcher, Dock and menu bar item, and its local-only removal alert.

import AppKit
import SwiftUI
import Testing

@testable import PiKit

extension OnScreen {
	@Suite @MainActor struct DirectConnectionMenuTests {
		@Test func theSwitcherAndDockOfferAddEvenWithNoConnectionsAndForgetOnlyForSavedOnes() async throws {
			let saved = TestDefaults()
			defer { saved.done() }
			let direct = DirectSource(defaults: saved.defaults)
			let directory = PiDirectory(sources: [direct])
			let entry = DirectEntry(origin: "https://pi.example", storeID: UUID())
			let menus: [(PiMenuContent.Pick, PiMenuContent.Menu)] = [
				(.window(.constant(.direct(storeID: entry.storeID))), .switcher), (.open(nil, .existingOrNew), .dock),
			]
			for (pick, menu) in menus {
				let drawn = NSHostingMenu(rootView: PiMenuContent(directory: directory, pick: pick, menu: menu))
				drawn.update()
				try await until("add shown") { drawn.items.contains { $0.title == "Add Connection…" } }
				#expect(drawn.items.filter(\.isSectionHeader).map(\.title) == ["Direct Connections"])
				#expect(!drawn.items.contains { $0.title == "Forget Connection" })
				direct.add(entry)
				drawn.update()
				try await until("forget shown") { drawn.items.contains { $0.title == "Forget Connection" } }
				let row = try #require(drawn.items.first { $0.title == entry.origin })
				#expect(row.isEnabled)
				#expect(row.state == (menu == .switcher ? .on : .off))
				#expect(drawn.items.first { $0.title == "Forget Connection" }?.submenu != nil)
				direct.remove(entry.storeID)
			}
		}

		@Test func theMenuBarItemOpensADirectPiWithNoRadiusSignInOrLocalStart() throws {
			let fixture = try StandInRuntime()
			defer { fixture.done() }
			let local = fixture.localPis()
			let direct = DirectSource(defaults: fixture.defaults)
			let entry = DirectEntry(origin: "https://pi.example", storeID: UUID())
			direct.add(entry)
			let account = StandInSource(.notEnabled)
			account.title = "Radius"
			let directory = PiDirectory(sources: [direct, account], localPis: local)
			let radius = RadiusAccountSignIn(
				channel: local.defaultPi.channel, confirmSignOut: { _ in Issue.record("sign-out") })
			let models = MenuBarItem.Models(
				directory: directory, localPis: local,
				background: Background(actions: StandInBackground().actions, defaults: fixture.defaults),
				radius: radius, account: account, updater: nil)
			var opened: [Pi.ID] = []
			let item = MenuBarItem(
				models: models, open: { id, _ in opened.append(id) }, signIn: { _ in Issue.record("sign-in") })
			let menu = item.menu
			item.menuNeedsUpdate(menu)
			#expect(
				Array(menu.items.prefix(4).map(\.title)) == [
					"Direct Connections", entry.origin, "Add Connection…", "Forget Connection",
				])
			#expect(menu.items.filter(\.isSectionHeader).map(\.title) == ["Direct Connections", "Radius"])
			let forget = try #require(menu.items.first { $0.title == "Forget Connection" }?.submenu)
			#expect(forget.items.map(\.title) == [entry.origin])
			menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == entry.origin }))
			#expect(opened == [.direct(storeID: entry.storeID)])
			#expect(fixture.runs.isEmpty)
			direct.remove(entry.storeID)
			item.menuNeedsUpdate(menu)
			#expect(menu.items.contains { $0.title == "Add Connection…" })
			#expect(!menu.items.contains { $0.title == entry.origin || $0.title == "Forget Connection" })
		}

		@Test func theSwitchersAddUsesOptionFromThePickAndOtherwiseSwitchesInPlace() throws {
			let scene = PiWindowTests.Scene(PiWindow.Value(pi: .defaultPi))
			let selection = Binding(get: { scene.value.pi }, set: { scene.value.pi = $0 })
			let window = NSWindow(
				contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: .titled, backing: .buffered,
				defer: false)
			window.isReleasedWhenClosed = false
			defer { window.close() }
			window.orderBack(nil)
			let option = try #require(
				NSEvent.mouseEvent(
					with: .leftMouseUp, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0,
					context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
			var opened: [Pi.ID] = []
			let paired = Pi.ID.direct(storeID: UUID())
			let withOption = PiSwitcher.afterPairing(selection: selection, window: window, event: option) {
				opened.append($0)
			}
			withOption(paired)
			#expect(opened == [paired])
			#expect(scene.value.pi == .defaultPi)

			let withoutOption = PiSwitcher.afterPairing(selection: selection, window: window, event: nil) { _ in
				Issue.record("expected a switch")
			}
			withoutOption(paired)
			#expect(scene.value.pi == paired)
		}

		@Test func theSwitcherOpensANewWindowWhenItsWindowSwitchedOrClosedDuringPairing() {
			let scene = PiWindowTests.Scene(PiWindow.Value(pi: .defaultPi))
			let selection = Binding(get: { scene.value.pi }, set: { scene.value.pi = $0 })
			let window = NSWindow(
				contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: .titled, backing: .buffered,
				defer: false)
			window.isReleasedWhenClosed = false
			window.orderBack(nil)
			var opened: [Pi.ID] = []
			let first = Pi.ID.direct(storeID: UUID())
			let second = Pi.ID.direct(storeID: UUID())
			let whenSwitched = PiSwitcher.afterPairing(selection: selection, window: window, event: nil) {
				opened.append($0)
			}
			scene.value.pi = .local(name: "dev")
			whenSwitched(first)
			#expect(scene.value.pi == .local(name: "dev"))
			#expect(opened == [first])

			let whenClosed = PiSwitcher.afterPairing(selection: selection, window: window, event: nil) {
				opened.append($0)
			}
			window.close()
			whenClosed(second)
			#expect(scene.value.pi == .local(name: "dev"))
			#expect(opened == [first, second])
		}

		@Test func thePairingOpenerUsesTheScenesActionAndTheAppsBackgroundAfterTheLastWindowClosed() throws {
			let fixture = try StandInRuntime()
			defer { fixture.done() }
			fixture.defaults.set(false, forKey: Background.askKey)
			let delegate = PiAppDelegate.standIn(
				localPis: fixture.localPis(), directory: PiDirectory(sources: []), appMove: AppMove(), updater: nil,
				defaults: fixture.defaults)
			let opener = delegate.pairedPiOpener
			#expect(opener.action == nil)
			delegate.windowOpener.openWindow = EnvironmentValues().openWindow
			delegate.background.launched(login: false, pisSwitchedOn: true)
			#expect(!delegate.background.lastWindowClosed())
			#expect(delegate.background.machine.phase == .background)
			let action = try #require(opener.action)
			#expect(action.background === delegate.background)
			#expect(action.windows === delegate.windows)
		}

		@Test func forgettingNamesTheExactAddressWithCancelFirstAndForgetDestructive() {
			let alert = ForgetConnection.alert(for: DirectEntry(origin: "https://pi.example:8443", storeID: UUID()))
			#expect(alert.messageText == "Forget https://pi.example:8443?")
			#expect(alert.informativeText.contains("this Mac only"))
			#expect(alert.buttons.map(\.title) == ["Cancel", "Forget"])
			#expect(alert.buttons.last?.hasDestructiveAction == true)
		}
	}
}
