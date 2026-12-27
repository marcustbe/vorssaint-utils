// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

enum MetricDetailKind: String, Equatable, Identifiable {
    case cpu, gpu, memory, network, disk, battery, power, fan, connectedDevices

    var id: String { rawValue }

    var panelSection: PanelSectionID {
        switch self {
        case .cpu, .gpu, .memory, .connectedDevices:
            return .system
        case .network:
            return .network
        case .disk:
            return .disk
        case .battery, .power:
            return .power
        case .fan:
            return .fanControl
        }
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "rectangle.connected.to.line.below"
        case .memory: return "memorychip"
        case .network: return "network"
        case .disk: return "internaldrive"
        case .battery: return "battery.100"
        case .power: return "powerplug.fill"
        case .fan: return "fanblades"
        case .connectedDevices: return "cable.connector"
        }
    }

    var monitorNeeds: SystemMonitorPanelNeeds {
        switch self {
        case .cpu:
            return SystemMonitorPanelNeeds(cpu: true, cpuTemperature: true)
        case .gpu:
            return SystemMonitorPanelNeeds(gpu: true, gpuTemperature: true)
        case .memory:
            return SystemMonitorPanelNeeds(memory: true)
        case .network:
            return SystemMonitorPanelNeeds(network: true)
        case .disk:
            return SystemMonitorPanelNeeds(disk: true)
        case .battery:
            if PowerSampler.hasInternalBattery {
                return SystemMonitorPanelNeeds(power: true,
                                               battery: true,
                                               peripheralBattery: true,
                                               batteryTemperature: true)
            }
            return SystemMonitorPanelNeeds(peripheralBattery: true)
        case .power:
            return SystemMonitorPanelNeeds(power: true)
        case .fan:
            return SystemMonitorPanelNeeds(fanSpeed: true)
        case .connectedDevices:
            return SystemMonitorPanelNeeds(connectedDevices: true)
        }
    }

    func title(_ s: Strings) -> String {
        switch self {
        case .cpu: return s.cpuLabel
        case .gpu: return s.gpuLabel
        case .memory: return s.memorySection
        case .network: return s.networkSection
        case .disk: return s.diskSection
        case .battery: return s.batteryLabel
        case .power: return s.powerSection
        case .fan: return FeatureStrings.fanControl(L10n.shared.language).menuBarTitle
        case .connectedDevices: return FeatureStrings.connectedDevices(L10n.shared.language).title
        }
    }

    var processKind: BreakdownKind? {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .power: return .energy
        case .network: return .network
        case .disk, .battery, .fan, .connectedDevices: return nil
        }
    }
}

extension MenuBarMetric {
    var detailKind: MetricDetailKind {
        switch self {
        case .cpu, .cpuTemperature:
            return .cpu
        case .gpu, .gpuTemperature:
            return .gpu
        case .memory:
            return .memory
        case .network:
            return .network
        case .diskUsage, .diskActivity:
            return .disk
        case .battery, .batteryTemperature, .peripheralBattery:
            return .battery
        case .batteryTime, .power:
            return .power
        case .fanSpeed:
            return .fan
        case .connectedDevices:
            return .connectedDevices
        }
    }
}

struct ActivityMonitorButton: View {
    @ObservedObject private var l10n = L10n.shared
    @State private var isHovered = false

    var body: some View {
        Button {
            let fallback = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
            let url = NSWorkspace.shared
                .urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") ?? fallback
            NSWorkspace.shared.open(url)
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(Circle().glassFill(.primary(isHovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(l10n.s.monitorOpenActivityMonitor)
        .accessibilityLabel(l10n.s.monitorOpenActivityMonitor)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

struct MetricDetailView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @AppStorage(DefaultsKey.networkSpeedUnit) private var speedUnit = NetworkSpeedUnit.bytes
    let kind: MetricDetailKind
    @State private var processRows: [ProcessUsage]
    @State private var processRowsLoading: Bool
    /// Empty reads in a row. The first is often only a baseline, so the apps
    /// already listed stay until a second one agrees.
    @State private var emptyProcessReads = 0
    @State private var lastProcessRefresh = Date.distantPast
    @State private var refreshSerial = 0
    @State private var networkMonitoringActive = false
    private let processLimit = 6

    /// Starts from the last known apps, so the list is there in the first frame.
    init(kind: MetricDetailKind) {
        self.kind = kind
        let limit = processLimit
        let known = kind.processKind.flatMap {
            ProcessUsageService.shared.cachedTop($0, limit: limit, maxAge: .infinity)
        } ?? []
        _processRows = State(initialValue: known)
        _processRowsLoading = State(initialValue: known.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMonitorMetrics.cardSpacing) {
            summaryCard
            if kind.processKind != nil {
                processCard
            }
        }
        .onAppear {
            if kind == .network {
                startNetworkMonitoringIfNeeded()
            }
            refreshProcessRows(force: true, delay: 0.2)
        }
        .onChange(of: kind) { oldKind, newKind in
            if oldKind == .network, newKind != .network {
                stopNetworkMonitoringIfNeeded()
            } else if oldKind != .network, newKind == .network {
                startNetworkMonitoringIfNeeded()
            }
            refreshProcessRows(force: true, delay: 0.2)
        }
        .onReceive(monitor.$snapshot) { _ in refreshProcessRows(force: false) }
        .onDisappear {
            refreshSerial &+= 1
            stopNetworkMonitoringIfNeeded()
        }
    }

    /// The number and its graph, then only the facts they do not already say.
    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if kind == .network {
                networkRates
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(primaryValue)
                        .font(.system(size: 26, weight: .semibold, design: .default))
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    Text(secondaryValue)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
                graph
            }
            if !detailRows.isEmpty || kind == .network {
                GlassDivider()
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(detailRows) { row in
                        detailRow(row)
                    }
                    if kind == .network {
                        PanelSpeedTestRow { EmptyView() }
                    }
                }
            }
        }
        .monitorCard()
    }

    @ViewBuilder
    private var graph: some View {
        switch kind {
        case .cpu:
            historyGraph(monitor.panelSnapshot.cpuHistory, color: summaryColor)
        case .gpu:
            historyGraph(monitor.panelSnapshot.gpuHistory, color: summaryColor)
        case .memory:
            historyGraph(MonitorMemoryMetric.current.history(in: monitor.panelSnapshot),
                         color: summaryColor)
        case .disk:
            diskRates
        case .battery:
            if PowerSampler.hasInternalBattery {
                historyGraph(monitor.panelSnapshot.batteryHistory, color: summaryColor)
            }
        case .power:
            let peak = MetricFormat.graphCeiling(monitor.panelSnapshot.systemPowerHistory.max() ?? 0, unitStep: 1000)
            historyGraph(monitor.panelSnapshot.systemPowerHistory, color: summaryColor, maxValue: peak,
                         ceilingLabel: MetricFormat.watts(peak))
        case .network, .fan, .connectedDevices:
            EmptyView()
        }
    }

    private func historyGraph(_ values: [Double], color: Color, maxValue: Double = 1,
                              ceilingLabel: String = MetricFormat.percent(1)) -> some View {
        Sparkline(values: values,
                  color: color,
                  maxValue: maxValue)
            .frame(height: 38)
            .graphCeilingLabel(ceilingLabel)
    }

    private var networkRates: some View {
        let snapshot = monitor.panelSnapshot
        let inBits = speedUnit == .bits
        let peak = MetricFormat.networkGraphCeiling(max(snapshot.netDownHistory.max() ?? 0,
                                                        snapshot.netUpHistory.max() ?? 0, 1),
                                                    inBits: inBits)
        return PanelRatePair(
            incoming: .init(label: l10n.s.networkDownload,
                            value: snapshot.netDownBytesPerSec.map { MetricFormat.networkRate($0, inBits: inBits) },
                            history: snapshot.netDownHistory),
            outgoing: .init(label: l10n.s.networkUpload,
                            value: snapshot.netUpBytesPerSec.map { MetricFormat.networkRate($0, inBits: inBits) },
                            history: snapshot.netUpHistory),
            showsGraph: true,
            ceiling: peak,
            ceilingLabel: MetricFormat.networkRate(peak, inBits: inBits))
    }

    private var diskRates: some View {
        let snapshot = monitor.panelSnapshot
        let activity = diskActivity(from: snapshot.disk)
        let peak = MetricFormat.graphCeiling(max(snapshot.diskReadHistory.max() ?? 0,
                                                 snapshot.diskWriteHistory.max() ?? 0, 1), unitStep: 1024)
        return PanelRatePair(
            incoming: .init(label: l10n.s.diskRead, value: activity.map { MetricFormat.bytesPerSec($0.read) },
                            history: snapshot.diskReadHistory),
            outgoing: .init(label: l10n.s.diskWrite, value: activity.map { MetricFormat.bytesPerSec($0.write) },
                            history: snapshot.diskWriteHistory),
            showsGraph: true,
            ceiling: peak,
            ceilingLabel: MetricFormat.bytesPerSec(peak))
    }

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(processTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                ActivityMonitorButton()
            }
            PanelProcessList(rows: processRows,
                             placeholder: processRowsLoading ? l10n.s.breakdownMeasuring : emptyProcessText,
                             reservedRows: processRowsLoading ? reservedProcessRows : 1,
                             tint: summaryColor,
                             value: processValue)
        }
        .monitorCard()
    }

    /// CPU and memory always fill the list; the others rarely do.
    private var reservedProcessRows: Int {
        switch kind {
        case .cpu, .memory: return processLimit
        case .gpu, .power: return 3
        default: return 1
        }
    }

    private var detailRows: [MetricDetailRow] {
        let snapshot = monitor.panelSnapshot
        switch kind {
        case .cpu:
            return [
                row(l10n.s.systemUptime, SystemSection.uptimeString()),
            ]
        case .gpu:
            return []
        case .memory:
            var rows = [
                row(l10n.s.memoryPressure, snapshot.memoryPressure.title(l10n.s)),
            ]
            if let compressed = snapshot.memoryCompressed {
                rows.append(row(l10n.s.memoryCompressed, formatMemory(compressed)))
            }
            if let cached = snapshot.memoryCached {
                rows.append(row(l10n.s.memoryCachedFiles, formatMemory(cached)))
            }
            if let swapUsed = snapshot.memorySwapUsed {
                rows.append(row(l10n.s.memorySwapUsed, formatMemory(swapUsed)))
            }
            return rows
        case .network:
            return [
                row(l10n.s.networkThisSession, sessionNetworkText(snapshot)),
            ]
        case .disk:
            guard let disk = primaryDisk(from: snapshot.disk) else {
                return [row(l10n.s.diskSection, l10n.s.diskNoDisks)]
            }
            var rows: [MetricDetailRow] = [
                row(disk.name, "\(MetricFormat.diskBytes(disk.usedBytes)) / \(MetricFormat.diskBytes(disk.totalBytes))"),
            ]
            if let purgeable = disk.purgeableBytes, purgeable >= 500_000_000 {
                rows.append(row(l10n.s.diskPurgeable.localizedCapitalized, MetricFormat.diskBytes(purgeable)))
            }
            return rows
        case .battery:
            let power = snapshot.power
            var rows: [MetricDetailRow] = []
            if PowerSampler.hasInternalBattery {
                rows.append(contentsOf: [
                    row(l10n.s.powerBattery, batteryFlowText(power)),
                    row(l10n.s.temperatures, snapshot.batteryTemperature.map(formatTemperature) ?? l10n.s.monitorUnavailable),
                    row(l10n.s.powerHealth, power?.healthPercent.map { "\(Int($0.rounded()))%" } ?? "-"),
                    row(l10n.s.powerCycles, power?.cycleCount.map(String.init) ?? "-"),
                ])
            }
            if snapshot.peripheralBatteries.isEmpty {
                rows.append(row(l10n.s.monitorShowPeripheralBattery,
                                l10n.s.peripheralBatteryNoDevices,
                                wrapsValue: true))
            } else {
                for device in PeripheralBatterySupport.sorted(snapshot.peripheralBatteries).prefix(5) {
                    rows.append(row(device.name, "\(device.percent)%"))
                }
            }
            return rows
        case .power:
            let power = snapshot.power
            var rows = [
                row(l10n.s.powerAdapter, adapterText(power)),
            ]
            if PowerSampler.hasInternalBattery {
                rows.append(row(l10n.s.powerBattery, batteryFlowText(power)))
                if let power, power.hasBattery,
                   !power.externalConnected, !power.isCharging {
                    let strings = FeatureStrings.batteryTime(l10n.language)
                    rows.append(row(strings.title,
                                    power.timeRemainingSeconds.flatMap(BatteryTimeSupport.formatted)
                                        ?? strings.calculating))
                }
            }
            return rows
        case .fan:
            let strings = FeatureStrings.fanControl(l10n.language)
            guard !snapshot.fanSpeeds.isEmpty else {
                return [row(strings.menuBarTitle, l10n.s.monitorUnavailable)]
            }
            return snapshot.fanSpeeds.enumerated().map { index, rpm in
                row(String(format: strings.fanNameFormat, index + 1),
                    String(format: strings.rpmFormat, Int(rpm.rounded())))
            }
        case .connectedDevices:
            let strings = FeatureStrings.connectedDevices(l10n.language)
            guard !snapshot.connectedDevices.isEmpty else {
                return [row(strings.noDevices, "")]
            }
            return snapshot.connectedDevices.map { device in
                row(id: device.id,
                    device.name.isEmpty ? strings.unnamedDevice : device.name,
                    device.vendorName ?? "",
                    symbolName: "cable.connector")
            }
        }
    }

    private var primaryValue: String {
        let snapshot = monitor.panelSnapshot
        switch kind {
        case .cpu:
            return snapshot.cpuUsage.map(MetricFormat.percent) ?? "-"
        case .gpu:
            return snapshot.gpuUsage.map(MetricFormat.percent) ?? "-"
        case .memory:
            let memoryValue = MonitorMemoryMetric.current.value(in: snapshot)
            guard let used = memoryValue, let total = snapshot.memoryTotal, total > 0 else { return "-" }
            return MetricFormat.percent(Double(used) / Double(total))
        case .network:
            return snapshot.netDownBytesPerSec.map { MetricFormat.networkRateCompact($0) } ?? "-"
        case .disk:
            return primaryDisk(from: snapshot.disk).map { MetricFormat.percent($0.usedFraction) } ?? "-"
        case .battery:
            if PowerSampler.hasInternalBattery {
                return snapshot.power?.chargePercent.map { "\($0)%" } ?? "-"
            }
            return PeripheralBatterySupport.sorted(snapshot.peripheralBatteries).first
                .map { "\($0.percent)%" } ?? "-"
        case .power:
            return snapshot.power?.systemWatts.map(MetricFormat.watts) ?? "-"
        case .fan:
            let strings = FeatureStrings.fanControl(l10n.language)
            guard let rpm = snapshot.fanSpeeds.first else { return "-" }
            return String(format: strings.rpmFormat, Int(rpm.rounded()))
        case .connectedDevices:
            return "\(snapshot.connectedDevices.count)"
        }
    }

    private var secondaryValue: String {
        let snapshot = monitor.panelSnapshot
        switch kind {
        case .cpu:
            return snapshot.cpuTemperature.map(formatTemperature) ?? l10n.s.temperatures
        case .gpu:
            return snapshot.gpuTemperature.map(formatTemperature) ?? l10n.s.temperatures
        case .memory:
            let memoryValue = MonitorMemoryMetric.current.value(in: snapshot)
            guard let used = memoryValue, let total = snapshot.memoryTotal else { return l10n.s.memoryPressure }
            return "\(formatMemory(used)) / \(formatMemory(total))"
        case .network:
            return "\(l10n.s.networkUpload) \(snapshot.netUpBytesPerSec.map { MetricFormat.networkRateCompact($0) } ?? "-")"
        case .disk:
            guard let disk = primaryDisk(from: snapshot.disk) else { return l10n.s.diskNoDisks }
            return "\(MetricFormat.diskBytes(disk.freeBytes)) \(l10n.s.diskAvailable)"
        case .battery:
            if PowerSampler.hasInternalBattery {
                return powerStateText(BatteryPowerSupport.state(
                    isCharging: snapshot.power?.isCharging ?? false,
                    externalConnected: snapshot.power?.externalConnected ?? false,
                    hasBattery: true))
            }
            return PeripheralBatterySupport.sorted(snapshot.peripheralBatteries).first?.name
                ?? l10n.s.peripheralBatteryNoDevices
        case .power:
            return powerSubtitle(snapshot.power)
        case .fan:
            let strings = FeatureStrings.fanControl(l10n.language)
            return snapshot.fanSpeeds.isEmpty
                ? strings.menuBarTitle
                : String(format: strings.fanNameFormat, 1)
        case .connectedDevices:
            let count = snapshot.connectedDevices.count
            let strings = FeatureStrings.connectedDevices(l10n.language)
            return strings.formattedCount(count)
        }
    }

    private var summaryColor: Color {
        let snapshot = monitor.panelSnapshot
        switch kind {
        case .cpu: return PanelMetricTint.load(snapshot.cpuUsage ?? 0, normal: PanelMetricTint.cpu)
        case .gpu: return PanelMetricTint.load(snapshot.gpuUsage ?? 0, normal: PanelMetricTint.gpu)
        case .memory: return PanelMetricTint.memory
        case .battery: return PanelMetricTint.charge(snapshot.power?.chargePercent ?? 100)
        case .power: return PanelMetricTint.power
        default: return .accentColor
        }
    }

    private var emptyProcessText: String {
        switch kind {
        case .power: return l10n.s.energyAppsIdle
        case .network: return l10n.s.networkAppsIdle
        default: return l10n.s.breakdownMeasuring
        }
    }

    private var processTitle: String {
        switch kind {
        case .power: return l10n.s.energyAppsTitle
        case .network: return l10n.s.networkApps
        default: return l10n.s.usageSection
        }
    }

    @ViewBuilder
    private func detailRow(_ row: MetricDetailRow) -> some View {
        if row.wrapsValue {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(row.value)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 8) {
                if let symbolName = row.symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                }
                Text(row.title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text(row.value)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func row(id: String? = nil,
                     _ title: String,
                     _ value: String,
                     wrapsValue: Bool = false,
                     symbolName: String? = nil) -> MetricDetailRow {
        MetricDetailRow(id: id ?? title,
                        title: title,
                        value: value,
                        wrapsValue: wrapsValue,
                        symbolName: symbolName)
    }

    private func refreshProcessRows(force: Bool, delay: TimeInterval = 0) {
        guard let processKind = kind.processKind else { return }
        if force {
            if let cached = ProcessUsageService.shared.cachedTop(processKind, limit: processLimit, maxAge: .infinity) {
                processRows = cached
                processRowsLoading = false
            } else {
                processRows = []
                processRowsLoading = true
            }
        }
        guard force || Date().timeIntervalSince(lastProcessRefresh) >= processKind.processRefreshInterval(
            configuredMonitorInterval: monitorInterval
        ) * 0.8
        else { return }

        refreshSerial &+= 1
        let serial = refreshSerial
        let sampleInterval = percentageSampleInterval
        let cpuPercentage = monitor.snapshot.cpuUsage.map { $0 * 100 }
        let gpuPercentage = monitor.snapshot.gpuUsage.map { $0 * 100 }
        let run = {
            guard self.refreshSerial == serial,
                  self.kind.processKind == processKind else { return }
            self.lastProcessRefresh = Date()
            self.processRowsLoading = self.processRows.isEmpty
            DispatchQueue.global(qos: .utility).async {
                let rows = ProcessUsageService.shared.top(processKind,
                                                          limit: processLimit,
                                                          sampleInterval: sampleInterval,
                                                          cpuPercentage: cpuPercentage,
                                                          gpuPercentage: gpuPercentage)
                let isWarmingUp = processKind == .network && ProcessUsageService.shared.networkMonitoringIsWarmingUp
                DispatchQueue.main.async {
                    guard self.refreshSerial == serial,
                          self.kind.processKind == processKind else { return }
                    self.emptyProcessReads = rows.isEmpty && !isWarmingUp ? self.emptyProcessReads + 1 : 0
                    let confirmed = self.emptyProcessReads >= 2
                    self.processRowsLoading = rows.isEmpty && !confirmed
                    if !rows.isEmpty || confirmed {
                        self.processRows = rows
                    }
                    if rows.isEmpty && isWarmingUp {
                        self.refreshProcessRows(force: true, delay: 1.0)
                    }
                }
            }
        }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: run)
        } else {
            run()
        }
    }

    private var percentageSampleInterval: TimeInterval {
        TimeInterval(Defaults.sanitizedMonitorInterval(monitorInterval))
    }

    private func startNetworkMonitoringIfNeeded() {
        guard !networkMonitoringActive else { return }
        networkMonitoringActive = true
        ProcessUsageService.shared.startNetworkMonitoring()
    }

    private func stopNetworkMonitoringIfNeeded() {
        guard networkMonitoringActive else { return }
        networkMonitoringActive = false
        ProcessUsageService.shared.stopNetworkMonitoring()
    }

    private func processValue(_ row: ProcessUsage) -> String {
        switch kind {
        case .memory:
            return formatMemory(UInt64(row.value))
        case .network:
            let down = row.networkDownBytesPerSec ?? 0
            let up = row.networkUpBytesPerSec ?? 0
            return "↓\(MetricFormat.networkRateCompact(down)) ↑\(MetricFormat.networkRateCompact(up))"
        default:
            return String(format: "%.1f%%", locale: MetricFormat.locale, row.value)
        }
    }

    private func primaryDisk(from reading: DiskReading?) -> DiskDeviceReading? {
        guard let devices = reading?.devices, !devices.isEmpty else { return nil }
        return devices.first(where: { $0.isInternal }) ?? devices.first
    }

    private func diskActivity(from reading: DiskReading?) -> (read: Double, write: Double)? {
        let devices = reading?.uniqueIODevices ?? []
        guard !devices.isEmpty else { return nil }
        let readValues = devices.compactMap(\.readBytesPerSec)
        let writeValues = devices.compactMap(\.writeBytesPerSec)
        guard !readValues.isEmpty || !writeValues.isEmpty else { return nil }
        return (readValues.reduce(0, +), writeValues.reduce(0, +))
    }

    private func formatTemperature(_ celsius: Double) -> String {
        MetricFormat.temperature(celsius, unit: displayTemperatureUnit)
    }

    private var displayTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        Self.memoryFormatter.string(fromByteCount: Int64(bytes))
    }

    private func sessionNetworkText(_ snapshot: SystemSnapshot) -> String {
        guard let down = snapshot.netTotalDown, let up = snapshot.netTotalUp else { return "-" }
        return "↓\(MetricFormat.bytes(down))  ↑\(MetricFormat.bytes(up))"
    }

    private func adapterText(_ power: PowerReading?) -> String {
        guard let power else { return "-" }
        if power.externalConnected, let adapter = power.adapterWatts {
            return MetricFormat.watts(adapter)
        }
        if power.externalConnected { return l10n.s.powerPluggedIn }
        return "-"
    }

    private func batteryFlowText(_ power: PowerReading?) -> String {
        guard let flow = power?.batteryWatts else { return "-" }
        let label = flow >= 0 ? l10n.s.powerCharging : l10n.s.powerOnBattery
        return "\(MetricFormat.watts(abs(flow))) · \(label)"
    }

    private func powerSubtitle(_ power: PowerReading?) -> String {
        guard let power else { return l10n.s.powerUnavailable }
        if power.externalConnected { return l10n.s.powerPluggedIn }
        if power.hasBattery { return l10n.s.powerOnBattery }
        return l10n.s.powerUnavailable
    }

    private func powerStateText(_ state: BatteryPowerSupport.State) -> String {
        switch state {
        case .charging: return l10n.s.powerCharging
        case .externalPower: return l10n.s.powerPluggedIn
        case .onBattery: return l10n.s.powerOnBattery
        case .unavailable: return l10n.s.powerUnavailable
        }
    }

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
}

private struct MetricDetailRow: Identifiable {
    let id: String
    let title: String
    let value: String
    var wrapsValue = false
    var symbolName: String?
}
