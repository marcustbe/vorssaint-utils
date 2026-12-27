// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The "Power" card: how much the Mac is drawing overall, from the adapter, and
/// to/from the battery. Rows that the hardware cannot report are simply hidden;
/// a Mac that reports nothing shows a short note instead.
struct PowerSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    var collapsible = true
    @AppStorage(DefaultsKey.monitorGraphPower) private var showGraph = true
    @AppStorage(DefaultsKey.monitorSysBattery) private var showCharge = true
    @AppStorage(DefaultsKey.monitorPwrTemperature) private var showTemperature = true
    @AppStorage(DefaultsKey.monitorPwrPeripherals) private var showPeripherals = false
    @AppStorage(DefaultsKey.monitorGraphBattery) private var graphBattery = true
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorPwrSystem) private var pwrSystem = true
    @AppStorage(DefaultsKey.monitorPwrAdapter) private var pwrAdapter = true
    @AppStorage(DefaultsKey.monitorPwrBattery) private var pwrBattery = true
    @AppStorage(DefaultsKey.monitorPwrTimeRemaining) private var pwrTimeRemaining = true
    @AppStorage(DefaultsKey.monitorPwrHealth) private var pwrHealth = true
    @AppStorage(DefaultsKey.panelPowerOrder) private var powerOrderRaw = ""
    @State private var draggingBlock: Block?
    @State private var energyAppsExpanded = false

    var body: some View {
        PanelSection(.power, title: l10n.s.powerSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            let items = blocks(editing: editing)
            if items.isEmpty {
                Text(l10n.s.powerUnavailable)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monitorCard()
            }
            PanelCardStack(items: editing ? items : items.filter { !($0 == .system && pairsSystemWithCharge) },
                           editing: editing,
                           order: blockOrderBinding, dragging: $draggingBlock,
                           isFact: isFact, card: card, editRow: editRow)
        }
    }

    private enum Block: String, PanelOrderItem { case charge, temperature, system, adapter, battery, remaining, health, peripherals }

    private func isFact(_ block: Block) -> Bool {
        switch block {
        case .charge, .system, .peripherals: return false
        case .temperature, .adapter, .battery, .remaining, .health: return true
        }
    }

    /// The battery and the Mac's draw sit side by side when both are shown.
    private var pairsSystemWithCharge: Bool { isVisible(.charge) && isVisible(.system) }

    private var orderedBlocks: [Block] {
        _ = powerOrderRaw
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelPowerOrder)
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelPowerOrder)
        }
    }

    private func blocks(editing: Bool) -> [Block] {
        let available = orderedBlocks.filter(isAvailable)
        return available.filter { isVisible($0) || (editing && !isEnabled($0)) }
    }

    private func isAvailable(_ block: Block) -> Bool {
        switch block {
        case .system, .adapter, .peripherals: return true
        case .charge, .temperature, .battery, .remaining, .health: return PowerSampler.hasInternalBattery
        }
    }

    private func isEnabled(_ block: Block) -> Bool {
        switch block {
        case .charge: return showCharge
        case .temperature: return showTemperature
        case .system: return pwrSystem
        case .adapter: return pwrAdapter
        case .battery: return pwrBattery
        case .remaining: return pwrTimeRemaining
        case .health: return pwrHealth
        case .peripherals: return showPeripherals
        }
    }

    private func isVisible(_ block: Block) -> Bool {
        switch block {
        case .charge: return showCharge && monitor.panelSnapshot.power?.chargePercent != nil
        case .temperature: return showTemperature && monitor.panelSnapshot.batteryTemperature != nil
        case .peripherals: return showPeripherals && !monitor.panelSnapshot.peripheralBatteries.isEmpty
        default: break
        }
        guard let power = monitor.panelSnapshot.power, !power.isEmpty else { return false }
        switch block {
        case .charge, .temperature, .peripherals: return false
        case .system: return pwrSystem && power.systemWatts != nil
        case .adapter: return pwrAdapter && power.externalConnected && power.adapterWatts != nil
        case .battery: return pwrBattery && power.hasBattery && power.batteryWatts != nil
        case .remaining:
            return pwrTimeRemaining && power.hasBattery
                && !power.externalConnected && !power.isCharging
        case .health: return pwrHealth && power.healthPercent != nil
        }
    }

    @ViewBuilder
    private func card(_ block: Block) -> some View {
        let power = monitor.panelSnapshot.power
        switch block {
        case .charge:
            batteryCards
        case .system:
            systemCard
        case .peripherals:
            peripheralBatteryRows.monitorCard()
        case .temperature:
            if let value = monitor.panelSnapshot.batteryTemperature {
                PanelInfoRow(title: l10n.s.monitorShowBatteryTemperature,
                             value: MetricFormat.temperature(value, unit: TemperatureUnit(rawValue: temperatureUnit) ?? .celsius))
            }
        case .adapter:
            if let power, let adapter = power.adapterWatts {
                PanelInfoRow(title: l10n.s.powerAdapter, note: adapterCaption(power), value: MetricFormat.watts(adapter))
            }
        case .battery:
            if let flow = power?.batteryWatts {
                PanelInfoRow(title: l10n.s.powerBattery,
                             note: flow >= 0 ? l10n.s.powerCharging : l10n.s.powerOnBattery,
                             value: MetricFormat.watts(abs(flow)))
            }
        case .health:
            if let power, let health = power.healthPercent {
                PanelInfoRow(title: l10n.s.powerHealth,
                             note: power.cycleCount.map { "\($0) \(l10n.s.powerCycles)" },
                             value: "\(Int(health.rounded()))%")
            }
        case .remaining:
            let strings = FeatureStrings.batteryTime(l10n.language)
            let value = power?.timeRemainingSeconds.flatMap(BatteryTimeSupport.formatted)
            PanelInfoRow(title: strings.title, value: value ?? strings.calculating)
                .help(strings.systemEstimate)
        }
    }

    @ViewBuilder
    private func editRow(_ block: Block) -> some View {
        switch block {
        case .charge:
            PanelEditRow(title: l10n.s.batteryCharge, systemImage: "battery.100", isVisible: $showCharge)
        case .temperature:
            PanelEditRow(title: l10n.s.monitorShowBatteryTemperature, systemImage: "thermometer.medium",
                         isVisible: $showTemperature)
        case .system:
            PanelEditRow(title: l10n.s.powerSystem, systemImage: "bolt.fill", isVisible: $pwrSystem)
        case .adapter:
            PanelEditRow(title: l10n.s.powerAdapter, systemImage: "powerplug.fill", isVisible: $pwrAdapter)
        case .battery:
            PanelEditRow(title: l10n.s.powerBattery, systemImage: "battery.100.bolt", isVisible: $pwrBattery)
        case .remaining:
            PanelEditRow(title: FeatureStrings.batteryTime(l10n.language).title, systemImage: "clock",
                         isVisible: $pwrTimeRemaining)
        case .health:
            PanelEditRow(title: l10n.s.powerHealth, systemImage: "heart.fill", isVisible: $pwrHealth)
        case .peripherals:
            PanelEditRow(title: l10n.s.monitorShowPeripheralBattery,
                         systemImage: MenuBarMetric.peripheralBattery.symbolName, isVisible: $showPeripherals)
        }
    }

    /// The charge, with the Mac's draw beside it. A click opens the apps using
    /// energy under them.
    private var batteryCards: some View {
        VStack(spacing: PanelMonitorMetrics.cardSpacing) {
            HStack(spacing: PanelMonitorMetrics.cardSpacing) {
                Button { energyAppsExpanded.toggle() } label: {
                    batteryCard
                        .monitorCard(selected: energyAppsExpanded)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l10n.s.energyAppsTitle)
                if pairsSystemWithCharge { systemCard }
            }
            if energyAppsExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    if graphBattery {
                        Sparkline(values: monitor.panelSnapshot.batteryHistory, color: .green, maxValue: 1)
                            .frame(height: 36)
                            .graphCeilingLabel(MetricFormat.percent(1))
                    }
                    EnergyAppsBreakdown()
                }
                .monitorCard()
            }
        }
        .onDisappear { energyAppsExpanded = false }
    }

    private var batteryCard: some View {
        let charge = monitor.panelSnapshot.power?.chargePercent ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            PanelReadingHeader(title: l10n.s.batteryLabel, note: batteryStateText, value: "\(charge)%")
            PanelTickMeter(fraction: Double(charge) / 100, color: PanelMetricTint.charge(charge))
        }
    }

    private var systemCard: some View {
        let history = monitor.panelSnapshot.systemPowerHistory
        return VStack(alignment: .leading, spacing: 8) {
            PanelReadingHeader(title: l10n.s.powerSystem,
                               value: monitor.panelSnapshot.power?.systemWatts.map(MetricFormat.watts) ?? "-")
            if showGraph {
                Sparkline(values: history, color: PanelMetricTint.power,
                          maxValue: MetricFormat.graphCeiling(history.max() ?? 0, unitStep: 1000))
                    .frame(height: 16)
            }
        }
        .monitorCard()
    }

    /// External power counts whether or not a charge is running, so a Mac held
    /// at a limit is not shown as one on its own battery.
    private var batteryStateText: String {
        let power = monitor.panelSnapshot.power
        switch BatteryPowerSupport.state(isCharging: power?.isCharging ?? false,
                                         externalConnected: power?.externalConnected ?? false,
                                         hasBattery: power?.hasBattery ?? true) {
        case .charging: return l10n.s.powerCharging
        case .externalPower: return l10n.s.powerPluggedIn
        case .onBattery, .unavailable: return l10n.s.powerOnBattery
        }
    }

    private var peripheralBatteryRows: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(l10n.s.monitorShowPeripheralBattery)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            ForEach(PeripheralBatterySupport.sorted(monitor.panelSnapshot.peripheralBatteries).prefix(5)) { device in
                HStack(spacing: 8) {
                    Image(systemName: peripheralIcon(for: device.kind))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Text(device.name)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(device.percent)%")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                }
            }
            let extra = max(0, monitor.panelSnapshot.peripheralBatteries.count - 5)
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func peripheralIcon(for kind: PeripheralBatteryKind) -> String {
        switch kind {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .audio: return "headphones"
        case .device: return "battery.100"
        }
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelPowerOrder)
        powerOrderRaw = ""
        showCharge = true
        showTemperature = true
        pwrSystem = true
        pwrAdapter = true
        pwrBattery = true
        pwrTimeRemaining = true
        pwrHealth = true
        showPeripherals = false
    }

    private func adapterCaption(_ power: PowerReading) -> String {
        if let rated = power.adapterMaxWatts {
            return String(format: l10n.s.powerAdapterMaxFormat, MetricFormat.watts(rated))
        }
        return l10n.s.powerPluggedIn
    }

}

private struct EnergyAppsBreakdown: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @State private var rows: [ProcessUsage] = []
    @State private var loading = false
    @State private var lastRefresh = Date.distantPast
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l10n.s.energyAppsTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            PanelProcessList(rows: rows,
                             placeholder: loading ? l10n.s.breakdownMeasuring : l10n.s.energyAppsIdle,
                             reservedRows: loading ? 3 : 1,
                             tint: PanelMetricTint.power) {
                String(format: "%.1f%%", locale: MetricFormat.locale, $0.value)
            }
        }
        .onAppear {
            rows = ProcessUsageService.shared.cachedTop(.energy, limit: Self.limit) ?? []
            refresh()
        }
        .onReceive(monitor.$snapshot) { _ in
            guard !loading,
                  Date().timeIntervalSince(lastRefresh) >= Double(Defaults.sanitizedMonitorInterval(monitorInterval))
            else { return }
            refresh()
        }
        .onDisappear {
            requestID = UUID()
            rows = []
            loading = false
        }
    }

    private static let limit = 5

    private func refresh() {
        lastRefresh = Date()
        loading = true
        let currentRequest = requestID
        let interval = Double(Defaults.sanitizedMonitorInterval(monitorInterval))
        DispatchQueue.global(qos: .utility).async {
            let result = ProcessUsageService.shared.top(.energy, limit: Self.limit, sampleInterval: interval)
            DispatchQueue.main.async {
                guard requestID == currentRequest else { return }
                loading = false
                if !result.isEmpty || rows.isEmpty { rows = result }
            }
        }
    }
}
