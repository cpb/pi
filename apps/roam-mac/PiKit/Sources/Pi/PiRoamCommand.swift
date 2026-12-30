// The pi-roam command the app runs to ask about this Mac's Pis (`pi-roam list --json`, ThisMacSource.swift: Pi Roam
// owns what a Pi is). A Release app runs its runtime copy's pi-roam with the copy's Node: the copy the start of the Pi
// makes (RuntimeCopies.swift), made when first needed. A Debug build carries no payload: it runs its checkout's
// `apps/roam/src/bin.ts` with the first compatible Node on the login shell's `PATH` (LoginEnvironment.swift: an
// interactive shell, so a Node nvm sets up in `.zshrc` too), else Homebrew's. It knows its checkout from its
// Info.plist's `PiCheckout`, which only a Debug build sets (Config/App.xcconfig): the build, not a mode, says where
// its sources are, and a Release app carries none.
//
// Every run is bounded (ChildProcess.swift), from the home folder. A Release app's pi-roam runs in the app's own
// environment: a list starts no program, and the login shell (a second, the person's profile) is not worth reading per
// refresh. A Debug build reads it once, for its Node, and keeps it for the run. Its probes of the file system (the
// checkout's pi-roam, the Node on the `PATH`) run off the main actor.
//
// Every pi-roam the app runs, this one and the start's (LocalPi.swift), has `HOME` set to the app's home folder
// (`piRoamEnvironment`): the app finds the default Pi under `URL.homeDirectory`, which `CFFIXED_USER_HOME` moves, while
// pi-roam reads `HOME`, which the app's and the login shell's environments keep at the real one. So both agree on where
// this Mac's Pis are, also for an app given a home of its own (the UI tests' temporary home).

import Darwin
import Foundation

/// Why pi-roam could not be run.
enum PiRoamCommandError: Error, Equatable {
	/// The app has neither a payload nor a checkout.
	case noPiRoam
	/// The checkout has no `apps/roam/src/bin.ts`.
	case noCheckout(URL)
	/// No compatible Node on the login shell's `PATH` or among Homebrew's.
	case noNode
}

/// The pi-roam command the app runs, other than the start's.
@MainActor
final class PiRoamCommand {
	/// Which pi-roam it is.
	enum Program {
		/// The runtime copy's pi-roam of the bundle's payload `payload`, its copies `copies`.
		case runtime(payload: URL, copies: RuntimeCopies)
		/// The pi-roam of the checkout at the folder given, from source.
		case checkout(URL)
		/// None.
		case none
	}

	/// Which pi-roam it is.
	let program: Program
	/// The home folder pi-roam runs with and from: the app's (`URL.homeDirectory`).
	private let home: URL
	/// The Nodes to try when the login shell's `PATH` has none the checkout can use.
	private let fallbackNodes: [URL]
	/// The login shell's environment, for a checkout's Node.
	private let environment: @Sendable () async -> [String: String]
	/// A checkout's Node and the environment it runs in, once found.
	private var node: (url: URL, environment: [String: String])?

	/// The pi-roam `program` names, run with `home` as its home folder (the app's; a test's own); a checkout's runs
	/// with the first compatible Node on the `PATH` of what `environment` gives, else in `fallbackNodes` (Homebrew's).
	init(
		_ program: Program, home: URL = .homeDirectory, fallbackNodes: [URL] = PiRoamCommand.homebrewNodes,
		environment: @escaping @Sendable () async -> [String: String] = { await LoginEnvironment.read() }
	) {
		self.program = program
		self.home = home
		self.fallbackNodes = fallbackNodes
		self.environment = environment
	}

	/// Homebrew on Apple silicon: `node@26` as in the Makefile, then the unversioned Node.
	nonisolated static let homebrewNodes = [
		URL(filePath: "/opt/homebrew/opt/node@26/bin/node"), URL(filePath: "/opt/homebrew/bin/node"),
	]

	nonisolated private static let sourceFlags = ["--conditions=source", "--disable-warning=ExperimentalWarning"]

	/// The app's pi-roam: the runtime copy's of the bundle's payload `payload` (its copies `copies`), else the checkout
	/// the Info.plist of `bundle` names (`PiCheckout`, a Debug build's), else none.
	static func forApp(payload: URL?, copies: RuntimeCopies, bundle: Bundle) -> PiRoamCommand {
		if let payload { return PiRoamCommand(.runtime(payload: payload, copies: copies)) }
		// A trust boundary of a kind: the bundle's Info.plist, empty in a Release build.
		guard let path = bundle.object(forInfoDictionaryKey: "PiCheckout") as? String, !path.isEmpty else {
			return PiRoamCommand(.none)
		}
		return PiRoamCommand(.checkout(URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL))
	}

	/// Runs pi-roam with `arguments` to its end, at most `deadline`, from its home folder, its output kept.
	///
	/// Throws when there is no pi-roam to run, its copy or Node cannot be had, or it cannot start.
	func run(_ arguments: [String], deadline: Duration) async throws -> ChildOutcome {
		let (executable, command, environment) = try await resolved()
		return try await ChildProcess.run(
			executable, command + arguments, environment: environment, directory: home, keepOutput: true,
			deadline: deadline)
	}

	/// The program to run, the arguments that name pi-roam, and the environment.
	private func resolved() async throws -> (URL, [String], [String: String]) {
		switch program {
		case .runtime(let payload, let copies):
			let copy = try await copies.copy(of: payload)
			return (
				copy.node, [copy.roam.path(percentEncoded: false)],
				piRoamEnvironment(ProcessInfo.processInfo.environment, home: home)
			)
		case .checkout(let checkout):
			let bin = checkout.appending(path: "apps/roam/src/bin.ts", directoryHint: .notDirectory)
			guard await Self.exists(bin) else { throw PiRoamCommandError.noCheckout(checkout) }
			let node = try await checkoutNode(in: checkout)
			return (node.url, Self.sourceFlags + [bin.path(percentEncoded: false)], node.environment)
		case .none:
			throw PiRoamCommandError.noPiRoam
		}
	}

	/// The Node a Debug build runs pi-roam with and its environment: found once, looked for again while there is none.
	private func checkoutNode(in checkout: URL) async throws -> (url: URL, environment: [String: String]) {
		if let node { return node }
		let environment = piRoamEnvironment(await environment(), home: home)
		let check = checkout.appending(path: "apps/roam/src/minimum-node.ts", directoryHint: .notDirectory)
		guard let url = await Self.node(in: environment, home: home, check: check, fallbacks: fallbackNodes) else {
			throw PiRoamCommandError.noNode
		}
		node = (url, environment)
		return (url, environment)
	}

	/// Whether a file is at `url`: off the caller's actor (`@concurrent`), as every probe of the file system.
	@concurrent private static func exists(_ url: URL) async -> Bool {
		FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
	}

	/// The first Node on `PATH`, then in `fallbacks`, that passes the checkout's own version check.
	@concurrent private static func node(
		in environment: [String: String], home: URL, check: URL, fallbacks: [URL]
	) async -> URL? {
		let onPath = (environment["PATH"] ?? "").split(separator: ":").map {
			URL(filePath: String($0), directoryHint: .isDirectory).appending(path: "node")
		}
		// Run just the first import of bin.ts, not the whole CLI. Require an answer too: a broken shim can exit 0.
		let probe = sourceFlags + ["--import", check.absoluteString, "--print", "process.release.name"]
		// A stuck version manager must leave time for another Node, but not delay the list once per PATH entry.
		let deadline = ContinuousClock.now + .seconds(10)
		var tried = Set<URL>()
		for url in onPath + fallbacks where tried.insert(url).inserted && isExecutable(url) {
			let remaining = ContinuousClock.now.duration(to: deadline)
			guard !Task.isCancelled, remaining > .zero else { return nil }
			let result = try? await ChildProcess.run(
				url, probe, environment: environment, directory: home, keepOutput: true,
				deadline: min(.seconds(3), remaining))
			if let result, result.end == .exited(0), result.output == Data("node\n".utf8) { return url }
		}
		return nil
	}

	/// Whether `url` is a regular file this user may run, links followed: a folder named `node` (nvm's
	/// `versions/node`) or a socket with execute bits is none, as a shell's `command -v` skips them.
	nonisolated private static func isExecutable(_ url: URL) -> Bool {
		let path = url.path(percentEncoded: false)
		var info = stat()
		// `stat` follows links: the type is the file's at the end of them.
		guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
		return access(path, X_OK) == 0
	}
}

/// `environment` with `HOME` the home folder `home` (the app's, `URL.homeDirectory`), without its trailing slash, for
/// a pi-roam the app runs: pi-roam finds this Mac's Pis under `HOME`, the app under its home folder.
func piRoamEnvironment(_ environment: [String: String], home: URL = .homeDirectory) -> [String: String] {
	var path = home.path(percentEncoded: false)
	while path.count > 1, path.hasSuffix("/") { path.removeLast() }
	var environment = environment
	environment["HOME"] = path
	return environment
}
