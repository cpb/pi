// The pi-roam command the app runs to list this Mac's Pis (PiRoamCommand.swift), on a payload the test makes
// (StandInRuntime, Support/StandInRuntime.swift), whose stand-in Node acts as `pi-roam list --json`: a Release app runs
// its runtime copy's pi-roam with the copy's Node, in the app's own environment, from the home folder, its output kept;
// a Debug build runs its checkout's `apps/roam/src/bin.ts` with the first compatible Node on the login shell's `PATH`
// (a folder or a socket named `node` is none, a link to one is), else Homebrew's, in that environment, read once; every
// pi-roam runs with its home folder (the app's) as `HOME`; a checkout without Pi Roam fails, and so does no Node, which
// is looked for again; with neither payload nor checkout there is no pi-roam; the app's pi-roam is its payload's, else
// its Info.plist's `PiCheckout`, else none.

import Darwin
import Foundation
import Testing

@testable import PiKit

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct PiRoamCommandTests {
	/// The home folder as a program's working directory says it.
	static var home: String {
		let home = URL.homeDirectory.path(percentEncoded: false)
		return home.hasSuffix("/") ? String(home.dropLast()) : home
	}

	/// A checkout in the folder of `fixture`, with Pi Roam's command if `withPiRoam`.
	private static func checkout(in fixture: StandInRuntime, withPiRoam: Bool = true) throws -> URL {
		let checkout = fixture.folder.appending(path: "checkout #1", directoryHint: .isDirectory)
		let src = checkout.appending(path: "apps/roam/src", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
		if withPiRoam {
			try Data().write(to: src.appending(path: "bin.ts"))
			try Data().write(to: src.appending(path: "minimum-node.ts"))
		}
		return checkout
	}

	@Test func aReleaseAppRunsItsRuntimeCopysPiRoamInItsOwnEnvironmentFromTheHomeFolder() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let reads = Counter()
		let roam = PiRoamCommand(.runtime(payload: fixture.payload, copies: RuntimeCopies(root: fixture.root))) {
			reads.add()
			return ["PATH": "/usr/bin:/bin", "PI_TEST_MARK": "login"]
		}
		let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
		#expect(outcome.end == .exited(0))
		#expect(String(decoding: outcome.output, as: UTF8.self) == #"{"v":1,"pis":[]}"#)
		let copy = fixture.root.appending(path: try #require(fixture.copies.first), directoryHint: .isDirectory)
		let node = copy.appending(path: "node/bin/node").path(percentEncoded: false)
		let command = copy.appending(path: StandInRuntime.roam).path(percentEncoded: false)
		#expect(fixture.runs == ["\(node) \(command) list --json|cwd=\(Self.home)|mark="])
		#expect(reads.count == 0, "the login shell not read")
	}

	@Test func aDebugBuildRunsItsCheckoutsPiRoamWithTheLoginShellsNodeReadOnce() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let checkout = try Self.checkout(in: fixture)
		let reads = Counter()
		let path = "/nowhere:\(fixture.payload.appending(path: "node/bin").path(percentEncoded: false)):/usr/bin:/bin"
		let roam = PiRoamCommand(.checkout(checkout)) {
			reads.add()
			return ["PATH": path, "PI_TEST_MARK": "login"]
		}
		for _ in 0..<2 {
			let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
			#expect(outcome.end == .exited(0))
		}
		let node = fixture.payload.appending(path: "node/bin/node").path(percentEncoded: false)
		let check = checkout.appending(path: "apps/roam/src/minimum-node.ts").absoluteString
		let probe =
			"\(node) --conditions=source --disable-warning=ExperimentalWarning --import \(check)"
			+ " --print process.release.name"
		let bin = checkout.appending(path: "apps/roam/src/bin.ts").path(percentEncoded: false)
		let run =
			"\(node) --conditions=source --disable-warning=ExperimentalWarning \(bin) list --json"
			+ "|cwd=\(Self.home)|mark=login"
		#expect(fixture.runs == [probe, run, run])
		#expect(reads.count == 1, "the login shell read once")
	}

	@Test func everyPiRoamRunsWithItsHomeFolderAsHome() async throws {
		// The app finds the default Pi under its home folder (`CFFIXED_USER_HOME` moves it), Pi Roam under `HOME`: a
		// login shell's HOME elsewhere is not Pi Roam's. A home of the test's own, for both programs: the one given,
		// not the app's.
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		let home = fixture.folder.appending(path: "home", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let checkout = try Self.checkout(in: fixture)
		let path = "\(fixture.payload.appending(path: "node/bin").path(percentEncoded: false)):/usr/bin:/bin"
		let login = ["PATH": path, "HOME": "/elsewhere"]
		let programs: [PiRoamCommand.Program] = [
			.checkout(checkout), .runtime(payload: fixture.payload, copies: RuntimeCopies(root: fixture.root)),
		]
		for program in programs {
			let outcome = try await PiRoamCommand(program, home: home) { login }.run(
				["list", "--json"], deadline: .seconds(30))
			#expect(outcome.end == .exited(0))
		}
		let given = String(home.path(percentEncoded: false).dropLast())
		#expect(fixture.homes == [given, given])
	}

	@Test func aCheckoutWithoutPiRoamFails() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		let checkout = try Self.checkout(in: fixture, withPiRoam: false)
		let roam = PiRoamCommand(.checkout(checkout)) { ["PATH": "/usr/bin:/bin"] }
		await #expect(throws: PiRoamCommandError.noCheckout(checkout)) {
			try await roam.run(["list"], deadline: .seconds(30))
		}
	}

	/// What a `node` on the PATH before the real one is.
	enum NotNode: CaseIterable {
		case folder, socket
	}

	@Test(arguments: NotNode.allCases)
	func aFolderOrASocketNamedNodeOnThePathIsNoNode(_ notNode: NotNode) async throws {
		// nvm's `versions/node` on the PATH, and a socket with execute bits, are no Node.
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let first = fixture.folder.appending(path: "first", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
		let node = first.appending(path: "node").path(percentEncoded: false)
		switch notNode {
		case .folder:
			try FileManager.default.createDirectory(atPath: node, withIntermediateDirectories: false)
		case .socket:
			let fd = try Self.boundSocket(at: node)
			defer { close(fd) }
			try #require(chmod(node, 0o755) == 0)
		}
		let bin = fixture.payload.appending(path: "node/bin").path(percentEncoded: false)
		let roam = PiRoamCommand(.checkout(try Self.checkout(in: fixture))) {
			["PATH": "\(first.path(percentEncoded: false)):\(bin):/usr/bin:/bin"]
		}
		let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
		#expect(outcome.end == .exited(0))
		#expect(fixture.runs.count == 2 && fixture.runs.allSatisfy { $0.hasPrefix("\(bin)/node ") }, "\(fixture.runs)")
	}

	@Test func aLinkToNodeOnThePathIsNode() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let links = fixture.folder.appending(path: "links", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
		let homebrew = fixture.payload.appending(path: "node/bin/node")
		try FileManager.default.createSymbolicLink(at: links.appending(path: "node"), withDestinationURL: homebrew)
		let roam = PiRoamCommand(.checkout(try Self.checkout(in: fixture)), fallbackNodes: [homebrew]) {
			["PATH": "\(links.path(percentEncoded: false)):/usr/bin:/bin"]
		}
		let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
		#expect(outcome.end == .exited(0))
		let link = links.appending(path: "node").path(percentEncoded: false)
		#expect(fixture.runs.count == 2 && fixture.runs.allSatisfy { $0.hasPrefix("\(link) ") }, "\(fixture.runs)")
	}

	/// A Unix socket bound at `path`, its descriptor.
	private static func boundSocket(at path: String) throws -> Int32 {
		let fd = socket(AF_UNIX, SOCK_STREAM, 0)
		try #require(fd >= 0)
		var address = sockaddr_un()
		address.sun_family = sa_family_t(AF_UNIX)
		let bytes = Array(path.utf8)
		try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
		withUnsafeMutableBytes(of: &address.sun_path) { buffer in
			for (index, byte) in bytes.enumerated() { buffer[index] = byte }
		}
		let bound = withUnsafePointer(to: &address) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
			}
		}
		try #require(bound == 0)
		return fd
	}

	@Test func aPathWithoutNodeRunsHomebrewsNode() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let homebrew = fixture.payload.appending(path: "node/bin/node")
		let roam = PiRoamCommand(.checkout(try Self.checkout(in: fixture)), fallbackNodes: [homebrew]) {
			["PATH": "/usr/bin:/bin"]
		}
		let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
		#expect(outcome.end == .exited(0))
		let node = homebrew.path(percentEncoded: false)
		#expect(fixture.runs.count == 2 && fixture.runs.allSatisfy { $0.hasPrefix("\(node) ") }, "\(fixture.runs)")
		#expect(
			PiRoamCommand.homebrewNodes == [
				URL(filePath: "/opt/homebrew/opt/node@26/bin/node"), URL(filePath: "/opt/homebrew/bin/node"),
			])
	}

	@Test func anOldNodeOnThePathDoesNotHideHomebrewsCompatibleNode() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let old = fixture.folder.appending(path: "node")
		let script = """
			#!/bin/sh
			echo "$0 $*" >> '\(fixture.record.path)'
			echo 'pi-roam: needs Node 26.15.1 or newer; this is Node 24.14.0' >&2
			exit 1
			"""
		try Data(script.utf8).write(to: old)
		try #require(chmod(old.path, 0o755) == 0)
		let homebrew = fixture.payload.appending(path: "node/bin/node")
		let checkout = try Self.checkout(in: fixture)
		let roam = PiRoamCommand(.checkout(checkout), fallbackNodes: [homebrew]) {
			["PATH": "\(fixture.folder.path):\(fixture.folder.path)"]
		}
		for _ in 0..<2 {
			let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
			#expect(outcome.end == .exited(0))
		}
		let check = checkout.appending(path: "apps/roam/src/minimum-node.ts").absoluteString
		let probe =
			"--conditions=source --disable-warning=ExperimentalWarning --import \(check) --print process.release.name"
		let bin = checkout.appending(path: "apps/roam/src/bin.ts").path
		let run =
			"\(homebrew.path) --conditions=source --disable-warning=ExperimentalWarning \(bin) list --json"
			+ "|cwd=\(Self.home)|mark="
		#expect(fixture.runs == ["\(old.path) \(probe)", "\(homebrew.path) \(probe)", run, run])
	}

	@Test(arguments: ["echo node; exit 1", "exit 0"])
	func aFailedOrSilentNodeProbeIsNoNode(_ script: String) async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		let node = fixture.folder.appending(path: "node")
		try Data("#!/bin/sh\n\(script)\n".utf8).write(to: node)
		try #require(chmod(node.path, 0o755) == 0)
		let roam = PiRoamCommand(.checkout(try Self.checkout(in: fixture)), fallbackNodes: [node]) { [:] }
		await #expect(throws: PiRoamCommandError.noNode) {
			try await roam.run(["list", "--json"], deadline: .seconds(30))
		}
	}

	@Test func noNodeFailsAndNodeIsLookedForAgain() async throws {
		let fixture = try StandInRuntime()
		defer { fixture.done() }
		try Data(#"{"v":1,"pis":[]}"#.utf8).write(to: fixture.listing)
		let tools = fixture.folder.appending(path: "tools", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
		let roam = PiRoamCommand(
			.checkout(try Self.checkout(in: fixture)), fallbackNodes: [fixture.folder.appending(path: "no-node")]
		) {
			["PATH": "\(tools.path(percentEncoded: false)):/usr/bin:/bin"]
		}
		await #expect(throws: PiRoamCommandError.noNode) {
			try await roam.run(["list", "--json"], deadline: .seconds(30))
		}
		try FileManager.default.copyItem(
			at: fixture.payload.appending(path: "node/bin/node"), to: tools.appending(path: "node"))
		let outcome = try await roam.run(["list", "--json"], deadline: .seconds(30))
		#expect(outcome.end == .exited(0))
	}

	@Test func withNeitherPayloadNorCheckoutThereIsNoPiRoam() async throws {
		let roam = PiRoamCommand(.none)
		await #expect(throws: PiRoamCommandError.noPiRoam) {
			try await roam.run(["list", "--json"], deadline: .seconds(30))
		}
	}

	@Test func theAppsPiRoamIsItsPayloadsElseItsInfoPlistsCheckoutElseNone() throws {
		let folder = try temporaryDirectory()
		defer { try? FileManager.default.removeItem(at: folder) }
		let copies = RuntimeCopies(root: folder.appending(path: "copies"))
		let payload = folder.appending(path: "payload", directoryHint: .isDirectory)
		/// A bundle whose Info.plist holds `info`.
		func bundle(_ name: String, _ info: [String: String]) throws -> Bundle {
			let bundle = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
			let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
			try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
			try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
				.write(to: contents.appending(path: "Info.plist"))
			return try #require(Bundle(url: bundle))
		}
		let checkout = try bundle("checkout", ["PiCheckout": "/Users/x/pi/apps/roam-mac/../.."])
		let program = PiRoamCommand.forApp(payload: payload, copies: copies, bundle: checkout).program
		guard case .runtime(let found, let foundCopies) = program else {
			Issue.record("a payload's pi-roam is its copy's, not \(program)")
			return
		}
		#expect(found == payload)
		#expect(foundCopies === copies)
		let fromCheckout = PiRoamCommand.forApp(payload: nil, copies: copies, bundle: checkout).program
		guard case .checkout(let folder) = fromCheckout else {
			Issue.record("a checkout's pi-roam is its checkout's, not \(fromCheckout)")
			return
		}
		#expect(folder.path(percentEncoded: false) == "/Users/x/pi/", "standardized")
		for empty in [try bundle("empty", ["PiCheckout": ""]), try bundle("none", [:])] {
			let program = PiRoamCommand.forApp(payload: nil, copies: copies, bundle: empty).program
			guard case .none = program else {
				Issue.record("no checkout named, no pi-roam, not \(program)")
				continue
			}
		}
	}
}

/// A count other threads add to.
final class Counter: @unchecked Sendable {
	private let lock = NSLock()
	private var value = 0

	var count: Int { lock.withLock { value } }

	func add() {
		lock.withLock { value += 1 }
	}
}
