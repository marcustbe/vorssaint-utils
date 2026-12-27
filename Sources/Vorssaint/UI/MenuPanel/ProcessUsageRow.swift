// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct ProcessUsageRow: View {
    let row: ProcessUsage
    let value: String
    var iconSize: CGFloat = 15
    /// How much this app uses next to the top one; draws a small bar.
    var share: Double? = nil
    var shareTint: Color = .accentColor

    @Environment(\.notchPresentation) private var inNotch
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        Group {
            if AppFeature.killProcess.isAvailable {
                activatableContent
                    .contextMenu {
                        Button(FeatureStrings.killProcess(l10n.language).forceKillButton,
                               role: .destructive) {
                            ProcessUsageService.shared.confirmForceQuit(row, inNotch: inNotch)
                        }
                        .disabled(!ProcessUsageService.shared.canForceQuit(row))
                    }
            } else {
                activatableContent
            }
        }
        .help(row.name)
    }

    private var activatableContent: some View {
        Group {
            if ProcessUsageService.shared.canActivate(row) {
                Button {
                    ProcessUsageService.shared.activate(row)
                } label: {
                    content
                }
                .buttonStyle(.plain)
            } else {
                content
            }
        }
    }

    private var content: some View {
        HStack(spacing: 7) {
            Image(nsImage: ResponsibleProcess.icon(for: row.pid))
                .resizable()
                .frame(width: iconSize, height: iconSize)
            Text(row.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let share {
                Capsule()
                    .glassFill(.primary(0.08))
                    .overlay(alignment: .leading) {
                        Capsule().fill(shareTint).frame(width: max(4, 48 * min(1, max(0, share))))
                    }
                    .frame(width: 48, height: 4)
            }
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 58, alignment: .trailing)
        }
        .contentShape(Rectangle())
    }
}
