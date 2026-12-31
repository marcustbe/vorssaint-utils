// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Sends a finished recording to Ghost (Marcus's T3 Code) as an attachment,
/// through Ghost's own command line tool: into the chat already on it (`t3
/// thread send --attach`, read during its current turn) or as a new chat
/// (`t3 thread start --attach`), which starts working on it straight away.
enum ExplainGhost {
    typealias Project = ExplainSupport.ChatProject

    struct Failure: LocalizedError {
        let errorDescription: String?
        /// Ghost isn't up (yet), so asking again may work.
        var isNotRunning = false
        /// No answer in time: sending again could send it twice.
        var mayHaveArrived = false
    }

    private static let bundleID = "com.t3tools.t3code"
    private static let projectsKey = "explainGhostProjects"
    /// The probe runs its own copy of the tool.
    nonisolated(unsafe) static var command = [FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3/bin/t3").path]

    /// The projects Ghost had last time, so the menu is there at once.
    static var knownProjects: [Project] {
        guard let data = UserDefaults.standard.data(forKey: projectsKey) else { return [] }
        return (try? JSONDecoder().decode([Project].self, from: data)) ?? []
    }

    /// At the start of a take, in the background. Never opens Ghost.
    static func refreshProjects() {
        Task.detached(priority: .utility) { _ = try? await loadProjects() }
    }

    /// The chats being worked on, asked for while the take is being saved so
    /// the send doesn't wait for it. Empty when Ghost is closed or too old.
    static func openChats() -> Task<[ExplainSupport.OpenChat], Never> {
        Task.detached(priority: .userInitiated) {
            guard let output = try? await run(["thread", "active", "--json"], timeout: 10),
                  let line = output.split(separator: "\n").last else { return [] }
            return (try? JSONDecoder().decode([ExplainSupport.OpenChat].self, from: Data(line.utf8))) ?? []
        }
    }

    /// The names of a project's newest chats, each name once. Empty when Ghost
    /// is closed or slow: they only help sorting.
    static func recentTitles(in project: Project) async -> [String] {
        guard let output = try? await run(["thread", "list", "--project", project.id, "--json"], timeout: 4),
              let line = output.split(separator: "\n").last else { return [] }
        return ExplainSupport.recentTitles(json: Data(line.utf8))
    }

    /// Sends the recording. `project` set (he picked it): a new chat there.
    /// Nil: into the open chat that is already on it, else a new chat in the
    /// project it is about, else (`ExplainSorter` isn't sure) in "No project",
    /// so it never disturbs a chat or starts in a wrong folder on a guess.
    /// `title` is the new chat's name if Claude gives none. `progress` gets a
    /// word for the bar. Opens Ghost, behind the other
    /// apps, if it is closed.
    static func send(file: URL, markdown: String, title: String, to project: Project?,
                     chats: Task<[ExplainSupport.OpenChat], Never>? = nil,
                     progress: @escaping @MainActor (String) -> Void) async throws {
        await progress("Sending")
        // Sorted while Ghost answers, among the projects it had when the take began.
        let known = knownProjects
        async let early = known.isEmpty
            ? nil : ExplainSorter.sort(markdown, projects: known, chats: await chats?.value ?? [])
        let projects = try await projectsOpeningGhost(progress: progress)
        await progress("Sending")
        var answer = await early
        if answer == nil {
            answer = await ExplainSorter.sort(markdown, projects: projects, chats: await chats?.value ?? [])
        }
        // What he picked himself wins; the answer then only names the chat.
        let destination = project.map { .project($0) } ?? answer?.destination
        var wanted: String?
        switch destination {
        case .chat(let chat):
            do {
                _ = try await run(["thread", "send", "--json", "--attach=\(file.path)", chat.threadId,
                                   "I recorded this for what you're working on in this chat. Read it and take it in."],
                                  timeout: 60)
                return
            } catch let failure as Failure where !failure.mayHaveArrived {
                // Archived meanwhile, say: a new chat next to it.
                wanted = chat.projectId
            }
        case .project(let project): wanted = project.id
        case nil: break
        }
        guard let target = projects.first(where: { $0.id == wanted })
            ?? projects.first(where: \.isNoProject) ?? projects.first else {
            throw Failure(errorDescription: "Ghost has no projects.")
        }
        _ = try await run(["thread", "start", "--json", "--title=\(answer?.title ?? title)", "--attach=\(file.path)", target.id, ""],
                          timeout: 60)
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
        return projects
    }

    private static func run(_ arguments: [String], timeout: TimeInterval) async throws -> String {
        try await runTool(command + arguments, timeout: timeout)
    }

    /// Runs a command line tool off the main thread and gives what it printed.
    static func runTool(_ words: [String], input: String? = nil, timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runBlocking(words, input: input, timeout: timeout) })
            }
        }
    }

    private static func runBlocking(_ words: [String], input: String?, timeout: TimeInterval) throws -> String {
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
        if let input {
            let file = folder.appendingPathComponent("in")
            try Data(input.utf8).write(to: file)
            process.standardInput = try FileHandle(forReadingFrom: file)
            process.currentDirectoryURL = folder
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        // An agent that restarted Vorssaint leaves its own session's settings here.
        process.environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC_")
        }
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: err)
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        guard ended.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw Failure(errorDescription: "Ghost didn’t answer in time.", mayHaveArrived: true)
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
