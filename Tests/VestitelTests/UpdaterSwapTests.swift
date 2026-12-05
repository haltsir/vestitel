import Foundation
import Testing
@testable import Vestitel

/// The swap helper replaces the bundle after the app exits. On 2026-12-05
/// two helpers ran for one update: the second deleted the bundle the first
/// had just installed and found the staged copy already gone, leaving no
/// app at all. Whatever runs, and however often, an app must remain.
struct UpdaterSwapTests {
    /// A scratch "install": an old bundle in place and a new one staged.
    private static func scratch() throws -> (root: URL, app: URL, staged: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vestitel-swap-test-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Vestitel.app")
        let staged = root.appendingPathComponent("staging/Vestitel.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: app.appendingPathComponent("version"))
        try Data("new".utf8).write(to: staged.appendingPathComponent("version"))
        return (root, app, staged)
    }

    /// A pid far out of range, so the wait loop ends at once; a fresh one
    /// per scratch install, because the helper's lock is named after it
    /// and the tests run in parallel.
    private static func deadPid() -> Int32 { Int32.random(in: 100_000_000..<2_000_000_000) }

    private static func script(app: URL, staged: URL, pid: Int32 = deadPid()) -> String {
        Updater.swapScript(pid: pid, appPath: app.path, staged: staged.path, relaunch: "true")
    }

    private static func start(_ script: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try process.run()
        return process
    }

    private static func version(_ app: URL) -> String? {
        (try? Data(contentsOf: app.appendingPathComponent("version"))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func swapsInTheStagedBundle() throws {
        let s = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let p = try Self.start(Self.script(app: s.app, staged: s.staged))
        p.waitUntilExit()
        #expect(Self.version(s.app) == "new")
        #expect(!FileManager.default.fileExists(atPath: s.staged.path))
        #expect(!FileManager.default.fileExists(atPath: s.app.path + ".old"))
        #expect(!FileManager.default.fileExists(atPath: s.app.path + ".new"))
    }

    @Test func aSecondHelperLeavesTheInstalledAppAlone() throws {
        let s = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let script = Self.script(app: s.app, staged: s.staged)
        try Self.start(script).waitUntilExit()
        try Self.start(script).waitUntilExit()
        #expect(!FileManager.default.fileExists(atPath: s.staged.path))
        #expect(Self.version(s.app) == "new")
    }

    @Test func aMissingStagedCopyKeepsTheOldApp() throws {
        let s = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: s.root) }
        try FileManager.default.removeItem(at: s.staged)
        try Self.start(Self.script(app: s.app, staged: s.staged)).waitUntilExit()
        #expect(Self.version(s.app) == "old")
    }

    /// Two helpers of one update (same pid) started together: exactly one
    /// swaps, the other steps aside, and the new bundle is whole.
    @Test func helpersRacingEachOtherInstallOnce() throws {
        for _ in 0..<20 {
            let s = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: s.root) }
            let script = Self.script(app: s.app, staged: s.staged)
            let a = try Self.start(script), b = try Self.start(script)
            a.waitUntilExit(); b.waitUntilExit()
            #expect(Self.version(s.app) == "new")
            #expect(!FileManager.default.fileExists(atPath: s.app.path + ".old"))
            #expect(!FileManager.default.fileExists(atPath: s.app.path + ".new"))
        }
    }
}
