// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Booth Mic's page: the standalone Booth app's controls, as Settings
/// sections. Choose "Booth Mic" as the microphone in OBS, Riverside or Zoom.
struct BoothSettings: View {
    @ObservedObject private var model = BoothService.shared

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.isOn) {
                    Text("Booth Mic")
                    Text(statusLine)
                }
                .toggleStyle(.switch)
                BoothLevelMeters(processor: model.engine.processor)
                    .frame(height: 58)
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    if model.micAccess == .denied {
                        Button("Open Microphone settings") { model.openMicPrivacy() }
                    }
                }
                if !model.driverInstalled {
                    LabeledContent("Install Booth Mic") {
                        Button(model.installing ? "Installing…" : "Install") { model.installDriver() }
                            .disabled(model.installing)
                    }
                }
            }

            Section("Input") {
                Picker("Device", selection: $model.inputUID) {
                    ForEach(model.inputDevices) { Text($0.name).tag($0.id) }
                    if model.selectedInput == nil { Text("Not connected").tag(model.inputUID) }
                }
                Picker("Channel", selection: $model.inputChannel) {
                    ForEach(0..<max(1, model.selectedInput?.inputChannels ?? 1), id: \.self) { channel in
                        Text("Input \(channel + 1)").tag(channel)
                    }
                }
            }

            Section("Sound") {
                Picker("Mode", selection: $model.autoLevel) {
                    Text("Auto level").tag(true)
                    Text("Manual").tag(false)
                }
                .pickerStyle(.segmented)
                if model.autoLevel {
                    Picker("Mic position", selection: $model.position) {
                        ForEach(BoothMicPosition.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Tone", selection: $model.tone) {
                        ForEach(BoothTone.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Loudness", selection: $model.loudness) {
                        ForEach(BoothLoudness.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Speed", selection: $model.adaptRate) {
                        ForEach(BoothAdaptRate.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } else {
                    LabeledContent("Gain \(signed(model.gain))") {
                        Slider(value: $model.gain, in: -12...36).frame(width: 180)
                    }
                    Picker("EQ", selection: $model.contour) {
                        ForEach(BoothEQContour.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Compression", selection: $model.compression) {
                        ForEach(BoothCompression.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Limiter", isOn: $model.limiter)
                }
            }

            Section("Fine tune") {
                LabeledContent("Warmth \(signed(model.warmth))") {
                    Slider(value: $model.warmth, in: -6...6).frame(width: 180)
                }
                LabeledContent("Clarity \(signed(model.clarity))") {
                    Slider(value: $model.clarity, in: -6...6).frame(width: 180)
                }
                Toggle("Reduce background noise", isOn: $model.gate)
                Toggle("Compare with unprocessed", isOn: $model.bypass)
            }

            Section("Output") {
                Toggle("Listen back", isOn: $model.monitor)
                Picker("Headphones", selection: $model.monitorUID) {
                    Text("Mac sound output (\(model.systemOutputName))").tag("")
                    Divider()
                    ForEach(model.outputDevices) { Text($0.name).tag($0.id) }
                    if !model.monitorUID.isEmpty && !model.outputDevices.contains(where: { $0.id == model.monitorUID }) {
                        Text("Not connected").tag(model.monitorUID)
                    }
                }
                .disabled(!model.monitor)
                if let problem = model.monitorProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshDevices() }
    }

    private var statusLine: String {
        if !model.isOn { return "Off" }
        if !model.driverInstalled { return "Install Booth Mic to start" }
        if model.running { return "Processing \(model.selectedInput?.name ?? "input")" }
        return "Not running"
    }

    private func signed(_ value: Double) -> String {
        abs(value) < 0.25 ? "0 dB"
            : String(format: "%+.1f dB", locale: nil, (value * 2).rounded() / 2).replacingOccurrences(of: ".0 dB", with: " dB")
    }
}
