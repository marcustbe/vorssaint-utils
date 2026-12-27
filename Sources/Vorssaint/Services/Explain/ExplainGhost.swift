// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Starts a new chat in Ghost (Marcus's T3 Code) with a finished recording
/// attached, through Ghost's own command line tool (`t3 thread start
/// --attach`). The chat starts working on it straight away.
enum ExplainGhost {
    typealias Project = ExplainSupport.ChatProject

    struct Failure: LocalizedError {
        let errorDescription: String?
        /// Ghost isn't up (yet), so asking again may work.
        var isNotRunning = false
    }

    private static let bundleID = "com.t3tools.t3code"
    private static let projectsKey = "explainGhostProjects"
    private static let lastProjectKey = "explainGhostProject"
    /// The probe runs its own copy of the tool.
    nonisolated(unsafe) static var command = [FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3/bin/t3").path]

    /// The projects Ghost had last time, so the menu is there at once.
    static var knownProjects: [Project] {
        guard let data = UserDefaults.standard.data(forKey: projectsKey) else { return [] }
        return (try? JSONDecoder().decode([Project].self, from: data)) ?? []
    }

    /// Where a new chat lands unless he picks another: the project of the
    /// chat open in Ghost, else the one last used.
    static func defaultProject(among projects: [Project] = knownProjects) -> Project? {
        ExplainSupport.chatProject(among: projects, windowTitles: windowTitles(),
                                   lastUsed: UserDefaults.standard.string(forKey: lastProjectKey))
    }

    /// At the start of a take, in the background. Never opens Ghost.
    static func refreshProjects() {
        Task.detached(priority: .utility) { _ = try? await loadProjects() }
    }

    /// Starts the chat; `project` nil means `defaultProject`. `progress` gets
    /// a word for the bar. Opens Ghost, behind the other apps, if it is closed.
    static func send(file: URL, title: String, to project: Project?,
                     progress: @escaping @MainActor (String) -> Void) async throws {
        await progress("Sending")
        let projects = try await projectsOpeningGhost(progress: progress)
        await progress("Sending")
        guard let target = project.flatMap({ wanted in projects.first { $0.id == wanted.id } })
            ?? defaultProject(among: projects) else {
            throw Failure(errorDescription: "Ghost has no projects.")
        }
        _ = try await run(["thread", "start", "--json", "--title=\(title)", "--attach=\(file.path)", target.id, ""],
                          timeout: 60)
        UserDefaults.standard.set(target.id, forKey: lastProjectKey)
    }

    private static func projectsOpeningGhost(progress: @escaping @MainActor (String) -> Void) async throws -> [Project] {
        do { return try await loadProjects() } catch let failure as Failure where failure.isNotRunning {}
        await progress("Opening Ghost")
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw Failure(errorDescription: "Ghost isn’t installed.")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
        let deadline = Date().addingTimeInterval(45)
        while true {
            try await Task.sleep(for: .seconds(1))
            do { return try await loadProjects() } catch let failure as Failure where failure.isNotRunning {
                guard Date() < deadline else { throw Failure(errorDescription: "Ghost didn’t start in time.") }
            }
        }
    }

    private static func loadProjects() async throws -> [Project] {
        let output = try await run(["project", "list", "--json"], timeout: 20)
        guard let line = output.split(separator: "\n").last,
              let projects = try? JSONDecoder().decode([Project].self, from: Data(line.utf8)) else {
            throw Failure(errorDescription: "Ghost’s list of projects couldn’t be read.")
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(projects), forKey: projectsKey)
        if let current = defaultProject(among: projects) {
            UserDefaults.standard.set(current.id, forKey: lastProjectKey)
        }
        return projects
    }

    /// Titles of Ghost's windows, also when it is behind or hidden:
    /// "Channel Launch / Shorts timeline composer".
    private static func windowTitles() -> [String] {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier))
        guard !pids.isEmpty, let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid) else { return nil }
            return window[kCGWindowName as String] as? String
        }
    }

    private static func run(_ arguments: [String], timeout: TimeInterval) async throws -> String {
        let command = Self.command
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runBlocking(command + arguments, timeout: timeout) })
            }
        }
    }

    private static func runBlocking(_ words: [String], timeout: TimeInterval) throws -> String {
        guard FileManager.default.isExecutableFile(atPath: words[0]) else {
            throw Failure(errorDescription: "Ghost’s command line tool is missing. Open Ghost once, then try again.")
        }
        // Files, not pipes: a full pipe nobody reads would hang the tool.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("explain-ghost-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (out, err) = (folder.appendingPathComponent("out"), folder.appendingPathComponent("err"))
        for file in [out, err] { FileManager.default.createFile(atPath: file.path, contents: nil) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: words[0])
        process.arguments = Array(words.dropFirst())
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: err)
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        guard ended.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw Failure(errorDescription: "Ghost didn’t answer in time.")
        }
        guard process.terminationStatus == 0 else {
            let message = ((try? String(contentsOf: err, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            NSLog("Vorssaint Explain: Ghost: %@", message)
            throw Failure(errorDescription: ExplainSupport.ghostError(message),
                          isNotRunning: ExplainSupport.isGhostNotRunning(message))
        }
        return try String(contentsOf: out, encoding: .utf8)
    }
}
