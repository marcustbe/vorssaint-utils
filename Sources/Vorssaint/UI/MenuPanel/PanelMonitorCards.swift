// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Colours the monitor cards share: each reading keeps its own while it is
/// fine, and turns orange or red only once it is worth a look.
enum PanelMetricTint {
    static let cpu = Color.indigo
    static let gpu = Color.teal
    static let memory = Color.blue
    static let compressed = Color.purple
    static let disk = Color.green
    static let incoming = Color.blue
    static let outgoing = Color.green
    static let power = Color.orange

    static func load(_ fraction: Double, normal: Color) -> Color {
        switch fraction {
        case ..<0.9: return normal
        case ..<0.95: return .orange
        default: return .red
        }
    }

    static func charge(_ percent: Int) -> Color {
        if percent < 10 { return .red }
        return percent < 20 ? .orange : .green
    }

    static func pressure(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal, .unknown: return .secondary
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

enum PanelMonitorMetrics {
    static let cardRadius: CGFloat = 16
    static let cardSpacing: CGFloat = 8
}

extension View {
    /// The rounder card of the monitor pages: one card per reading, not one
    /// card around a whole page.
    func monitorCard(selected: Bool = false) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(2)
            .panelCard(cornerRadius: PanelMonitorMetrics.cardRadius, selected: selected)
    }
}

/// A monitor page's blocks. At rest every reading is a card of its own and
/// neighbouring facts share one; while editing they are plain rows in one card,
/// to be dragged and hidden.
struct PanelCardStack<Item: PanelOrderItem, Card: View, EditRow: View>: View {
    let items: [Item]
    let editing: Bool
    @Binding var order: [Item]
    @Binding var dragging: Item?
    let isFact: (Item) -> Bool
    @ViewBuilder let card: (Item) -> Card
    @ViewBuilder let editRow: (Item) -> EditRow

    var body: some View {
        if editing {
            VStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    PanelReorderableItem(item: item, order: $order, dragging: $dragging) {
                        HStack(alignment: .top, spacing: 8) {
                            PanelDragHandle()
                            editRow(item)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .monitorCard()
        } else {
            VStack(spacing: PanelMonitorMetrics.cardSpacing) {
                ForEach(groups, id: \.self) { group in
                    if isFact(group[0]) {
                        VStack(spacing: 8) {
                            ForEach(group, id: \.self) { item in
                                if item != group.first { GlassDivider() }
                                card(item)
                            }
                        }
                        .monitorCard()
                    } else {
                        card(group[0])
                    }
                }
            }
        }
    }

    private var groups: [[Item]] {
        items.reduce(into: []) { groups, item in
            if isFact(item), let last = groups.last, isFact(last[0]) {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }
    }
}

/// One item while a page is being edited: its name and a button to hide it.
struct PanelEditRow: View {
    let title: String
    let systemImage: String
    @Binding var isVisible: Bool

    var body: some View {
        if isVisible {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                PanelInlineHideButton(isVisible: $isVisible)
            }
        } else {
            PanelHiddenItemRow(title: title, systemImage: systemImage, isVisible: $isVisible)
        }
    }
}

/// The top of a reading's card: a quiet name, an optional note at the right,
/// and the number, with its unit or context small beside it.
struct PanelReadingHeader: View {
    let title: String
    var note: String? = nil
    var noteColor: Color = .secondary
    let value: String
    var unit: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let note {
                    Text(note)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(noteColor)
                }
            }
            .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let unit {
                    Text(unit)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}

/// A row of fine ticks, filled up to the reading.
struct PanelTickMeter: View {
    let fraction: Double
    let color: Color
    private let count = 30

    var body: some View {
        let filled = fraction > 0 ? max(1, Int((min(1, fraction) * Double(count)).rounded())) : 0
        ZStack {
            Ticks(count: count, range: filled..<count).glassFill(.primary(0.10))
            Ticks(count: count, range: 0..<filled).fill(color)
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    private struct Ticks: Shape {
        let count: Int
        let range: Range<Int>

        func path(in rect: CGRect) -> Path {
            let step = (rect.width - 2) / CGFloat(count - 1)
            return Path { path in
                for index in range {
                    path.addRoundedRect(in: CGRect(x: rect.minX + CGFloat(index) * step, y: rect.minY,
                                                   width: 2, height: rect.height),
                                        cornerSize: CGSize(width: 1, height: 1))
                }
            }
        }
    }
}

/// Memory as blocks, filled column by column: one colour per share, the rest
/// left empty.
struct PanelBlockGrid: View {
    let shares: [(fraction: Double, color: Color)]
    private let columns = 30
    private let rows = 4
    private let gap: CGFloat = 2

    var body: some View {
        GeometryReader { proxy in
            let side = (proxy.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let ranges = ranges
            ZStack {
                Blocks(rows: rows, side: side, gap: gap, range: (ranges.last?.upperBound ?? 0)..<(rows * columns))
                    .glassFill(.primary(0.08))
                ForEach(ranges.indices, id: \.self) { index in
                    Blocks(rows: rows, side: side, gap: gap, range: ranges[index]).fill(shares[index].color)
                }
            }
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows), contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var ranges: [Range<Int>] {
        let total = rows * columns
        var sum = 0.0
        var start = 0
        return shares.map { share in
            sum += max(0, share.fraction)
            let end = max(start, min(total, Int((sum * Double(total)).rounded())))
            defer { start = end }
            return start..<end
        }
    }

    private struct Blocks: Shape {
        let rows: Int
        let side: CGFloat
        let gap: CGFloat
        let range: Range<Int>

        func path(in rect: CGRect) -> Path {
            Path { path in
                for index in range {
                    path.addRoundedRect(in: CGRect(x: CGFloat(index / rows) * (side + gap),
                                                   y: CGFloat(index % rows) * (side + gap),
                                                   width: side, height: side),
                                        cornerSize: CGSize(width: 1.5, height: 1.5))
                }
            }
        }
    }
}

/// A small labelled figure; several sit side by side under a reading.
struct PanelMiniStat: View {
    let title: String
    let value: String
    var dot: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if let dot {
                    Circle().fill(dot).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A plain fact: its name at the left, its value at the right.
struct PanelInfoRow<Trailing: View>: View {
    let title: String
    var note: String? = nil
    var value: String
    var valueColor: Color = .primary
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let note {
                Text(note)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .multilineTextAlignment(.trailing)
            trailing()
        }
        .contentShape(Rectangle())
    }
}

extension PanelInfoRow where Trailing == EmptyView {
    init(title: String, note: String? = nil, value: String, valueColor: Color = .primary) {
        self.init(title: title, note: note, value: value, valueColor: valueColor) { EmptyView() }
    }
}

struct PanelDisclosureChevron: View {
    let expanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: 8)
    }
}

/// The two live rates of the Network and Disks cards over their shared graph.
struct PanelRatePair: View {
    struct Rate {
        let label: String
        let value: String?
        let history: [Double]
    }

    let incoming: Rate
    let outgoing: Rate
    let showsGraph: Bool
    let ceiling: Double
    let ceilingLabel: String
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                column(incoming, icon: "arrow.down", color: PanelMetricTint.incoming)
                column(outgoing, icon: "arrow.up", color: PanelMetricTint.outgoing)
            }
            if showsGraph {
                ZStack {
                    Sparkline(values: incoming.history, color: PanelMetricTint.incoming, maxValue: ceiling)
                    Sparkline(values: outgoing.history, color: PanelMetricTint.outgoing,
                              maxValue: ceiling, fillOpacity: 0)
                }
                .frame(height: 40)
                .graphCeilingLabel(ceilingLabel)
            }
        }
    }

    private func column(_ rate: Rate, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(rate.value ?? l10n.s.networkMeasuring)
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(color)
                Text(rate.label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The internet speed test on one line: a click runs it, the result stays.
struct PanelSpeedTestRow<Trailing: View>: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var speed = SpeedTest.shared
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            Button {
                speed.start()
            } label: {
                PanelInfoRow(title: l10n.s.monitorItemNetTest, note: note, value: value,
                             valueColor: failed ? .orange : .primary) {
                    if speed.isRunning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: speed.downloadMbps == nil ? "play.fill" : "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 12)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(speed.isRunning)
            .help(speed.downloadMbps == nil ? l10n.s.speedTestRun : l10n.s.speedTestAgain)
            trailing()
        }
    }

    private var failed: Bool {
        if case .failed = speed.phase { return true }
        return false
    }

    private var note: String? {
        guard !speed.isRunning, !failed else { return nil }
        return speed.latencyMs.map { "\(Int($0.rounded())) ms" }
    }

    private var value: String {
        if speed.isRunning { return l10n.s.speedTestTesting }
        if failed { return l10n.s.speedTestFailed }
        guard let down = speed.downloadMbps, let up = speed.uploadMbps else { return "" }
        return "↓\(mbps(down)) ↑\(mbps(up)) Mbps"
    }

    private func mbps(_ value: Double) -> String {
        String(format: value >= 100 ? "%.0f" : "%.1f", locale: MetricFormat.locale, value)
    }
}

/// The apps using the most of something, each with a bar against the top one.
struct PanelProcessList: View {
    let rows: [ProcessUsage]
    /// What to say while there is nothing to list.
    let placeholder: String
    /// Keeps the room of this many rows while the list is still empty, so the
    /// card does not grow when they arrive.
    var reservedRows = 1
    var tint: Color = .accentColor
    let value: (ProcessUsage) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if rows.isEmpty {
                Text(placeholder)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(minHeight: reservedRows > 1 ? CGFloat(reservedRows) * 16 + CGFloat(reservedRows - 1) * 12.5 : nil,
                           alignment: .top)
            } else {
                let top = max(rows.map(\.value).max() ?? 0, .leastNonzeroMagnitude)
                ForEach(rows) { row in
                    if row.id != rows.first?.id { GlassDivider() }
                    ProcessUsageRow(row: row, value: value(row), iconSize: 16,
                                    share: row.value / top, shareTint: tint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
