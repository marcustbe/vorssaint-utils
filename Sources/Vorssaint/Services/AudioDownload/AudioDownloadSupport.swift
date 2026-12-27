// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Reading yt-dlp's output and the clipboard. Pure, so the rules are testable.
enum AudioDownloadSupport {
    static let defaultFolder = "~/Movies/Transcribe"

    /// Audio only (MP3) or the whole video with its sound (MP4).
    enum Mode: String, CaseIterable, Identifiable {
        case audio, video
        var id: String { rawValue }
    }

    /// MP3 quality: yt-dlp's best VBR, or a fixed bitrate for smaller files.
    enum AudioQuality: String, CaseIterable, Identifiable {
        case best, high, standard
        var id: String { rawValue }

        var ytdlpValue: String {
            switch self {
            case .best: return "0"
            case .high: return "192K"
            case .standard: return "128K"
            }
        }
    }

    /// Highest video resolution to fetch; best takes whatever is largest.
    enum VideoQuality: String, CaseIterable, Identifiable {
        case best, p2160, p1440, p1080, p720, p480
        var id: String { rawValue }

        var maxHeight: Int? {
            switch self {
            case .best: return nil
            case .p2160: return 2160
            case .p1440: return 1440
            case .p1080: return 1080
            case .p720: return 720
            case .p480: return 480
            }
        }
    }

    static var savedMode: Mode {
        Mode(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.audioDownloadMode) ?? "") ?? .audio
    }

    static var savedAudioQuality: AudioQuality {
        AudioQuality(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.audioDownloadAudioQuality) ?? "") ?? .best
    }

    static var savedVideoQuality: VideoQuality {
        VideoQuality(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.audioDownloadVideoQuality) ?? "") ?? .p1080
    }

    /// The clipboard's text as a web address, or nil. Links copied from rich
    /// text can carry the HTML form of "&".
    static func videoURL(fromClipboard text: String) -> URL? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&amp;", with: "&")
        guard !cleaned.isEmpty, !cleaned.contains(where: \.isWhitespace),
              let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    enum Line: Equatable {
        case progress(Double)
        case file(String)
        case error(String)
        case other
    }

    /// One line yt-dlp printed with the progress and print templates below.
    static func parse(_ raw: String) -> Line {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("download:") {
            let value = line.dropFirst("download:".count)
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "%", with: "")
            return Double(value).map { .progress(min(max($0 / 100, 0), 1)) } ?? .other
        }
        if line.hasPrefix("filepath:") {
            return .file(String(line.dropFirst("filepath:".count)))
        }
        if line.hasPrefix("ERROR:") {
            return .error(line.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces))
        }
        return .other
    }

    static func arguments(url: URL, folder: String, ffmpeg: String,
                          mode: Mode = .audio, audioQuality: AudioQuality = .best,
                          videoQuality: VideoQuality = .best) -> [String] {
        let format: [String]
        switch mode {
        case .audio:
            format = ["-f", "bestaudio/best",
                      "-x", "--audio-format", "mp3", "--audio-quality", audioQuality.ytdlpValue]
        case .video:
            // Largest picture up to the cap; at equal size H.264 + AAC, so the
            // MP4 opens in QuickTime and Premiere.
            let resolution = videoQuality.maxHeight.map { "res:\($0)" } ?? "res"
            format = ["-f", "bv*+ba/b",
                      "-S", "\(resolution),vcodec:h264,acodec:aac",
                      "--merge-output-format", "mp4"]
        }
        return [
            "--no-playlist", "--newline", "--progress",
            "--progress-delta", "0.2",
            "--progress-template", "download:download:%(progress._percent_str)s",
            "--print", "after_move:filepath:%(filepath)s",
        ] + format + [
            "--embed-metadata",
            "--ffmpeg-location", ffmpeg,
            "-o", (folder as NSString).appendingPathComponent("%(title)s.%(ext)s"),
            url.absoluteString,
        ]
    }

    static func tool(_ name: String) -> String? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
