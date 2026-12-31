// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Finds where in Ghost a recording belongs: in a chat that is already on the
/// same thing, else in the project it is about. Settled before anything is
/// sent, since a chat can't move later and needs its project's folder and
/// instructions from the start. Asks Claude through its command line tool
/// (2 to 3 s), with the words, apps, windows and pages of the recording, a
/// short look at each project's folder and newest chats, and what the open
/// chats are doing.
enum ExplainSorter {
    struct Answer {
        /// Nil when it isn't clear.
        var destination: ExplainSupport.Destination?
        /// A name for a new chat.
        var title: String?
    }

    /// The probe points this elsewhere.
    nonisolated(unsafe) static var command = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/claude").path
    private static let timeout: TimeInterval = 15

    /// Empty when Claude can't be reached.
    static func sort(_ markdown: String, projects: [ExplainSupport.ChatProject],
                            chats: [ExplainSupport.OpenChat]) async -> Answer {
        let candidates = projects.filter { !$0.isNoProject }
        // Without his words, what a recording is for would be a guess.
        let chats = ExplainSupport.hasSpeech(markdown) ? chats.filter { !$0.waitingForInput } : []
        let recent = await recentChats(candidates)
        let prompt = ExplainSupport.routingPrompt(markdown: markdown,
                                                  projects: candidates.map { ($0, about($0, recent: recent[$0.id] ?? [])) },
                                                  chats: chats,
                                                  titleRules: titleRules())
        do {
            let answer = try await ExplainGhost.runTool([
                command, "-p", "--model", "sonnet", "--effort", "low", "--setting-sources", "", "--tools", "",
                "--strict-mcp-config", "--no-session-persistence", "--system-prompt",
                "You route a screen recording the user made for an AI agent: into the open chat already working on the "
                    + "same thing, or into the project whose folder a new chat must work in. Answer with the "
                    + "chat's number (Chat 2), the project's exact name or Unsure, then a title on the next line.",
            ], input: prompt, timeout: timeout)
            return Answer(destination: ExplainSupport.destination(answer: answer, projects: candidates, chats: chats),
                          title: ExplainSupport.title(answer: answer))
        } catch {
            NSLog("Vorssaint Explain: couldn't sort the recording: %@", error.localizedDescription)
            return Answer()
        }
    }

    /// Ghost's own setting for how its chats are named.
    private static func titleRules() -> String {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata/settings.json")
        let settings = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let rules = (settings as? [String: Any])?["threadTitleInstructions"] as? String ?? ""
        return rules.isEmpty ? "A short noun phrase of 4 words or fewer." : rules
    }

    /// The names of each project's newest chats in Ghost, all asked for at
    /// once. A project whose list doesn't come is sorted by its folders alone.
    private static func recentChats(_ projects: [ExplainSupport.ChatProject]) async -> [String: [String]] {
        await withTaskGroup(of: (String, [String]).self) { group in
            for project in projects {
                group.addTask { (project.id, await ExplainGhost.recentTitles(in: project)) }
            }
            var titles: [String: [String]] = [:]
            for await (id, names) in group { titles[id] = names }
            return titles
        }
    }

    /// The folders in the project (with the names in its channel and client
    /// folders) and the names of its newest chats.
    private static func about(_ project: ExplainSupport.ChatProject, recent: [String]) -> String {
        guard let root = project.workspaceRoot.map({ URL(fileURLWithPath: $0) }) else { return "" }
        let names = folders(in: root).prefix(60).map { name in
            guard name.contains("Channels") || name.contains("Clients") else { return name }
            return "\(name) (\(folders(in: root.appendingPathComponent(name)).prefix(25).joined(separator: ", ")))"
        }
        var text = "Folders: " + names.joined(separator: ", ")
        if !recent.isEmpty { text += "\nRecent chats: " + recent.joined(separator: "; ").prefix(2500) }
        return text
    }

    private static func folders(in folder: URL) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent).sorted()
    }
}
