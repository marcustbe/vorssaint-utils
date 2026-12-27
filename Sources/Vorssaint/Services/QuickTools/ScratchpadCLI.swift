// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// `Vorssaint scratchpad <command> ...`: command-line access to Vorssaint's
/// Scratchpad notes for scripts and AI agents.
///
/// Each invocation is a short-lived process that reads and writes the notes
/// files directly under the same file lock as the app (`ScratchpadSync`); the
/// running app watches the container folder and reflects edits immediately.
enum ScratchpadCLI {
    static let commandNames: Set<String> = ["scratchpad", "--scratchpad"]
    static let directoryEnvVar = "VORSSAINT_SCRATCHPAD_DIR"

    struct Result: Equatable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let appendNewline: Bool

        static func ok(_ output: String, appendNewline: Bool = true) -> Result {
            Result(exitCode: 0, stdout: output, stderr: "", appendNewline: appendNewline)
        }

        static func error(_ message: String) -> Result {
            Result(exitCode: 1, stdout: "", stderr: message, appendNewline: true)
        }
    }

    /// Runs before AppKit starts; never returns when invoked with `scratchpad`.
    static func runIfRequested(_ arguments: [String]) {
        let args = Array(arguments.dropFirst())
        guard let first = args.first, commandNames.contains(first) else { return }

        let directory: URL
        if let override = ProcessInfo.processInfo.environment[directoryEnvVar]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            directory = URL(fileURLWithPath: override, isDirectory: true)
        } else if let container = PrivateFileStore.containerURL {
            directory = container
        } else {
            write(Data("Could not resolve Vorssaint's notes folder.\n".utf8), to: .standardError)
            exit(1)
        }

        let notes = ScratchpadNotes(directory: directory, defaultName: defaultName())
        let result = execute(
            Array(args.dropFirst()),
            notes: notes,
            readStdin: readStandardInput,
            readFile: readTextFile
        )
        if !result.stdout.isEmpty {
            let suffix = result.appendNewline && !result.stdout.hasSuffix("\n") ? "\n" : ""
            write(Data((result.stdout + suffix).utf8), to: .standardOutput)
        }
        if !result.stderr.isEmpty {
            let suffix = result.stderr.hasSuffix("\n") ? "" : "\n"
            write(Data((result.stderr + suffix).utf8), to: .standardError)
        }
        exit(result.exitCode)
    }

    /// The app's own name for an unnamed pad, in its own language.
    private static func defaultName() -> String {
        FeatureStrings.scratchpad(L10n.shared.language).pageTitle
    }

    private static func write(_ data: Data, to handle: FileHandle) {
        handle.write(data)
    }

    private static func readStandardInput() throws -> String {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScratchpadNotes.Failure(message: "Standard input is not valid UTF-8.")
        }
        return text
    }

    private static func readTextFile(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ScratchpadNotes.Failure(message: "Could not read file \"\(path)\": \(error.localizedDescription)")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScratchpadNotes.Failure(message: "File \"\(path)\" is not valid UTF-8.")
        }
        return text
    }

    // MARK: - Execution

    static func execute(
        _ args: [String],
        notes: ScratchpadNotes,
        readStdin: () throws -> String = { "" },
        readFile: (String) throws -> String = readTextFile
    ) -> Result {
        guard let first = args.first else { return .ok(usage) }
        if first == "help" || first == "--help" || first == "-h" {
            return .ok(usage)
        }

        // Allow `--json` before the subcommand as well as after.
        var command = first
        var rest = Array(args.dropFirst())
        var leadingJSON = false
        if first == "--json" {
            leadingJSON = true
            guard let next = rest.first else { return .ok(usage) }
            if next == "help" || next == "--help" || next == "-h" { return .ok(usage) }
            command = next
            rest = Array(rest.dropFirst())
        }

        do {
            switch command {
            case "list":
                return try runList(rest, leadingJSON: leadingJSON, notes: notes)
            case "read":
                return try runRead(rest, leadingJSON: leadingJSON, notes: notes)
            case "search":
                return try runSearch(rest, leadingJSON: leadingJSON, notes: notes)
            case "edit":
                return try runEdit(rest, leadingJSON: leadingJSON, notes: notes,
                                   readStdin: readStdin, readFile: readFile)
            case "write":
                return try runWrite(rest, leadingJSON: leadingJSON, notes: notes,
                                    readStdin: readStdin, readFile: readFile)
            case "append":
                return try runAppend(rest, leadingJSON: leadingJSON, notes: notes,
                                     readStdin: readStdin, readFile: readFile)
            case "create":
                return try runCreate(rest, leadingJSON: leadingJSON, notes: notes,
                                     readStdin: readStdin, readFile: readFile)
            case "rename":
                return try runRename(rest, leadingJSON: leadingJSON, notes: notes)
            case "delete":
                return try runDelete(rest, leadingJSON: leadingJSON, notes: notes)
            default:
                return .error("Unknown scratchpad command: \(command)\n\n\(usage)")
            }
        } catch is HelpRequested {
            return .ok(usage)
        } catch let failure as ScratchpadNotes.Failure {
            return .error(failure.message)
        } catch {
            return .error("\(error)")
        }
    }

    // MARK: - Subcommands

    private static func runList(_ args: [String], leadingJSON: Bool, notes: ScratchpadNotes) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json"], values: [])
        guard parsed.positionals.isEmpty else {
            throw ScratchpadNotes.Failure(message: "Unexpected argument: \(parsed.positionals[0])")
        }
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let document = notes.read()
        if asJSON {
            let payload: [String: Any] = [
                "count": document.pads.count,
                "selectedID": document.selectedID.uuidString,
                "pads": document.pads.map { notes.padJSON($0, selectedID: document.selectedID) },
            ]
            return .ok(encodeJSON(payload))
        }
        return .ok(notes.formatList(document))
    }

    private static func runRead(_ args: [String], leadingJSON: Bool, notes: ScratchpadNotes) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json", "--raw"], values: [])
        guard parsed.positionals.count <= 1 else {
            throw ScratchpadNotes.Failure(message: "Too many arguments. Usage: Vorssaint scratchpad read [<note>] [--raw | --json]")
        }
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let raw = parsed.hasFlag("--raw")
        if asJSON && raw {
            throw ScratchpadNotes.Failure(message: "Use either --raw or --json, not both.")
        }
        let (pad, document) = try notes.readPad(parsed.positionals.first)
        if asJSON {
            return .ok(encodeJSON(notes.padJSON(pad, selectedID: document.selectedID, includeText: true)))
        }
        if raw {
            return .ok(pad.text, appendNewline: false)
        }
        return .ok(notes.header(pad, document) + "\n\n" + pad.text)
    }

    private static func runSearch(_ args: [String], leadingJSON: Bool, notes: ScratchpadNotes) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json"], values: [])
        guard !parsed.positionals.isEmpty else {
            throw ScratchpadNotes.Failure(message: "Missing search query. Usage: Vorssaint scratchpad search <query> [--json]")
        }
        guard parsed.positionals.count == 1 else {
            throw ScratchpadNotes.Failure(message: "Too many arguments. Quote multi-word queries.")
        }
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let result = try notes.searchPads(parsed.positionals[0])
        if asJSON {
            let matches: [[String: Any]] = result.matches.map { match in
                [
                    "id": match.pad.id.uuidString,
                    "title": notes.displayTitle(match.pad),
                    "lines": match.lines.map { ["line": $0.line, "text": $0.text] as [String: Any] },
                ]
            }
            return .ok(encodeJSON(["query": result.query, "matches": matches]))
        }
        return .ok(notes.formatSearch(result))
    }

    private static func runEdit(
        _ args: [String],
        leadingJSON: Bool,
        notes: ScratchpadNotes,
        readStdin: () throws -> String,
        readFile: (String) throws -> String
    ) throws -> Result {
        let parsed = try parseOptions(
            args,
            flags: ["--json", "--all", "--replace-all"],
            values: ["--old", "--old-file", "--new", "--new-file"]
        )
        guard let reference = parsed.positionals.first else {
            throw ScratchpadNotes.Failure(message: "Missing <note>. Usage: Vorssaint scratchpad edit <note> --old <text> --new <text> [--all]")
        }
        guard parsed.positionals.count == 1 else {
            throw ScratchpadNotes.Failure(message: "Unexpected argument: \(parsed.positionals[1])")
        }

        let oldInline = parsed.values["--old"]
        let oldFile = parsed.values["--old-file"]
        let newInline = parsed.values["--new"]
        let newFile = parsed.values["--new-file"]

        if oldInline != nil && oldFile != nil {
            throw ScratchpadNotes.Failure(message: "Use either --old or --old-file, not both.")
        }
        if newInline != nil && newFile != nil {
            throw ScratchpadNotes.Failure(message: "Use either --new or --new-file, not both.")
        }
        if oldFile == "-" && newFile == "-" {
            throw ScratchpadNotes.Failure(message: "Cannot read both --old-file and --new-file from stdin.")
        }

        let oldText: String
        if let value = oldInline {
            oldText = value
        } else if let path = oldFile {
            oldText = path == "-" ? try readStdin() : try readFile(path)
        } else {
            throw ScratchpadNotes.Failure(message: "Missing --old (or --old-file).")
        }

        let newText: String
        if let value = newInline {
            newText = value
        } else if let path = newFile {
            newText = path == "-" ? try readStdin() : try readFile(path)
        } else {
            throw ScratchpadNotes.Failure(message: "Missing --new (or --new-file). Pass --new \"\" to delete matched text.")
        }

        let replaceAll = parsed.hasFlag("--all") || parsed.hasFlag("--replace-all")
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let outcome = try notes.editPad(reference, old: oldText, new: newText, replaceAll: replaceAll)
        if asJSON {
            return .ok(encodeJSON([
                "pad": notes.padJSON(outcome.pad, selectedID: outcome.selectedID),
                "changes": outcome.count,
            ]))
        }
        return .ok("Edited \(notes.title(outcome.pad)) (\(outcome.count) \(outcome.count == 1 ? "change" : "changes")).")
    }

    private static func runWrite(
        _ args: [String],
        leadingJSON: Bool,
        notes: ScratchpadNotes,
        readStdin: () throws -> String,
        readFile: (String) throws -> String
    ) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json", "--stdin"], values: ["--text", "--file"])
        guard let reference = parsed.positionals.first else {
            throw ScratchpadNotes.Failure(message: "Missing <note>. Usage: Vorssaint scratchpad write <note> [<text> | --text <text> | --file <path> | --stdin]")
        }
        let text = try resolveTextInput(
            parsed: parsed,
            positionalText: parsed.positionals.dropFirst().first,
            extraPositionals: parsed.positionals.count > 2,
            readStdin: readStdin,
            readFile: readFile
        )
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let outcome = try notes.writePad(reference, text: text)
        if asJSON {
            return .ok(encodeJSON(["pad": notes.padJSON(outcome.pad, selectedID: outcome.selectedID)]))
        }
        return .ok("Replaced the text of \(notes.title(outcome.pad)).")
    }

    private static func runAppend(
        _ args: [String],
        leadingJSON: Bool,
        notes: ScratchpadNotes,
        readStdin: () throws -> String,
        readFile: (String) throws -> String
    ) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json", "--stdin"], values: ["--text", "--file"])
        guard let reference = parsed.positionals.first else {
            throw ScratchpadNotes.Failure(message: "Missing <note>. Usage: Vorssaint scratchpad append <note> [<text> | --text <text> | --file <path> | --stdin]")
        }
        let text = try resolveTextInput(
            parsed: parsed,
            positionalText: parsed.positionals.dropFirst().first,
            extraPositionals: parsed.positionals.count > 2,
            readStdin: readStdin,
            readFile: readFile
        )
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let outcome = try notes.appendToPad(reference, text: text)
        if asJSON {
            return .ok(encodeJSON(["pad": notes.padJSON(outcome.pad, selectedID: outcome.selectedID)]))
        }
        return .ok("Added to \(notes.title(outcome.pad)).")
    }

    private static func runCreate(
        _ args: [String],
        leadingJSON: Bool,
        notes: ScratchpadNotes,
        readStdin: () throws -> String,
        readFile: (String) throws -> String
    ) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json", "--stdin"], values: ["--text", "--file", "--name"])
        let text = try resolveTextInput(
            parsed: parsed,
            positionalText: parsed.positionals.first,
            extraPositionals: parsed.positionals.count > 1,
            readStdin: readStdin,
            readFile: readFile
        )
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let outcome = try notes.createPad(text: text, name: parsed.values["--name"])
        if asJSON {
            return .ok(encodeJSON(["pad": notes.padJSON(outcome.pad, selectedID: outcome.selectedID)]))
        }
        return .ok("Created \(notes.title(outcome.pad)) (id \(outcome.pad.id.uuidString)).")
    }

    private static func runRename(_ args: [String], leadingJSON: Bool, notes: ScratchpadNotes) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json"], values: ["--name"])
        guard let reference = parsed.positionals.first else {
            throw ScratchpadNotes.Failure(message: "Missing <note>. Usage: Vorssaint scratchpad rename <note> <name>")
        }
        let name: String
        if let optionName = parsed.values["--name"] {
            guard parsed.positionals.count == 1 else {
                throw ScratchpadNotes.Failure(message: "Provide the new name either positionally or with --name, not both.")
            }
            name = optionName
        } else if parsed.positionals.count == 2 {
            name = parsed.positionals[1]
        } else if parsed.positionals.count < 2 {
            throw ScratchpadNotes.Failure(message: "Missing <name>. Usage: Vorssaint scratchpad rename <note> <name>")
        } else {
            throw ScratchpadNotes.Failure(message: "Unexpected argument: \(parsed.positionals[2])")
        }
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let outcome = try notes.renamePad(reference, name: name)
        if asJSON {
            return .ok(encodeJSON(["pad": notes.padJSON(outcome.pad, selectedID: outcome.selectedID)]))
        }
        return .ok("Renamed the pad to \"\(outcome.pad.name)\".")
    }

    private static func runDelete(_ args: [String], leadingJSON: Bool, notes: ScratchpadNotes) throws -> Result {
        let parsed = try parseOptions(args, flags: ["--json"], values: [])
        guard let reference = parsed.positionals.first else {
            throw ScratchpadNotes.Failure(message: "Missing <note>. Usage: Vorssaint scratchpad delete <note>")
        }
        guard parsed.positionals.count == 1 else {
            throw ScratchpadNotes.Failure(message: "Unexpected argument: \(parsed.positionals[1])")
        }
        let asJSON = leadingJSON || parsed.hasFlag("--json")
        let pad = try notes.deletePad(reference)
        if asJSON {
            return .ok(encodeJSON([
                "deleted": true,
                "id": pad.id.uuidString,
                "title": notes.displayTitle(pad),
                "name": pad.name,
            ]))
        }
        return .ok("Closed \(notes.title(pad)). Its text is in Recently Deleted for 30 days.")
    }

    // MARK: - Option parsing

    private struct HelpRequested: Error {}

    private struct ParsedArgs {
        var flags: Set<String> = []
        var values: [String: String] = [:]
        var positionals: [String] = []

        func hasFlag(_ name: String) -> Bool { flags.contains(name) }
    }

    private static func parseOptions(
        _ args: [String],
        flags: Set<String>,
        values: Set<String>
    ) throws -> ParsedArgs {
        var parsed = ParsedArgs()
        var index = 0
        var literalOnly = false
        while index < args.count {
            let arg = args[index]
            if literalOnly {
                parsed.positionals.append(arg)
                index += 1
                continue
            }
            if arg == "--" {
                literalOnly = true
                index += 1
                continue
            }
            if arg == "--help" || arg == "-h" {
                throw HelpRequested()
            }
            if flags.contains(arg) {
                parsed.flags.insert(arg)
                index += 1
                continue
            }
            if values.contains(arg) {
                guard index + 1 < args.count else {
                    throw ScratchpadNotes.Failure(message: "Missing value for \(arg).")
                }
                if parsed.values[arg] != nil {
                    throw ScratchpadNotes.Failure(message: "Option \(arg) was given more than once.")
                }
                parsed.values[arg] = args[index + 1]
                index += 2
                continue
            }
            if isUnknownOption(arg) {
                throw ScratchpadNotes.Failure(message: "Unknown option: \(arg)")
            }
            parsed.positionals.append(arg)
            index += 1
        }
        return parsed
    }

    /// Rejects typos like `--jsno` or `-x` while still letting Markdown text
    /// such as `- [ ] task`, `- item`, or `---` pass through as positional text.
    private static func isUnknownOption(_ arg: String) -> Bool {
        if arg.hasPrefix("--") {
            let rest = arg.dropFirst(2)
            return rest.first?.isASCII == true && rest.first?.isLetter == true
                && !rest.contains(where: \.isWhitespace)
        }
        if arg.hasPrefix("-"), arg.count == 2 {
            let second = arg.dropFirst().first
            return second?.isASCII == true && second?.isLetter == true
        }
        return false
    }

    private static func resolveTextInput(
        parsed: ParsedArgs,
        positionalText: String?,
        extraPositionals: Bool,
        readStdin: () throws -> String,
        readFile: (String) throws -> String
    ) throws -> String {
        if extraPositionals {
            throw ScratchpadNotes.Failure(message: "Too many positional arguments.")
        }
        let inlineText = parsed.values["--text"]
        let filePath = parsed.values["--file"]
        let fromStdin = parsed.hasFlag("--stdin")

        let sourceCount = (positionalText != nil ? 1 : 0)
            + (inlineText != nil ? 1 : 0)
            + (filePath != nil ? 1 : 0)
            + (fromStdin ? 1 : 0)

        guard sourceCount > 0 else {
            throw ScratchpadNotes.Failure(message: "Missing text. Pass <text>, --text <text>, --file <path>, or --stdin.")
        }
        guard sourceCount == 1 else {
            throw ScratchpadNotes.Failure(message: "Provide text in only one way (<text>, --text, --file, or --stdin).")
        }
        if let value = inlineText { return value }
        if let value = positionalText { return value }
        if fromStdin { return try readStdin() }
        if let path = filePath {
            return path == "-" ? try readStdin() : try readFile(path)
        }
        throw ScratchpadNotes.Failure(message: "Missing text.")
    }

    private static func encodeJSON(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Usage

    static let usage = """
    Usage:
      Vorssaint scratchpad list [--json]
      Vorssaint scratchpad read [<note>] [--raw | --json]
      Vorssaint scratchpad search <query> [--json]
      Vorssaint scratchpad edit <note> (--old <text> | --old-file <path>) (--new <text> | --new-file <path>) [--all] [--json]
      Vorssaint scratchpad write <note> [<text> | --text <text> | --file <path> | --stdin] [--json]
      Vorssaint scratchpad append <note> [<text> | --text <text> | --file <path> | --stdin] [--json]
      Vorssaint scratchpad create [<text> | --text <text> | --file <path> | --stdin] [--name <name>] [--json]
      Vorssaint scratchpad rename <note> <name> [--json]
      Vorssaint scratchpad delete <note> [--json]

    Notes:
      - <note> matches a pad by id, name, or title (first line), case-insensitively.
      - Omitting <note> in `read` reads the pad open in the window.
      - Pass `-` to --file / --old-file / --new-file (or use --stdin) to read from standard input.
      - Use `--new ""` in `edit` to delete matched text; `--all` (or `--replace-all`) replaces every match.
      - Edits show in the open Scratchpad window immediately; replaced or deleted text goes to Recently Deleted for 30 days.
    """
}

/// The notes storage layer shared by the CLI and tests. Every read takes the
/// file lock and every mutation is one locked read-modify-write, so the app
/// and concurrent CLI invocations work safely side by side.
struct ScratchpadNotes {
    let directory: URL
    let defaultName: String
    var now: () -> Date = Date.init

    struct Failure: Error, Equatable {
        let message: String
    }

    struct PadResult: Equatable {
        let pad: ScratchpadPad
        let selectedID: UUID
    }

    struct EditResult: Equatable {
        let pad: ScratchpadPad
        let selectedID: UUID
        let count: Int
    }

    struct SearchLine: Equatable {
        let line: Int
        let text: String
    }

    struct SearchMatch: Equatable {
        let pad: ScratchpadPad
        let lines: [SearchLine]
    }

    struct SearchResult: Equatable {
        let query: String
        let matches: [SearchMatch]
    }

    // MARK: - Operations

    func read() -> ScratchpadDocument {
        let stored = ScratchpadSync.withLock(in: directory) { ScratchpadSync.readDocument(in: directory) }
        return (stored ?? .initial(defaultName: defaultName)).sanitized(defaultName: defaultName)
    }

    func readPad(_ reference: String?) throws -> (pad: ScratchpadPad, document: ScratchpadDocument) {
        let document = read()
        let pad = try find(reference, in: document)
        return (pad, document)
    }

    func searchPads(_ query: String) throws -> SearchResult {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { throw Failure(message: "Query is empty.") }
        var matches: [SearchMatch] = []
        for pad in read().pads {
            let lines = pad.text.components(separatedBy: "\n").enumerated()
                .filter { $0.element.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                .map { SearchLine(line: $0.offset + 1, text: $0.element) }
            guard !lines.isEmpty else { continue }
            matches.append(SearchMatch(pad: pad, lines: lines))
        }
        return SearchResult(query: needle, matches: matches)
    }

    func editPad(_ reference: String?, old: String, new: String, replaceAll: Bool = false) throws -> EditResult {
        guard !old.isEmpty else {
            throw Failure(message: "--old is empty: use `append` or `write`.")
        }
        var count = 0
        let outcome = try change(reference) { current in
            count = current.components(separatedBy: old).count - 1
            guard count > 0 else {
                throw Failure(message: "--old was not found in the pad. Read it again: it may have changed.")
            }
            guard count == 1 || replaceAll else {
                throw Failure(message: "--old is in the pad \(count) times. Give more of the text around it, or pass --all.")
            }
            return current.replacingOccurrences(of: old, with: new)
        }
        return EditResult(pad: outcome.pad, selectedID: outcome.selectedID, count: count)
    }

    func writePad(_ reference: String?, text: String) throws -> PadResult {
        try change(reference, keepsOld: true) { _ in text }
    }

    func appendToPad(_ reference: String?, text addition: String) throws -> PadResult {
        try change(reference) { current in
            guard !current.isEmpty else { return addition }
            return current + (current.hasSuffix("\n") ? "" : "\n") + addition
        }
    }

    func createPad(text: String, name: String?) throws -> PadResult {
        try update { document in
            let selected = document.selectedID
            var next = document.addingPad(defaultName: defaultName)
            let index = next.pads.count - 1
            if let name, !ScratchpadSupport.sanitizedPadName(name).isEmpty {
                next.pads[index].name = ScratchpadSupport.sanitizedPadName(name)
            }
            next.pads[index].text = text
            next.pads[index].modifiedAt = text.isEmpty ? nil : now()
            next.selectedID = selected
            document = next
            return PadResult(pad: next.pads[index], selectedID: next.selectedID)
        }
    }

    func renamePad(_ reference: String?, name: String) throws -> PadResult {
        let proposed = ScratchpadSupport.sanitizedPadName(name)
        guard !proposed.isEmpty else { throw Failure(message: "The name is empty.") }
        return try update { document in
            let pad = try find(reference, in: document)
            guard let next = document.renaming(pad.id, to: proposed) else {
                throw Failure(message: "Could not rename the pad.")
            }
            document = next
            let updated = next.pads.first(where: { $0.id == pad.id })!
            return PadResult(pad: updated, selectedID: next.selectedID)
        }
    }

    func deletePad(_ reference: String?) throws -> ScratchpadPad {
        try update { document in
            let pad = try find(reference, in: document)
            guard let next = document.removing(pad.id) else {
                throw Failure(message: "That is the only pad, and the last pad cannot be closed. Use `write` to empty it instead.")
            }
            document = next
            keepDeleted(pad.text, name: pad.name)
            return pad
        }
    }

    // MARK: - Formatting

    func displayTitle(_ pad: ScratchpadPad) -> String {
        ScratchpadSupport.displayTitle(of: pad, defaultName: defaultName)
    }

    func title(_ pad: ScratchpadPad) -> String {
        "\"\(displayTitle(pad))\""
    }

    func formatList(_ document: ScratchpadDocument) -> String {
        var lines = ["\(document.pads.count) \(document.pads.count == 1 ? "pad" : "pads"):"]
        for pad in document.pads { lines.append("- " + header(pad, document)) }
        return lines.joined(separator: "\n")
    }

    func header(_ pad: ScratchpadPad, _ document: ScratchpadDocument) -> String {
        var parts = ["id \(pad.id.uuidString)"]
        if !ScratchpadSupport.isGeneratedName(pad.name, defaultName: defaultName) {
            parts.append("name \"\(pad.name)\"")
        }
        let words = ScratchpadSupport.wordCount(pad.text)
        parts.append("\(words) \(words == 1 ? "word" : "words")")
        if let edited = pad.modifiedAt { parts.append("edited \(ISO8601DateFormatter().string(from: edited))") }
        if pad.id == document.selectedID { parts.append("open in the window") }
        if pad.isPinned { parts.append("pinned") }
        return title(pad) + " (" + parts.joined(separator: ", ") + ")"
    }

    func formatSearch(_ result: SearchResult) -> String {
        guard !result.matches.isEmpty else { return "No pad contains \"\(result.query)\"." }
        var output: [String] = []
        for match in result.matches {
            output.append("\(title(match.pad)) (id \(match.pad.id.uuidString)):")
            output += match.lines.prefix(20).map { "  \($0.line): \($0.text)" }
            if match.lines.count > 20 { output.append("  … \(match.lines.count - 20) more") }
        }
        return output.joined(separator: "\n")
    }

    func padJSON(_ pad: ScratchpadPad, selectedID: UUID, includeText: Bool = false) -> [String: Any] {
        var object: [String: Any] = [
            "id": pad.id.uuidString,
            "title": displayTitle(pad),
            "name": pad.name,
            "customName": !ScratchpadSupport.isGeneratedName(pad.name, defaultName: defaultName),
            "wordCount": ScratchpadSupport.wordCount(pad.text),
            "selected": pad.id == selectedID,
            "pinned": pad.isPinned,
        ]
        if let edited = pad.modifiedAt {
            object["modifiedAt"] = ISO8601DateFormatter().string(from: edited)
        }
        if includeText {
            object["text"] = pad.text
        }
        return object
    }

    /// By id, then exact name or title, then a title that starts with the
    /// reference, ignoring case. Nil picks the pad open in the window.
    func find(_ reference: String?, in document: ScratchpadDocument) throws -> ScratchpadPad {
        let key = reference?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { return document.pads.first(where: { $0.id == document.selectedID }) ?? document.pads[0] }
        if let id = UUID(uuidString: key), let pad = document.pads.first(where: { $0.id == id }) { return pad }
        let folded = key.lowercased()
        let titleOf = { (pad: ScratchpadPad) in
            ScratchpadSupport.displayTitle(of: pad, defaultName: defaultName).lowercased()
        }
        let exact = document.pads.filter { $0.name.lowercased() == folded || titleOf($0) == folded }
        let matches = exact.isEmpty ? document.pads.filter { titleOf($0).hasPrefix(folded) } : exact
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty { throw Failure(message: "No pad matches \"\(key)\". " + formatList(document)) }
        throw Failure(message: "\"\(key)\" matches more than one pad; use its id. "
                      + matches.map { "\(title($0)): \($0.id.uuidString)" }.joined(separator: "; "))
    }

    // MARK: - Writing

    /// One locked read-modify-write of the whole document.
    private func update<T>(_ body: (inout ScratchpadDocument) throws -> T) throws -> T {
        guard PrivateFileStore.createDirectory(at: directory, container: directory) else {
            throw Failure(message: "Could not open the notes folder.")
        }
        return try ScratchpadSync.withLock(in: directory) {
            var document = (ScratchpadSync.readDocument(in: directory) ?? .initial(defaultName: defaultName))
                .sanitized(defaultName: defaultName)
            let value = try body(&document)
            guard let data = document.encoded(),
                  PrivateFileStore.write(data, to: directory.appendingPathComponent(ScratchpadSync.documentName))
            else { throw Failure(message: "Could not save the notes.") }
            return value
        }
    }

    /// Changes one pad's text. Text lost the way the app would keep it (a
    /// big cut, the pad emptied, a picture gone), or any text `write`
    /// replaces, goes to Recently Deleted.
    private func change(_ reference: String?, keepsOld: Bool = false,
                        _ edit: (String) throws -> String) throws -> PadResult {
        try update { document in
            let pad = try find(reference, in: document)
            guard let index = document.pads.firstIndex(where: { $0.id == pad.id }) else {
                return PadResult(pad: pad, selectedID: document.selectedID)
            }
            let new = try edit(pad.text)
            guard new != pad.text else {
                return PadResult(pad: pad, selectedID: document.selectedID)
            }
            let replaced = keepsOld && !pad.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if replaced || ScratchpadRecovery.shouldKeep(old: pad.text, new: new) {
                keepDeleted(pad.text, name: pad.name)
            }
            document.pads[index].text = new
            document.pads[index].modifiedAt = new.isEmpty ? nil : now()
            return PadResult(pad: document.pads[index], selectedID: document.selectedID)
        }
    }

    /// Called inside the document lock, which also guards this file.
    private func keepDeleted(_ text: String, name: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = ScratchpadDeletedText(id: UUID(), name: name, text: text, deletedAt: now())
        let entries = ScratchpadRecovery.adding(entry, to: ScratchpadSync.readDeleted(in: directory), now: now())
        ScratchpadSync.writeDeleted(entries, in: directory)
    }
}
