// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct DiskSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var protection = DiskProtectionService.shared
    @Environment(\.colorScheme) private var colorScheme
    var collapsible = true
    @AppStorage(DefaultsKey.monitorGraphDisk) private var showGraph = true
    @AppStorage(DefaultsKey.monitorDiskUsage) private var diskUsage = true
    @AppStorage(DefaultsKey.monitorDiskActivity) private var diskActivity = true
    @AppStorage(DefaultsKey.monitorDiskSMART) private var diskSMART = false
    @AppStorage(DefaultsKey.monitorDiskProtection) private var diskProtection = true
    @AppStorage(DefaultsKey.monitorDiskTools) private var diskTools = false
    @AppStorage(DefaultsKey.panelDiskOrder) private var diskOrderRaw = ""
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @State private var draggingBlock: Block?
    @State private var selectedDiskID: String?
    @State private var detailsExpanded = false

    private enum Block: String, PanelOrderItem { case usage, activity, smart, protection, tools }

    var body: some View {
        PanelSection(.disk, title: l10n.s.diskSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            VStack(spacing: PanelMonitorMetrics.cardSpacing) {
                if disks.isEmpty {
                    Text(l10n.s.diskNoDisks)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monitorCard()
                } else {
                    // With the usage cards hidden, a plain list stays where
                    // there is a disk to pick or eject.
                    if !editing, !diskUsage, disks.count > 1 || disks.contains(where: \.canEject) {
                        diskCards
                    }
                    PanelCardStack(items: blocks(editing: editing), editing: editing,
                                   order: blockOrderBinding, dragging: $draggingBlock,
                                   isFact: isFact, card: card, editRow: editRow)
                }
            }
            .onAppear(perform: ensureSelectedDisk)
            .onChange(of: disks.map(\.id)) { _, _ in ensureSelectedDisk() }
        }
    }

    private var disks: [DiskDeviceReading] {
        monitor.panelSnapshot.disk?.devices ?? []
    }

    private var selectedDisk: DiskDeviceReading? {
        if let selectedDiskID,
           let disk = disks.first(where: { $0.id == selectedDiskID }) {
            return disk
        }
        return disks.first
    }

    private var ejectableDisks: [DiskDeviceReading] {
        var seen = Set<String>()
        return disks.filter { disk in
            guard disk.canEject, let id = disk.ejectBSDName else { return false }
            guard !protection.isExcluded(disk: disk) else { return false }
            return seen.insert(id).inserted
        }
    }

    private func ensureSelectedDisk() {
        guard !disks.isEmpty else {
            selectedDiskID = nil
            return
        }
        if selectedDiskID == nil || !disks.contains(where: { $0.id == selectedDiskID }) {
            selectedDiskID = disks.first?.id
        }
    }

    private var orderedBlocks: [Block] {
        _ = diskOrderRaw
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelDiskOrder)
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelDiskOrder)
        }
    }

    private func blocks(editing: Bool) -> [Block] {
        editing ? orderedBlocks : orderedBlocks.filter(isVisible)
    }

    private func isFact(_ block: Block) -> Bool { block != .usage && block != .activity }

    private func isVisible(_ block: Block) -> Bool {
        switch block {
        case .usage: return diskUsage
        case .activity: return diskActivity
        case .smart: return diskSMART
        // One disk ejects from its own row; the button is for several.
        case .protection: return diskProtection && ejectableDisks.count > 1
        case .tools: return diskTools
        }
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelDiskOrder)
        diskOrderRaw = ""
        diskUsage = true
        diskActivity = true
        diskSMART = false
        diskProtection = true
        diskTools = false
    }

    @ViewBuilder
    private func card(_ block: Block) -> some View {
        if let disk = selectedDisk {
            switch block {
            case .usage: diskCards
            case .activity: activityCard(disk)
            case .smart: healthRow(disk)
            case .protection: ejectAllButton
            case .tools: toolButtons(disk)
            }
        }
    }

    @ViewBuilder
    private func editRow(_ block: Block) -> some View {
        switch block {
        case .usage:
            PanelEditRow(title: l10n.s.monitorItemDiskUsage, systemImage: "internaldrive", isVisible: $diskUsage)
        case .activity:
            PanelEditRow(title: l10n.s.monitorItemDiskActivity, systemImage: "arrow.up.arrow.down",
                         isVisible: $diskActivity)
        case .smart:
            PanelEditRow(title: l10n.s.monitorItemDiskSMART, systemImage: "checkmark.shield", isVisible: $diskSMART)
        case .protection:
            PanelEditRow(title: l10n.s.diskEjectAll, systemImage: "eject", isVisible: $diskProtection)
        case .tools:
            PanelEditRow(title: l10n.s.monitorItemDiskTools, systemImage: "folder", isVisible: $diskTools)
        }
    }

    // MARK: Disks

    /// Two disks to a row, so several stay short; one alone gets the full width.
    private var diskCards: some View {
        VStack(spacing: PanelMonitorMetrics.cardSpacing) {
            ForEach(Array(stride(from: 0, to: disks.count, by: 2)), id: \.self) { start in
                HStack(spacing: PanelMonitorMetrics.cardSpacing) {
                    ForEach(disks[start..<min(start + 2, disks.count)]) { disk in
                        diskCard(disk)
                    }
                }
            }
        }
    }

    /// With several disks a click picks the one the rest of the page is about.
    private func diskCard(_ disk: DiskDeviceReading) -> some View {
        Button {
            selectedDiskID = disk.id
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if diskUsage {
                    PanelReadingHeader(title: disk.name, value: MetricFormat.percent(disk.usedFraction),
                                       unit: l10n.s.diskUsed)
                    DiskUsageBar(fraction: disk.usedFraction)
                } else {
                    Text(disk.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                diskCaption(disk)
            }
            .monitorCard(selected: disks.count > 1 && disk.id == selectedDisk?.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(disk.id == selectedDisk?.id ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if disk.canEject {
                DiskSelectorEjectButton(state: protection.state(for: disk),
                                        idleHelp: l10n.s.diskEject,
                                        busyHelp: l10n.s.diskEjecting,
                                        readyHelp: l10n.s.diskReadyToRemove,
                                        failedHelp: l10n.s.diskEjectFailed) {
                    protection.eject(disk)
                }
                .padding(9)
            }
        }
    }

    private func diskCaption(_ disk: DiskDeviceReading) -> some View {
        let state = protection.state(for: disk)
        return Text(state.map(ejectCaption) ?? "\(MetricFormat.diskBytes(disk.freeBytes)) \(l10n.s.diskAvailable)")
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(state.map(ejectCaptionColor) ?? .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    // MARK: Activity

    private func activityCard(_ disk: DiskDeviceReading) -> some View {
        let read = monitor.panelSnapshot.diskReadHistory
        let write = monitor.panelSnapshot.diskWriteHistory
        let peak = MetricFormat.graphCeiling(max(read.max() ?? 0, write.max() ?? 0, 1), unitStep: 1024)
        return PanelRatePair(incoming: .init(label: l10n.s.diskRead,
                                             value: disk.readBytesPerSec.map(MetricFormat.bytesPerSec),
                                             history: read),
                             outgoing: .init(label: l10n.s.diskWrite,
                                             value: disk.writeBytesPerSec.map(MetricFormat.bytesPerSec),
                                             history: write),
                             showsGraph: showGraph,
                             ceiling: peak,
                             ceilingLabel: MetricFormat.bytesPerSec(peak))
            .monitorCard()
    }

    // MARK: Health and details

    /// Health and temperature on one line; the full list opens under it.
    private func healthRow(_ disk: DiskDeviceReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                detailsExpanded.toggle()
            } label: {
                PanelInfoRow(title: l10n.s.diskHealth, value: healthSummary(disk),
                             valueColor: isFailing(disk) ? .red : .primary) {
                    PanelDisclosureChevron(expanded: detailsExpanded)
                }
            }
            .buttonStyle(.plain)
            if detailsExpanded {
                VStack(spacing: 6) {
                    ForEach(details(of: disk), id: \.title) { fact in
                        PanelInfoRow(title: fact.title, value: fact.value)
                    }
                }
            }
        }
    }

    private func isFailing(_ disk: DiskDeviceReading) -> Bool {
        disk.smart?.status?.lowercased().contains("fail") == true
    }

    private func healthSummary(_ disk: DiskDeviceReading) -> String {
        guard let smart = disk.smart else { return "-" }
        let health = isFailing(disk) ? smart.status : smart.healthPercent.map { "\($0)%" } ?? smart.status
        return [health, smart.temperatureCelsius.map(formatTemperature)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func details(of disk: DiskDeviceReading) -> [(title: String, value: String)] {
        var facts: [(title: String, value: String)] = [
            (l10n.s.monitorItemDiskUsage,
             "\(MetricFormat.diskBytes(disk.usedBytes)) / \(MetricFormat.diskBytes(disk.totalBytes))")
        ]
        if let purgeable = disk.purgeableBytes, purgeable >= 500_000_000 {
            facts.append((l10n.s.diskPurgeable.localizedCapitalized, MetricFormat.diskBytes(purgeable)))
        }
        facts.append((disk.isInternal ? l10n.s.diskInternal : l10n.s.diskExternal, disk.fileSystem ?? "-"))
        facts.append((l10n.s.networkThisSession,
                      "↓\(MetricFormat.diskBytes(disk.totalReadBytes ?? 0))  ↑\(MetricFormat.diskBytes(disk.totalWrittenBytes ?? 0))"))
        guard let smart = disk.smart else { return facts }
        if let status = smart.status { facts.append((l10n.s.monitorItemDiskSMART, status)) }
        if let read = smart.totalReadBytes {
            facts.append((l10n.s.diskTotalRead, MetricFormat.diskBytesPrecise(read)))
        }
        if let written = smart.totalWrittenBytes {
            facts.append((l10n.s.diskTotalWritten, MetricFormat.diskBytesPrecise(written)))
        }
        if let cycles = smart.powerCycles { facts.append((l10n.s.diskPowerCycles, "\(cycles)")) }
        if let hours = smart.powerOnHours { facts.append((l10n.s.diskPowerOnHours, "\(hours)")) }
        return facts
    }

    // MARK: Eject all and tools

    private var ejectAllButton: some View {
        Button {
            protection.ejectAll(disks)
        } label: {
            Label(l10n.s.diskEjectAll, systemImage: "eject.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.panelBordered)
        .controlSize(.small)
    }

    private func ejectCaption(_ state: DiskEjectState) -> String {
        switch state {
        case .ejecting: return l10n.s.diskEjecting
        case .ready: return l10n.s.diskReadyToRemove
        case .failed: return l10n.s.diskEjectFailed
        }
    }

    private func ejectCaptionColor(_ state: DiskEjectState) -> Color {
        switch state {
        case .ejecting: return .secondary
        case .ready: return PanelMetricColor.green(for: colorScheme)
        case .failed: return PanelMetricColor.red(for: colorScheme)
        }
    }

    private func toolButtons(_ disk: DiskDeviceReading) -> some View {
        HStack(spacing: 8) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: disk.mountPath))
            } label: {
                Label(l10n.s.diskOpenInFinder, systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .help(disk.name)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Storage-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label(l10n.s.diskStorageSettings, systemImage: "gearshape")
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.panelBordered)
        .controlSize(.small)
    }

    private func formatTemperature(_ celsius: Double) -> String {
        MetricFormat.temperature(celsius, unit: displayTemperatureUnit)
    }

    private var displayTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }
}

private struct DiskSelectorEjectButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: DiskEjectState?
    let idleHelp: String
    let busyHelp: String
    let readyHelp: String
    let failedHelp: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon
                .frame(width: 18, height: 18)
                .background(Circle().glassFill(.primary(hovering && !busy ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .ejecting:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.55)
        case .ready:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PanelMetricColor.green(for: colorScheme))
        case .failed:
            Image(systemName: "eject.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PanelMetricColor.red(for: colorScheme))
        case .none:
            Image(systemName: "eject.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovering ? .primary : .secondary)
        }
    }

    private var busy: Bool {
        state == .ejecting
    }

    private var help: String {
        switch state {
        case .ejecting: return busyHelp
        case .ready: return readyHelp
        case .failed: return failedHelp
        case .none: return idleHelp
        }
    }
}

private struct DiskUsageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().glassFill(.primary(0.08))
                Capsule()
                    .fill(PanelMetricTint.load(fraction, normal: PanelMetricTint.disk))
                    .frame(width: max(3, proxy.size.width * min(1, max(0, fraction))))
                    .animation(.easeOut(duration: 0.4), value: fraction)
            }
        }
        .frame(height: 10)
    }
}
