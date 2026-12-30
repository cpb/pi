// A pasted device link (sign-in/device-link.ts). Only its HTTPS origin is for display and storage. The link itself
// never goes into a navigation: the one use of its fragment is a post to that origin, by PageSignIn.redeem.

import Foundation

/// A device link bound to the origin the person confirms.
struct DirectLink: Sendable, CustomStringConvertible, CustomReflectable {
	let origin: String
	private let url: URL

	var description: String { origin }
	var customMirror: Mirror { Mirror(self, children: ["origin": origin]) }

	/// The exact device-link path, no query, and a person and secret in the fragment, as written (no escapes).
	init?(_ text: String) {
		guard text.utf8.count <= 8192 else { return nil }
		let pasted = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let path = pasted.range(of: "/_pi-roam/sign-in/link/#"),
			let origin = Self.canonicalOrigin(String(pasted[..<path.lowerBound])),
			pasted[path.upperBound...].wholeMatch(of: /[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) != nil,
			let url = URL(string: origin + pasted[path.lowerBound...], encodingInvalidCharacters: false)
		else { return nil }
		self.origin = origin
		self.url = url
	}

	/// A bare HTTPS origin, also checked when reading an entry from user defaults.
	///
	/// Accept only the browser's spelling apart from case and the default port: no credentials, escaped host,
	/// shorthand IP, empty port or URL suffix.
	static func canonicalOrigin(_ text: String) -> String? {
		guard text.utf8.count <= 300, text.utf8.allSatisfy({ $0 < 128 }),
			let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
			let host = url.host(percentEncoded: false), let origin = Origin(url)?.serialized,
			text.lowercased() == origin || (url.port == 443 && text.lowercased() == origin + ":443")
		else { return nil }
		if let port = url.port, !(1...65535).contains(port) { return nil }
		// Origin checks IPv6 literals. For names require DNS labels, not all the punctuation a browser accepts.
		if host.contains(":") { return origin }
		guard host.utf8.count <= 253 else { return nil }
		for label in host.split(separator: ".", omittingEmptySubsequences: false) {
			guard label.utf8.count <= 63, label.wholeMatch(of: /[a-zA-Z0-9-]+/) != nil,
				label.first != "-", label.last != "-"
			else { return nil }
		}
		return origin
	}

	/// Redeems this link on its own origin only, never one supplied by a caller or taken from a redirect.
	func redeem(in page: some PageSignIn.Evaluator) async -> Redemption {
		await PageSignIn.redeem(url, on: URL(string: origin)!, in: page)
	}
}
