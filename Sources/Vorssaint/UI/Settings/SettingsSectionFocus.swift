// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Gives a destination a scroll identity. Landing on it scrolls there with
/// no outline or flash (Marcus removed the blue landing highlight).
private struct SettingsSectionAnchorModifier: ViewModifier {
    let anchor: SettingsSectionAnchor

    func body(content: Content) -> some View {
        content.id(anchor)
    }
}

private struct SettingsSectionFocusModifier: ViewModifier {
    let page: SettingsPage

    @ObservedObject private var router = SettingsRouter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requestID = UUID()

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear {
                    consumePendingRequest(using: proxy)
                }
                .onChange(of: router.requestID) { _, _ in
                    consumePendingRequest(using: proxy)
                }
        }
    }

    private func consumePendingRequest(using proxy: ScrollViewProxy) {
        guard let request = router.pendingDestinationRequest,
              request.destination.page == page else { return }

        router.consumeDestinationRequest(id: request.id)
        requestID = request.id
        guard let anchor = request.destination.sectionAnchor,
              // These destinations render just the selected tool at the top.
              page != .general, page != .energy, page != .quickTools else { return }

        // A page-changing request publishes before the replacement Form has
        // completed layout. Retry once after the first run-loop turn because
        // grouped Forms can register their section IDs on the following pass.
        DispatchQueue.main.async {
            guard self.requestID == request.id else { return }
            focus(anchor, using: proxy)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard self.requestID == request.id else { return }
                focus(anchor, using: proxy)
            }
        }
    }

    /// Centered, so the section lands in the middle of the eye line rather
    /// than at an edge of the window.
    private func focus(_ anchor: SettingsSectionAnchor, using proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(anchor, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(anchor, anchor: .center)
            }
        }
    }
}

extension View {
    /// Marks a stable destination inside a Settings page. The corner radius
    /// is kept for callers; nothing is drawn around the destination.
    func settingsSectionAnchor(_ anchor: SettingsSectionAnchor, cornerRadius: CGFloat = 7) -> some View {
        modifier(SettingsSectionAnchorModifier(anchor: anchor))
    }

    /// Grouped Forms inset their headers and rows from the section background.
    func settingsFormSectionAnchor(_ anchor: SettingsSectionAnchor) -> some View {
        modifier(SettingsSectionAnchorModifier(anchor: anchor))
    }

    /// Handles one-shot destination requests for one Settings page.
    func settingsSectionFocus(for page: SettingsPage) -> some View {
        modifier(SettingsSectionFocusModifier(page: page))
    }
}
