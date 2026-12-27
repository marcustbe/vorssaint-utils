// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Which per-app breakdown is expanded in the System section.
enum BreakdownKind {
    case cpu, gpu, memory, energy, network

    func processRefreshInterval(configuredMonitorInterval: Int) -> TimeInterval {
        switch self {
        case .cpu, .gpu, .energy:
            return TimeInterval(Defaults.sanitizedMonitorInterval(configuredMonitorInterval))
        case .memory, .network:
            return 4
        }
    }
}

/// The "System" section of the panel: a card each for CPU, GPU and memory with
/// the number large and the temperature or memory pressure beside its name.
/// Tapping a card opens another under it with the top consumers of that
/// resource, its history and, for CPU, the load of each core.
struct SystemSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    var collapsible = true
    let showConnectedDevices: () -> Void
    @State private var expanded: BreakdownKind?
    @State private var cpuAppsExpanded = true
    @State private var breakdownRows: [ProcessUsage] = []
    @State private var breakdownIsLoading = false
    @State private var lastBreakdownRefresh = Date.distantPast
    private let breakdownLimit = 5
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @AppStorage(DefaultsKey.monitorGraphCPU) private var graphCPU = true
    @AppStorage(DefaultsKey.monitorGraphGPU) private var graphGPU = true
    @AppStorage(DefaultsKey.monitorGraphMemory) private var graphMemory = true
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorSysTemps) private var sysTemps = true
    @AppStorage(DefaultsKey.monitorSysCPU) private var sysCPU = true
    @AppStorage(DefaultsKey.monitorSysCPUCores) private var sysCPUCores = true
    @AppStorage(DefaultsKey.monitorSysGPU) private var sysGPU = true
    @AppStorage(DefaultsKey.monitorSysMemory) private var sysMemory = true
    @AppStorage(DefaultsKey.monitorSysAlerts) private var sysAlerts = true
    @AppStorage(DefaultsKey.monitorSysUptime) private var sysUptime = true
    @AppStorage(DefaultsKey.monitorSysConnectedDevices) private var sysConnectedDevices = true
    @AppStorage(DefaultsKey.panelSystemOrder) private var systemOrderRaw = ""
    @State private var draggingBlock: Block?

    var body: some View {
        PanelSection(.system, title: l10n.s.systemSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            PanelCardStack(items: blocks(editing: editing), editing: editing,
                           order: blockOrderBinding, dragging: $draggingBlock,
                           isFact: isFact, card: card, editRow: editRow)
        }
        .onReceive(monitor.$snapshot) { _ in
            guard let kind = expanded,
                  Date().timeIntervalSince(lastBreakdownRefresh) >= kind.processRefreshInterval(
                      configuredMonitorInterval: monitorInterval
                  ) * 0.8
            else { return }
            refreshBreakdown()
        }
        .onDisappear {
            expanded = nil
            breakdownRows = []
            breakdownIsLoading = false
        }
    }

    /// Card subsections, in order, filtered by the per-item toggles (and whether a
    /// battery exists). Drives divider interleaving so only rendered blocks get one.
    private enum Block: String, PanelOrderItem { case temps, usage, memory, alerts, uptime, connectedDevices }

    // Hub availability per metric family: an unavailable metric leaves the
    // card entirely, including the edit-mode hidden rows.
    private var cpuAvailable: Bool { AppFeature.monitorCPU.isAvailable }
    private var gpuAvailable: Bool { AppFeature.monitorGPU.isAvailable }
    private var memoryAvailable: Bool { AppFeature.monitorMemory.isAvailable }

    private var usageVisible: Bool {
        (sysCPU && cpuAvailable) || (sysGPU && gpuAvailable)
    }

    private var visibleBlocks: [Block] {
        orderedBlocks.filter { isBlockAvailable($0) && isVisible($0) }
    }

    private func isFact(_ block: Block) -> Bool { block == .uptime || block == .connectedDevices }

    // A temperature sits beside its component's name; it only gets a card of
    // its own when that component's usage is hidden.
    private var cpuTemperatureStandsAlone: Bool { cpuAvailable && !sysCPU }
    private var gpuTemperatureStandsAlone: Bool { gpuAvailable && !sysGPU }

    private func blocks(editing: Bool) -> [Block] {
        editing ? orderedBlocks.filter(isBlockAvailable) : visibleBlocks
    }

    private func isBlockAvailable(_ block: Block) -> Bool {
        switch block {
        case .temps, .usage: return cpuAvailable || gpuAvailable
        case .memory: return memoryAvailable
        case .connectedDevices: return AppFeature.connectedDevices.isAvailable
        case .alerts, .uptime: return true
        }
    }

    private var orderedBlocks: [Block] {
        _ = systemOrderRaw
        // Alert rules are configured in Settings. Keeping them out of the panel
        // avoids presenting the same controls twice.
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelSystemOrder).filter { $0 != .alerts }
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelSystemOrder)
        }
    }

    private func isVisible(_ block: Block) -> Bool {
        switch block {
        case .temps: return sysTemps && (cpuTemperatureStandsAlone || gpuTemperatureStandsAlone)
        case .usage: return usageVisible
        case .memory: return sysMemory
        case .alerts: return sysAlerts
        case .uptime: return sysUptime
        case .connectedDevices: return sysConnectedDevices
        }
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelSystemOrder)
        systemOrderRaw = ""
        sysTemps = true
        sysCPU = true
        sysCPUCores = true
        sysGPU = true
        sysMemory = true
        sysAlerts = true
        sysUptime = true
        sysConnectedDevices = true
    }

    @ViewBuilder
    private func card(_ block: Block) -> some View {
        switch block {
        case .temps: temperatureCards
        case .usage: usageCards
        case .memory: memoryCards
        case .alerts: EmptyView()
        case .uptime: uptimeRow
        case .connectedDevices: connectedDevicesRow
        }
    }

    @ViewBuilder
    private func editRow(_ block: Block) -> some View {
        switch block {
        case .temps:
            PanelEditRow(title: l10n.s.temperatures, systemImage: "thermometer.medium", isVisible: $sysTemps)
        case .usage:
            VStack(spacing: 8) {
                if cpuAvailable {
                    PanelEditRow(title: l10n.s.cpuLabel, systemImage: "cpu", isVisible: $sysCPU)
                }
                if gpuAvailable {
                    PanelEditRow(title: l10n.s.gpuLabel, systemImage: "rectangle.connected.to.line.below",
                                 isVisible: $sysGPU)
                }
            }
        case .memory:
            PanelEditRow(title: l10n.s.memorySection, systemImage: "memorychip", isVisible: $sysMemory)
        case .alerts:
            EmptyView()
        case .uptime:
            PanelEditRow(title: l10n.s.monitorItemUptime, systemImage: "clock", isVisible: $sysUptime)
        case .connectedDevices:
            PanelEditRow(title: FeatureStrings.connectedDevices(l10n.language).title,
                         systemImage: "cable.connector", isVisible: $sysConnectedDevices)
        }
    }

    // MARK: Connected devices

    /// Opens the device list.
    private var connectedDevicesRow: some View {
        let strings = FeatureStrings.connectedDevices(l10n.language)
        let count = monitor.panelSnapshot.connectedDevices.count
        return Button(action: showConnectedDevices) {
            PanelInfoRow(title: strings.title, value: "\(count)") {
                PanelDisclosureChevron(expanded: false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings.title)
        .accessibilityValue(strings.formattedCount(count))
    }

    // MARK: Per-app breakdown

    private func toggleBreakdown(_ kind: BreakdownKind) {
        if expanded == kind {
            expanded = nil
            breakdownRows = []
            breakdownIsLoading = false
        } else {
            expanded = kind
            breakdownRows = ProcessUsageService.shared.cachedTop(
                kind, limit: breakdownLimit, maxAge: kind == .gpu ? 18 : .infinity) ?? []
            refreshBreakdown()
        }
    }

    /// Opening the folded CPU apps list starts from the same recent reading
    /// expanding a row does, not from rows kept while it was folded.
    private func toggleCPUApps() {
        cpuAppsExpanded.toggle()
        if cpuAppsExpanded {
            breakdownRows = ProcessUsageService.shared.cachedTop(.cpu, limit: breakdownLimit) ?? []
        }
        refreshBreakdown()
    }

    private func refreshBreakdown() {
        guard let kind = expanded, kind != .cpu || !sysCPUCores || cpuAppsExpanded else { return }
        lastBreakdownRefresh = Date()
        breakdownIsLoading = breakdownRows.isEmpty
        let sampleInterval = percentageSampleInterval
        let cpuPercentage = monitor.snapshot.cpuUsage.map { $0 * 100 }
        let gpuPercentage = monitor.snapshot.gpuUsage.map { $0 * 100 }
        DispatchQueue.global(qos: .utility).async {
            let rows = ProcessUsageService.shared.top(kind,
                                                      limit: breakdownLimit,
                                                      sampleInterval: sampleInterval,
                                                      cpuPercentage: cpuPercentage,
                                                      gpuPercentage: gpuPercentage)
            DispatchQueue.main.async {
                guard expanded == kind else { return }
                breakdownIsLoading = false
                if !rows.isEmpty || breakdownRows.isEmpty {
                    breakdownRows = rows
                }
            }
        }
    }

    private var percentageSampleInterval: TimeInterval {
        TimeInterval(Defaults.sanitizedMonitorInterval(monitorInterval))
    }

    private func breakdownList(for kind: BreakdownKind, tint: Color) -> some View {
        PanelProcessList(rows: breakdownRows, placeholder: l10n.s.breakdownMeasuring,
                         reservedRows: kind == .gpu ? 3 : breakdownLimit, tint: tint) {
            breakdownValue($0, for: kind)
        }
    }

    /// The history line at the top of an opened card.
    @ViewBuilder
    private func history(_ values: [Double], shown: Bool, tint: Color) -> some View {
        if shown {
            Sparkline(values: values, color: tint, maxValue: 1)
                .frame(height: 36)
                .graphCeilingLabel(MetricFormat.percent(1))
        }
    }

    private func breakdownValue(_ row: ProcessUsage, for kind: BreakdownKind) -> String {
        kind == .memory ? formatMemory(UInt64(row.value))
                        : String(format: "%.1f%%", locale: MetricFormat.locale, row.value)
    }

    // MARK: Temperatures

    private var temperatureCards: some View {
        HStack(spacing: PanelMonitorMetrics.cardSpacing) {
            if cpuTemperatureStandsAlone {
                PanelReadingHeader(title: l10n.s.cpuLabel,
                                   value: monitor.panelSnapshot.cpuTemperature.map(formatTemperature) ?? "-")
                    .monitorCard()
            }
            if gpuTemperatureStandsAlone {
                PanelReadingHeader(title: l10n.s.gpuLabel,
                                   value: monitor.panelSnapshot.gpuTemperature.map(formatTemperature) ?? "-")
                    .monitorCard()
            }
        }
    }

    private func formatTemperature(_ celsius: Double) -> String {
        MetricFormat.temperature(celsius, unit: displayTemperatureUnit)
    }

    private var displayTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }

    // MARK: Hardware usage

    private var usageCards: some View {
        let snapshot = monitor.panelSnapshot
        return VStack(spacing: PanelMonitorMetrics.cardSpacing) {
            HStack(spacing: PanelMonitorMetrics.cardSpacing) {
                if sysCPU, cpuAvailable {
                    usageCard(.cpu, title: l10n.s.cpuLabel, fraction: snapshot.cpuUsage,
                              temperature: snapshot.cpuTemperature, tint: PanelMetricTint.cpu)
                }
                if sysGPU, gpuAvailable {
                    usageCard(.gpu, title: l10n.s.gpuLabel, fraction: snapshot.gpuUsage,
                              temperature: snapshot.gpuTemperature, tint: PanelMetricTint.gpu)
                }
            }
            if expanded == .cpu, sysCPU {
                cpuDetailCard
            } else if expanded == .gpu, sysGPU {
                VStack(alignment: .leading, spacing: 10) {
                    history(snapshot.gpuHistory, shown: graphGPU, tint: PanelMetricTint.gpu)
                    breakdownList(for: .gpu, tint: PanelMetricTint.gpu)
                }
                .monitorCard()
            }
        }
    }

    private func usageCard(_ kind: BreakdownKind, title: String, fraction: Double?,
                           temperature: Double?, tint: Color) -> some View {
        Button { toggleBreakdown(kind) } label: {
            VStack(alignment: .leading, spacing: 8) {
                PanelReadingHeader(title: title,
                                   note: sysTemps ? temperature.map(formatTemperature) : nil,
                                   value: fraction.map(MetricFormat.percent) ?? "-")
                PanelTickMeter(fraction: fraction ?? 0,
                               color: PanelMetricTint.load(fraction ?? 0, normal: tint))
            }
            .monitorCard(selected: expanded == kind)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The apps list folds only under the per-core bars; without them the card
    /// goes straight to its apps, like GPU and memory.
    private var cpuDetailCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            history(monitor.panelSnapshot.cpuHistory, shown: graphCPU, tint: PanelMetricTint.cpu)
            if sysCPUCores {
                if !monitor.panelSnapshot.cpuCoreUsage.isEmpty {
                    CPUCoreMatrix(usage: monitor.panelSnapshot.cpuCoreUsage)
                }
                Button {
                    toggleCPUApps()
                } label: {
                    PanelInfoRow(title: FeatureStrings.cpuCores(l10n.language).apps, value: "") {
                        PanelDisclosureChevron(expanded: cpuAppsExpanded)
                    }
                }
                .buttonStyle(.plain)
            }
            if !sysCPUCores || cpuAppsExpanded {
                breakdownList(for: .cpu, tint: PanelMetricTint.cpu)
            }
        }
        .monitorCard()
    }

    // MARK: Uptime

    private var uptimeRow: some View {
        HStack(spacing: 6) {
            Text("\(l10n.s.systemUptime) \(Self.uptimeString())")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            ActivityMonitorButton()
        }
    }

    static func uptimeString() -> String {
        let total = SystemInfo.wallClockUptimeSeconds() ?? Int(ProcessInfo.processInfo.systemUptime)
        return MetricFormat.uptime(total)
    }

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()

    // MARK: Memory

    private var memoryCards: some View {
        VStack(spacing: PanelMonitorMetrics.cardSpacing) {
            Button { toggleBreakdown(.memory) } label: {
                memoryCard
                    .monitorCard(selected: expanded == .memory)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded == .memory {
                VStack(alignment: .leading, spacing: 10) {
                    history(MonitorMemoryMetric.current.history(in: monitor.panelSnapshot),
                            shown: graphMemory, tint: PanelMetricTint.memory)
                    breakdownList(for: .memory, tint: PanelMetricTint.memory)
                }
                .monitorCard()
            }
        }
    }

    private var memoryCard: some View {
        let snapshot = monitor.panelSnapshot
        let used = MonitorMemoryMetric.current.value(in: snapshot)
        let total = Double(max(snapshot.memoryTotal ?? 1, 1))
        let compressed = min(snapshot.memoryCompressed ?? 0, used ?? 0)
        return VStack(alignment: .leading, spacing: 9) {
            PanelReadingHeader(title: l10n.s.memorySection,
                               note: snapshot.memoryPressure == .unknown ? nil : snapshot.memoryPressure.title(l10n.s),
                               noteColor: PanelMetricTint.pressure(snapshot.memoryPressure),
                               value: used.map(formatMemory) ?? "-",
                               unit: snapshot.memoryTotal.map { "/ \(formatMemory($0))" })
            PanelBlockGrid(shares: [
                (Double((used ?? 0) - compressed) / total, PanelMetricTint.memory),
                (Double(compressed) / total, PanelMetricTint.compressed)
            ])
            HStack(spacing: 8) {
                PanelMiniStat(title: l10n.s.memoryCompressed,
                              value: snapshot.memoryCompressed.map(formatMemory) ?? "-",
                              dot: PanelMetricTint.compressed)
                PanelMiniStat(title: l10n.s.memoryCachedFiles,
                              value: snapshot.memoryCached.map(formatMemory) ?? "-")
                PanelMiniStat(title: l10n.s.memorySwapUsed,
                              value: snapshot.memorySwapUsed.map(formatMemory) ?? "-")
            }
        }
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        Self.memoryFormatter.string(fromByteCount: Int64(bytes))
    }
}

extension MemoryPressure {
    func title(_ s: Strings) -> String {
        switch self {
        case .normal: return s.pressureNormal
        case .warning: return s.pressureWarning
        case .critical: return s.pressureCritical
        case .unknown: return "-"
        }
    }
}
