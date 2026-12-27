// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

// Text capture's OCR helper (`--capture-ocr <png>`): a fresh process per
// capture that reads the image and exits before anything else starts.
CaptureOCR.runHelperIfRequested(CommandLine.arguments)

// Scripts and AI tools reading and editing the scratchpad's notes
// (`scratchpad <command>`): touches only the notes files under the same lock
// as the app and exits immediately.
ScratchpadCLI.runIfRequested(CommandLine.arguments)

// Scripts and agents running the Command Bar's actions (`--list`, `--run`,
// `--screen-off`): asks the running app, prints its answer and exits.
CommandBarCLI.runIfRequested(CommandLine.arguments)

// Select backup mode before cleanup and diagnostic arguments can act. Invalid
// backup commands must leave files, input mappings and recovery journals alone.
if let command = SettingsBackupSupport.command(in: CommandLine.arguments) {
    SettingsBackup.runCommandAndExit(command)
}

SuperKeyMappingGuard.runIfRequestedAndExit()
Defaults.register()
let configuredFeatureKeys = SettingsBackup.applyConfigFileAtLaunch()
NotchControlItem.keyboardLightIsSupported = { BrightnessService.keyboardLightIsSupported }
MouseAccelerationGuard.runIfRequestedAndExit()
MouseAccelerationService.recoverPendingAtLaunch()

if CommandLine.arguments.contains("--selftest") {
    SelfTest.runAndExit()
}
if CommandLine.arguments.contains("--sensors") {
    SensorDump.runAndExit()
}
if CommandLine.arguments.contains("--uninstall") {
    Uninstaller.runAndExit()
}

#if VORSSAINT_DEVELOPMENT
// A probe mode on its own would otherwise launch the whole app, and TCC kills
// that from a shell whose host app lacks a Bluetooth usage description. The
// commands above come first, so `--selftest` beside a probe mode runs the
// selftest, not the probe.
if NotchPresentationProbe.isRequested(by: CommandLine.arguments) {
    NotchPresentationProbe.runAndExit()
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
delegate.configuredFeatureKeys = configuredFeatureKeys
app.delegate = delegate
app.run()
