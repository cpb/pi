// Add Connection's steps over a stand-in exchange. No clipboard, WebKit, real link or network.

import Foundation
import Testing

@testable import PiKit

@Suite @MainActor struct DirectConnectionFormTests {
	private let link = "https://Studio.example:443/_pi-roam/sign-in/link/#test-person.test-secret"
	private let origin = "https://studio.example"

	@Test func aBadPasteIsClearedAndTheErrorNeverQuotesIt() {
		let saved = TestDefaults()
		defer { saved.done() }
		let form = DirectConnectionForm(source: DirectSource(defaults: saved.defaults))
		form.text = "http://pi.example/#test-secret"
		form.review()
		#expect(form.text.isEmpty)
		#expect(form.step == .paste)
		#expect(form.error == "Paste a complete HTTPS device link, including the part after #.")
	}

	@Test func continueOnlyShowsTheCanonicalOriginAndCancelPreventsTheExchange() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let form = DirectConnectionForm(source: source)
		form.text = link
		form.review()
		#expect(form.text.isEmpty)
		#expect(form.step == .confirm(origin: origin, replacing: nil))
		#expect(source.entries.isEmpty)
		form.cancel()
		await form.connect(
			pair: { _ in
				Issue.record("paired after cancellation")
				throw CancellationError()
			},
			forget: { _ in Issue.record("nothing to forget") }, open: { _ in Issue.record("nothing to open") })
		#expect(form.step == .closed)
		#expect(source.entries.isEmpty)
	}

	@Test func aRefusalKeepsTheOldSignInAndRequiresAFreshPasteAndConfirmation() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: origin, storeID: UUID())
		source.add(old)
		let form = DirectConnectionForm(source: source)
		form.text = link
		form.review()
		#expect(form.step == .confirm(origin: origin, replacing: old))
		await form.connect(
			pair: { _ in throw DirectPairing.Failure.refused },
			forget: { _ in Issue.record("must keep the old sign-in") }, open: { _ in Issue.record("nothing to open") })
		#expect(source.entries == [old])
		#expect(form.step == .paste)
		#expect(form.text.isEmpty)
		#expect(form.error == DirectPairing.Failure.refused.errorDescription)
		form.text = link + "2"
		form.review()
		#expect(form.step == .confirm(origin: origin, replacing: old))
		#expect(form.error == nil)
	}

	@Test func aConfirmedReplacementPairsOnlyOnceAndOpensBeforeForgettingTheOldSignIn() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let old = DirectEntry(origin: origin, storeID: UUID())
		let new = DirectEntry(origin: origin, storeID: UUID())
		source.add(old)
		let form = DirectConnectionForm(source: source)
		form.text = link
		form.review()
		var opened: [Pi.ID] = []
		var forgotten: [UUID] = []
		await form.connect(
			pair: { confirmed in
				#expect(confirmed.origin == origin)
				#expect(form.step == .connecting)
				#expect(source.entries == [old])
				await form.connect(
					pair: { _ in
						Issue.record("duplicate exchange")
						return new
					},
					forget: { _ in Issue.record("duplicate cleanup") }, open: { _ in Issue.record("duplicate open") })
				return new
			},
			forget: { id in
				#expect(opened == [.direct(storeID: new.storeID)])
				forgotten.append(id)
			},
			open: { id in
				#expect(source.entries == [new])
				opened.append(id)
			})
		#expect(form.step == .closed)
		#expect(forgotten == [old.storeID])
	}

	@Test func aSignInThatFinishesAfterCancellationOrAChangeIsDiscarded() async {
		let saved = TestDefaults()
		defer { saved.done() }
		let source = DirectSource(defaults: saved.defaults)
		let late = DirectEntry(origin: origin, storeID: UUID())
		let other = DirectEntry(origin: origin, storeID: UUID())
		var forgotten: [UUID] = []
		let cancelled = DirectConnectionForm(source: source)
		cancelled.text = link
		cancelled.review()
		await cancelled.connect(
			pair: { _ in
				cancelled.cancel()
				return late
			}, forget: { forgotten.append($0) },
			open: { _ in Issue.record("cancelled") })
		#expect(source.entries.isEmpty)
		#expect(forgotten == [late.storeID])

		let changed = DirectConnectionForm(source: source)
		changed.text = link
		changed.review()
		let second = DirectEntry(origin: origin, storeID: UUID())
		await changed.connect(
			pair: { _ in
				source.add(other)
				return second
			}, forget: { forgotten.append($0) },
			open: { _ in Issue.record("no replacement was confirmed") })
		#expect(source.entries == [other])
		#expect(forgotten == [late.storeID, second.storeID])
		#expect(changed.step == .paste)
		#expect(changed.error != nil)
	}
}
