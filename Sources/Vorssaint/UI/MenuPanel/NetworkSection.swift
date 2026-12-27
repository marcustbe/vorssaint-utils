// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The "Network" card: live download/upload speed, a history graph and the
/// totals moved this session.
struct NetworkSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @StateObject private var addresses = NetworkAddressService()
    var collapsible = true
    @AppStorage(DefaultsKey.monitorGraphNetwork) private var showGraph = true
    @AppStorage(DefaultsKey.monitorNetSpeed) private var netSpeed = true
    @AppStorage(DefaultsKey.monitorNetApps) private var netApps = true
    @AppStorage(DefaultsKey.monitorNetTotals) private var netTotals = true
    @AppStorage(DefaultsKey.monitorNetTest) private var netTest = true
    @AppStorage(DefaultsKey.monitorNetAddresses) private var netAddresses = true
    @AppStorage(DefaultsKey.panelNetworkOrder) private var networkOrderRaw = ""
    @AppStorage(DefaultsKey.networkSpeedUnit) private var speedUnit = NetworkSpeedUnit.bytes
    @State private var draggingBlock: Block?
    /// Starts from the last known apps, so the list is there in the first frame.
    @State private var appRows = ProcessUsageService.shared.cachedTop(.network, limit: 4, maxAge: .infinity) ?? []
    @State private var appRowsLoading = false
    /// Empty reads in a row; the apps listed stay until a second one agrees.
    @State private var emptyAppReads = 0
    @State private var lastAppRefresh = Date.distantPast
    @State private var appRefreshSerial = 0
    @State private var networkMonitoringActive = false
    private let appLimit = 4

    var body: some View {
        PanelSection(.network, title: l10n.s.networkSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            PanelCardStack(items: blocks(editing: editing), editing: editing,
                           order: blockOrderBinding, dragging: $draggingBlock,
                           isFact: isFact, card: card, editRow: editRow)
        }
        .onAppear {
            if netApps {
                startNetworkMonitoringIfNeeded()
            }
            refreshAppRows(force: true, delay: 0.2)
        }
        .onReceive(monitor.$snapshot) { _ in
            refreshAppRows(force: false, delay: 0.2)
        }
        .onChange(of: netApps) { _, visible in
            if visible {
                startNetworkMonitoringIfNeeded()
                refreshAppRows(force: true, delay: 0.2)
            } else {
                appRefreshSerial &+= 1
                appRows = []
                appRowsLoading = false
                stopNetworkMonitoringIfNeeded()
            }
        }
        .onDisappear {
            appRefreshSerial &+= 1
            stopNetworkMonitoringIfNeeded()
        }
    }

    private enum Block: String, PanelOrderItem { case speed, apps, totals, addresses, test }

    /// One-line facts share a card.
    private func isFact(_ block: Block) -> Bool {
        switch block {
        case .speed, .apps: return false
        case .totals, .addresses, .test: return true
        }
    }

    private var visibleBlocks: [Block] {
        orderedBlocks.filter(isVisible)
    }

    private func blocks(editing: Bool) -> [Block] {
        editing ? orderedBlocks : visibleBlocks
    }

    private var orderedBlocks: [Block] {
        _ = networkOrderRaw
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelNetworkOrder)
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelNetworkOrder)
        }
    }

    private func isVisible(_ block: Block) -> Bool {
        switch block {
        case .speed: return netSpeed
        case .apps: return netApps
        case .totals: return netTotals
        case .addresses: return netAddresses
        case .test: return netTest
        }
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelNetworkOrder)
        networkOrderRaw = ""
        netSpeed = true
        netApps = true
        netTotals = true
        netAddresses = true
        netTest = true
    }

    @ViewBuilder
    private func card(_ block: Block) -> some View {
        switch block {
        case .speed: rates.monitorCard()
        case .apps: appsCard
        case .totals: PanelInfoRow(title: l10n.s.networkThisSession, value: sessionTotals)
        case .addresses: NetworkAddressRow(service: addresses)
        case .test: PanelSpeedTestRow { EmptyView() }
        }
    }

    @ViewBuilder
    private func editRow(_ block: Block) -> some View {
        switch block {
        case .speed:
            HStack(spacing: 6) {
                PanelEditRow(title: l10n.s.monitorItemNetSpeed, systemImage: "arrow.up.arrow.down",
                             isVisible: $netSpeed)
                if netSpeed { speedUnitToggle }
            }
        case .apps:
            PanelEditRow(title: l10n.s.networkApps, systemImage: "list.bullet.rectangle", isVisible: $netApps)
        case .totals:
            PanelEditRow(title: l10n.s.monitorItemNetTotals, systemImage: "sum", isVisible: $netTotals)
        case .addresses:
            PanelEditRow(title: l10n.s.networkIPAddresses, systemImage: "network", isVisible: $netAddresses)
        case .test:
            PanelEditRow(title: l10n.s.monitorItemNetTest, systemImage: "gauge.with.dots.needle.67percent",
                         isVisible: $netTest)
        }
    }

    private var appsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.s.networkApps)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            PanelProcessList(rows: appRows,
                             placeholder: appRowsLoading ? l10n.s.breakdownMeasuring : l10n.s.networkAppsIdle,
                             tint: PanelMetricTint.incoming,
                             value: networkValue)
        }
        .monitorCard()
    }

    /// Download and upload share one scale so they compare fairly.
    private var rates: some View {
        let snapshot = monitor.panelSnapshot
        let peak = MetricFormat.networkGraphCeiling(max(snapshot.netDownHistory.max() ?? 0,
                                                        snapshot.netUpHistory.max() ?? 0, 1),
                                                    inBits: speedInBits)
        return PanelRatePair(
            incoming: .init(label: l10n.s.networkDownload,
                            value: snapshot.netDownBytesPerSec.map { MetricFormat.networkRate($0, inBits: speedInBits) },
                            history: snapshot.netDownHistory),
            outgoing: .init(label: l10n.s.networkUpload,
                            value: snapshot.netUpBytesPerSec.map { MetricFormat.networkRate($0, inBits: speedInBits) },
                            history: snapshot.netUpHistory),
            showsGraph: showGraph,
            ceiling: peak,
            ceilingLabel: MetricFormat.networkRate(peak, inBits: speedInBits))
    }

    private var speedInBits: Bool { speedUnit == .bits }

    /// Flips every live network speed (panel, menu bar, island) between
    /// bits and bytes per second; shown while the card is being edited. The label shows the unit in use. Its
    /// symbol alone would not tell VoiceOver or a hover what it changes.
    private var speedUnitToggle: some View {
        let title = FeatureStrings.monitorLayout(l10n.language).networkSpeedUnit
        let symbol = speedInBits ? "bit/s" : "B/s"
        return Button {
            speedUnit = speedInBits ? .bytes : .bits
        } label: {
            Text(symbol)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .glassFill(.primary(0.10))
                )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("\(title) · \(speedInBits ? "bit/s → B/s" : "B/s → bit/s")")
        .accessibilityLabel(title)
        .accessibilityValue(symbol)
    }

    private var sessionTotals: String {
        guard let down = monitor.panelSnapshot.netTotalDown, let up = monitor.panelSnapshot.netTotalUp else { return "" }
        return "↓\(MetricFormat.bytes(down))  ↑\(MetricFormat.bytes(up))"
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

    private func refreshAppRows(force: Bool, delay: TimeInterval = 0) {
        guard netApps else { return }
        if force {
            if let cached = ProcessUsageService.shared.cachedTop(.network, limit: appLimit, maxAge: .infinity) {
                appRows = cached
                appRowsLoading = false
            } else {
                appRows = []
                appRowsLoading = true
            }
        }
        guard force || Date().timeIntervalSince(lastAppRefresh) > 2 else { return }
        lastAppRefresh = Date()

        appRefreshSerial &+= 1
        let serial = appRefreshSerial
        let run = {
            guard self.appRefreshSerial == serial, self.netApps else { return }
            self.appRowsLoading = self.appRows.isEmpty
            DispatchQueue.global(qos: .utility).async {
                let rows = ProcessUsageService.shared.top(.network, limit: appLimit)
                let isWarmingUp = ProcessUsageService.shared.networkMonitoringIsWarmingUp
                DispatchQueue.main.async {
                    guard self.appRefreshSerial == serial, self.netApps else { return }
                    self.emptyAppReads = rows.isEmpty && !isWarmingUp ? self.emptyAppReads + 1 : 0
                    self.appRowsLoading = rows.isEmpty && isWarmingUp
                    if !rows.isEmpty || self.emptyAppReads >= 2 {
                        self.appRows = rows
                    }
                    if rows.isEmpty && isWarmingUp {
                        self.refreshAppRows(force: true, delay: 1.0)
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

    private func networkValue(_ row: ProcessUsage) -> String {
        let down = row.networkDownBytesPerSec ?? 0
        let up = row.networkUpBytesPerSec ?? 0
        return "↓\(MetricFormat.networkRateCompact(down, inBits: speedInBits)) ↑\(MetricFormat.networkRateCompact(up, inBits: speedInBits))"
    }
}

/// The local address line. Nothing here leaves the machine.
private struct NetworkAddressRow: View {
    @ObservedObject var service: NetworkAddressService
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        // Nothing connected: the value is left out, like the totals line.
        PanelInfoRow(title: l10n.s.networkLocalIP, value: service.localAddresses.joined(separator: "\n"))
            .textSelection(.enabled)
            // The interfaces are read only while this line is on screen: a
            // hidden block or a collapsed card costs nothing per snapshot.
            .onAppear { service.refreshLocalAddresses() }
            .onReceive(SystemMonitor.shared.$snapshot) { _ in service.refreshLocalAddresses() }
            .onDisappear { service.cancel() }
    }
}
