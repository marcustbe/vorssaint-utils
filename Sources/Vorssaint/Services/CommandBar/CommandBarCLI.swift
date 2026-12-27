// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Command-line access to the Command Bar's actions, for scripts and agents:
///
///     Vorssaint --list [--json]          every action the running app offers
///     Vorssaint --run <action> [n] [--yes]
///     Vorssaint --screen-off             same as --run screen-off
///
/// The short-lived process asks the running app over a distributed
/// notification and prints its reply; the app builds the same catalog the bar
/// shows, so a feature that is uninstalled is not offered here either.
enum CommandBarCLI {
    private static let flags: Set<String> = ["--list", "--run", "--screen-off"]
    private static let replyTimeout: TimeInterval = 8

    private static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.vorssaint.utils" }
    private static var requestName: Notification.Name { .init(bundleID + ".cli.request") }
    private static func replyName(_ id: String) -> Notification.Name { .init(bundleID + ".cli.reply." + id) }

    // MARK: - Helper process

    /// Runs before the app starts; never returns when one of its flags is given.
    static func runIfRequested(_ arguments: [String]) {
        let args = Array(arguments.dropFirst())
        guard let flag = args.first, flags.contains(flag) else { return }

        var request: [String: String] = [:]
        switch flag {
        case "--screen-off":
            request = ["command": "run", "target": "screen-off"]
        case "--list":
            request = ["command": "list", "json": args.contains("--json") ? "1" : "0"]
        default:
            let rest = args.dropFirst().filter { $0 != "--yes" }
            guard let target = rest.first else { fail(usage) }
            request = ["command": "run", "target": target,
                       "confirm": args.contains("--yes") ? "1" : "0"]
            if let number = rest.dropFirst().first {
                guard Int(number) != nil else { fail("Not a number: \(number)\n\n\(usage)") }
                request["number"] = number
            }
        }

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        guard running else { fail("Vorssaint is not running.") }

        let id = UUID().uuidString
        request["reply"] = id
        let center = DistributedNotificationCenter.default()
        var reply: [String: String]?
        let observer = center.addObserver(forName: replyName(id), object: nil, queue: nil) { note in
            reply = note.userInfo as? [String: String] ?? [:]
        }
        center.postNotificationName(requestName, object: nil, userInfo: request, deliverImmediately: true)
        let deadline = Date().addingTimeInterval(replyTimeout)
        while reply == nil, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        center.removeObserver(observer)

        guard let reply else { fail("Vorssaint did not answer (is it an older build?).") }
        let output = reply["output"] ?? ""
        if reply["ok"] == "1" {
            if !output.isEmpty { print(output) }
            exit(0)
        }
        fail(output)
    }

    private static let usage = """
    Usage:
      Vorssaint --list [--json]               list the actions the running app offers
      Vorssaint --run <action> [number] [--yes]
      Vorssaint --screen-off                  black screen, monitors off (any key or click wakes)
    <action> is an id from --list; its first part ("action.", "toggle.", "answer.") may be left off.
    """

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    // MARK: - App side

    static func startListening() {
        DistributedNotificationCenter.default().addObserver(
            forName: requestName, object: nil, queue: .main
        ) { note in
            guard let request = note.userInfo as? [String: String],
                  let id = request["reply"] else { return }
            let (ok, output) = handle(request)
            DistributedNotificationCenter.default().postNotificationName(
                replyName(id), object: nil,
                userInfo: ["ok": ok ? "1" : "0", "output": output],
                deliverImmediately: true)
        }
    }

    private static func handle(_ request: [String: String]) -> (Bool, String) {
        let entries = catalog()
        switch request["command"] {
        case "list":
            return (true, request["json"] == "1" ? json(entries) : text(entries))
        case "run":
            return run(request["target"] ?? "", in: entries,
                       number: request["number"].flatMap(Int.init),
                       confirmed: request["confirm"] == "1")
        default:
            return (false, usage)
        }
    }

    /// The bar's own rows minus the ones that only make sense inside it, plus
    /// the black screen, which the bar reaches only through Quick Toggles.
    private static func catalog() -> [CommandBarEntry] {
        var entries = CommandBarCatalog.build(automationDenied: false).filter {
            !$0.keepsBarOpen && !$0.takesArgument && $0.uninstallAppURL == nil
        }
        if AppFeature.screenOff.isAvailable {
            entries.append(CommandBarEntry(
                id: "action.screenOff",
                title: "Turn off the display (black screen, monitors off; any key or click wakes)",
                subtitle: "Display",
                icon: .symbol("display"),
                run: { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        ScreenOffManager.shared.start()
                    }
                }))
        }
        return entries
    }

    private static func name(_ entry: CommandBarEntry) -> String { entry.englishTitle ?? entry.title }

    private static func notes(_ entry: CommandBarEntry) -> [String] {
        var notes: [String] = []
        if entry.isActive { notes.append("on") }
        if let range = entry.numericRange {
            notes.append("number \(range.lowerBound)-\(range.upperBound)\(entry.numericIsOptional ? " optional" : "")")
        }
        if entry.confirmationPrompt != nil { notes.append("needs --yes") }
        if case .needsSetup = entry.trouble { notes.append("needs setup") }
        if case .needsPermission = entry.trouble { notes.append("needs permission") }
        if let answer = entry.answerValue { notes.append("answer: \(answer)") }
        return notes
    }

    private static func text(_ entries: [CommandBarEntry]) -> String {
        entries.map { entry in
            let extra = notes(entry)
            return "\(entry.id)\t\(name(entry))" + (extra.isEmpty ? "" : "\t[\(extra.joined(separator: ", "))]")
        }.joined(separator: "\n")
    }

    private static func json(_ entries: [CommandBarEntry]) -> String {
        let rows: [[String: Any]] = entries.map { entry in
            var row: [String: Any] = ["id": entry.id, "title": name(entry), "area": entry.subtitle,
                                      "active": entry.isActive,
                                      "needsConfirm": entry.confirmationPrompt != nil]
            if let range = entry.numericRange {
                row["number"] = ["min": range.lowerBound, "max": range.upperBound,
                                 "optional": entry.numericIsOptional]
            }
            if let answer = entry.answerValue { row["answer"] = answer }
            return row
        }
        let data = (try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func find(_ target: String, in entries: [CommandBarEntry]) -> [CommandBarEntry] {
        let wanted = target.lowercased().replacingOccurrences(of: "-", with: "")
        func key(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "-", with: "") }
        if let exact = entries.first(where: { key($0.id) == wanted }) { return [exact] }
        let prefixed = entries.filter { ["action." + wanted, "toggle." + wanted].contains(key($0.id)) }
        if !prefixed.isEmpty { return prefixed }
        // Any kind left off: "time" for answer.time, "capture.region".
        let unkinded = entries.filter { key($0.id.split(separator: ".", maxSplits: 1).last.map(String.init) ?? "") == wanted }
        if !unkinded.isEmpty { return unkinded }
        return entries.filter { key(name($0)) == wanted || key($0.title) == wanted }
    }

    private static func run(_ target: String, in entries: [CommandBarEntry],
                            number: Int?, confirmed: Bool) -> (Bool, String) {
        let matches = find(target, in: entries)
        guard let entry = matches.first else {
            return (false, "No action \"\(target)\". See Vorssaint --list.")
        }
        guard matches.count == 1 else {
            return (false, "\"\(target)\" matches several actions:\n" + text(matches))
        }
        if case .needsSetup(let feature, _) = entry.trouble {
            return (false, "\(name(entry)): turn on \(feature) in Vorssaint's Settings first.")
        }
        if let prompt = entry.confirmationPrompt, !confirmed {
            return (false, "\(name(entry)) asks first (\(prompt)). Run again with --yes.")
        }
        if let answer = entry.answerValue { return (true, answer) }
        var value = number
        if let range = entry.numericRange {
            if value == nil, !entry.numericIsOptional {
                return (false, "\(name(entry)) needs a number \(range.lowerBound)-\(range.upperBound).")
            }
            value = value.map { min(max($0, range.lowerBound), range.upperBound) }
        }
        entry.run(value)
        return (true, "Ran: \(name(entry))" + (value.map { " \($0)" } ?? ""))
    }
}
