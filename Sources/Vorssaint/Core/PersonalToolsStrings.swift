// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// English only in this fork: both tools were added for one user.
struct TrackpadToggleStrings {
    let pageTitle = "Built-in Trackpad Toggle"
    let hubDescription = "Turn the MacBook’s built-in trackpad off and on with one shortcut, so a palm on the trackpad never moves the pointer while you use a mouse."
    let toggleButton = "Turn Trackpad Off"
    let enableButton = "Turn Trackpad On"
    let caption = "Works through Karabiner-Elements, which must be installed and opened once. Clicks and movement from the built-in trackpad are dropped until you turn it back on."
    let disabledHUD = "Built-in trackpad off"
    let enabledHUD = "Built-in trackpad on"
    let karabinerMissing = "Open Karabiner-Elements once first"
    let karabinerUnreadable = "Couldn’t read Karabiner’s settings"
    let karabinerWriteFailed = "Couldn’t update Karabiner’s settings"
    let statusOff = "The built-in trackpad is off."
}

struct AudioDownloadStrings {
    let pageTitle = "Download Audio for Transcription"
    let hubDescription = "Copy a video link, press the shortcut, and the audio lands in a folder as an MP3, ready for transcription."
    let downloadButton = "Download Copied Link"
    let panelTitle = "Download Audio"
    var panelCaption: String {
        AudioDownloadSupport.savedMode == .video
            ? "Saves the copied video link as an MP4" : "Saves the copied video link as an MP3"
    }
    var caption: String {
        AudioDownloadSupport.savedMode == .video
            ? "Downloads the video link on the clipboard as an MP4 with sound. Needs yt-dlp and FFmpeg from Homebrew."
            : "Downloads the audio of the video link on the clipboard as an MP3. Needs yt-dlp and FFmpeg from Homebrew."
    }
    let modeLabel = "Download"
    func modeTitle(_ mode: AudioDownloadSupport.Mode) -> String {
        switch mode {
        case .audio: return "Audio only (MP3)"
        case .video: return "Video and audio (MP4)"
        }
    }
    let audioQualityLabel = "Audio quality"
    func audioQualityTitle(_ quality: AudioDownloadSupport.AudioQuality) -> String {
        switch quality {
        case .best: return "Best"
        case .high: return "192 kbps"
        case .standard: return "128 kbps (smaller)"
        }
    }
    let videoQualityLabel = "Video quality"
    let videoQualityCaption = "Up to 1080p comes as H.264, which opens in QuickTime and Premiere. Above 1080p YouTube only has VP9 or AV1, which Premiere may not open."
    func videoQualityTitle(_ quality: AudioDownloadSupport.VideoQuality) -> String {
        switch quality {
        case .best: return "Best available"
        case .p2160: return "Up to 4K"
        case .p1440: return "Up to 1440p"
        case .p1080: return "Up to 1080p"
        case .p720: return "Up to 720p"
        case .p480: return "Up to 480p"
        }
    }
    let folderLabel = "Save to"
    let chooseFolder = "Choose…"
    let starting = "Starting download"
    func downloading(_ mode: AudioDownloadSupport.Mode) -> String {
        mode == .video ? "Downloading video" : "Downloading audio"
    }
    func converting(_ mode: AudioDownloadSupport.Mode) -> String {
        mode == .video ? "Merging video and audio" : "Converting to MP3"
    }
    let finished = "Download completed"
    let noURL = "Copy a video URL"
    let ytdlpMissing = "yt-dlp is missing"
    let ffmpegMissing = "FFmpeg is missing"
    let alreadyRunning = "A download is already running"
    func failed(_ mode: AudioDownloadSupport.Mode) -> String {
        mode == .video ? "Couldn’t download the video" : "Couldn’t download the audio"
    }
    let showInFinder = "Show in Finder"
    let cancel = "Cancel"
    let dismiss = "Close"
}

extension FeatureStrings {
    static func trackpadToggle(_ language: AppLanguage) -> TrackpadToggleStrings { TrackpadToggleStrings() }
    static func audioDownload(_ language: AppLanguage) -> AudioDownloadStrings { AudioDownloadStrings() }
}

/// English only in this fork, like the tools above.
struct TrackpadFlipStrings {
    let pageTitle = "Trackpad Flip"
    let hubDescription = "Turn an external Magic Trackpad 180° so you can use it the other way round. The pointer, scrolling and gestures all follow."
    let toggle = "Flip external trackpad"
    let caption = "Turns the Magic Trackpad 180°. The built-in trackpad is never changed."
    let noTrackpad = "No external trackpad connected."
    let failed = "The trackpad didn’t accept the flip. Try turning it off and on again."
    func flipped(_ name: String) -> String { "\(name) is flipped." }
    func found(_ name: String) -> String { "\(name) connected." }
}

extension FeatureStrings {
    static func trackpadFlip(_ language: AppLanguage) -> TrackpadFlipStrings { TrackpadFlipStrings() }
}

/// English only in this fork, like the tools above.
struct SideButtonScrollStrings {
    let title = "Scroll with the side buttons"
    let caption = "Hold ⌘ and press the front side button of a Logitech mouse to scroll up, the rear one to scroll down. Keep it pressed to keep scrolling. Needs Logi Options+ with Delete on the front button and Return on the rear one."
}

extension FeatureStrings {
    static func sideButtonScroll(_ language: AppLanguage) -> SideButtonScrollStrings { SideButtonScrollStrings() }
}

/// English only in this fork, like the tools above.
struct RightButtonLeftClickStrings {
    let title = "Right button as left click"
    let caption = "On the Logitech Lift, right button left-clicks and wheel click right-clicks."
    let panelCaption = "Logitech Lift: right button left-clicks, wheel click right-clicks."
    let exceptionsCaption = "Right button stays right click while any of these apps is in front. Wheel click still right-clicks."
}

extension FeatureStrings {
    static func rightButtonLeftClick(_ language: AppLanguage) -> RightButtonLeftClickStrings { RightButtonLeftClickStrings() }
}

/// English only in this fork, like the tools above.
struct FinderCopyPathStrings {
    let toggle = "Paste Finder copies as paths in other apps"
    let caption = "After ⌘C in Finder, pasting in Finder still pastes the files, and pasting in any other app gives their full paths as text, one per line."
}

/// English only in this fork, like the other tools added for Marcus.
enum CaptureStrings {
    static let pageTitle = "Capture"
    static let hubDescription = "Region, window and full-screen screenshots through macOS’s own screenshot tool, saved to a folder and copied, plus text capture that copies the text in an area."
    static let caption = "Uses macOS’s own screenshot tool. Pictures are saved to the folder and copied; Text copies the text in the area you select. Explain records the screen and your voice until you press it again, then pastes what you said with frames marking your pointer."
    static let folderLabel = "Save to"
    static let chooseFolder = "Choose…"
    static let shortcutsToggle = "Capture shortcuts"
    static let shutterSound = "Play the shutter sound"
    static let explainLanguage = "Explain speech"
    static let explainPenKey = "Draw while holding"
    static let explainPenToggleCaption = "\(ExplainPenKey.toggleShortcut) toggles the pen, \(ExplainPenKey.textShortcut) writes text where you click and \(ExplainPenKey.pauseShortcut) pauses or resumes while recording. Drawings fade after a few seconds; hold ⇧ while you draw to keep them until you let go."
    static let explainWords = "Names Explain should know"
    static let explainWordsEdit = "Edit…"
    static let explainWordsHint = "Names and Danish words, separated by commas"
    static let explainVoiceDisplay = "Show my voice while recording"
    static let explainMutesSound = "Mute sound while Explain records"
}
