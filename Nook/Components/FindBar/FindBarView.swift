// Licensed under GPL-3.0. See LICENSE.
//
//  FindBarView.swift
//  Nook
//
//  Created by Jonathan Caudill on 28/12/2024.
//

import SwiftUI
import NookDesign
import NookUI
import NookWeb

struct FindBarView: View {
    @Environment(BrowserWindowState.self) private var windowState
    @Environment(WindowRegistry.self) private var registry
    @Environment(TabsController.self) private var tabs
    private var isVisible: Bool { findManager.windowID == windowState.id }
    @ObservedObject var findManager: FindManager
    @FocusState private var isTextFieldFocused: Bool

    // Hover states for buttons
    @State private var isUpButtonHovered = false
    @State private var isDownButtonHovered = false
    @State private var isCloseButtonHovered = false

    var body: some View {
        // Transparent background for tap-outside-to-dismiss
        ZStack {
            // Use a GeometryReader to place tap area only around the findbar
            Color.clear
                .allowsHitTesting(false)

            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: 8) {
                        // Search icon + text field - integrated without sub-box
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                                .font(NookDesign.Font.body)

                            TextField("Find in page", text: Binding(
                                get: { findManager.searchText }, set: { findManager.search(for: $0) }
                            ))
                                .textFieldStyle(.plain)
                                .font(NookDesign.Font.body)
                                .frame(width: 160)
                                .focused($isTextFieldFocused)
                                .onSubmit {
                                    findManager.findNext()
                                }
                        }

                        // Match count - always present to maintain consistent width
                        Group {
                            if findManager.matchCount > 0 {
                                Text("\(findManager.currentMatchIndex) of \(findManager.matchCount)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else if !findManager.searchText.isEmpty {
                                Text("0/0")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else {
                                // Placeholder to maintain width when empty
                                Text("0/0")
                                    .font(.caption)
                                    .foregroundColor(.clear)
                            }
                        }
                        .frame(minWidth: 40)

                        Divider()
                            .frame(height: 16)

                        // Navigation buttons - with hover reactivity
                        HStack(spacing: 2) {
                            Button(action: {
                                findManager.findPrevious()
                            }) {
                                Image(systemName: "chevron.up")
                                    .font(NookDesign.Font.caption)
                                    .frame(width: 22, height: 22)
                                    .background(isUpButtonHovered ? Color.secondary.opacity(0.2) : Color.clear)
                                    .clipShape(NookDesign.Radius.shape(NookDesign.Radius.xs))
                            }
                            .buttonStyle(.plain)
                            .disabled(findManager.searchText.isEmpty)
                            .onHoverTracking { hovering in
                                withAnimation(NookDesign.Motion.hover(hovering)) {
                                    isUpButtonHovered = hovering
                                }
                            }

                            Button(action: {
                                findManager.findNext()
                            }) {
                                Image(systemName: "chevron.down")
                                    .font(NookDesign.Font.caption)
                                    .frame(width: 22, height: 22)
                                    .background(isDownButtonHovered ? Color.secondary.opacity(0.2) : Color.clear)
                                    .clipShape(NookDesign.Radius.shape(NookDesign.Radius.xs))
                            }
                            .buttonStyle(.plain)
                            .disabled(findManager.searchText.isEmpty)
                            .onHoverTracking { hovering in
                                withAnimation(NookDesign.Motion.hover(hovering)) {
                                    isDownButtonHovered = hovering
                                }
                            }
                        }

                        Divider()
                            .frame(height: 16)

                        // Close button - with hover reactivity
                        Button(action: {
                            findManager.hideFindBar()
                        }) {
                            Image(systemName: "xmark")
                                .font(NookDesign.Font.caption)
                                .frame(width: 22, height: 22)
                                .background(isCloseButtonHovered ? Color.secondary.opacity(0.2) : Color.clear)
                                .clipShape(NookDesign.Radius.shape(NookDesign.Radius.xs))
                        }
                        .buttonStyle(.plain)
                        .onHoverTracking { hovering in
                            withAnimation(NookDesign.Motion.hover(hovering)) {
                                isCloseButtonHovered = hovering
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .nookFloatingSurface(in: NookDesign.Radius.shape(NookDesign.Radius.xl))
                    .padding(.trailing, 16)
                }
                .padding(.top, 12)

                Spacer()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        findManager.hideFindBar()
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Fade and blur out on hide
        .opacity(isVisible ? 1 : 0)
        .blur(radius: isVisible ? 0 : 8)
        .allowsHitTesting(isVisible)
        .animation(NookDesign.Motion.standard, value: isVisible)
        .onChange(of: isVisible ? tabs.activeWindowSession?.itemID : nil) {
            guard isVisible else { return }
            if registry.activeWindowId == windowState.id {
                findManager.updateCurrentSession(tabs.activeWindowSession)
            }
        }
        .onChange(of: registry.activeWindowId) {
            if isVisible && registry.activeWindowId != windowState.id { findManager.hideFindBar() }
        }
        // Focus management
        .onChange(of: isVisible) { _, isVisible in
            if isVisible {
                DispatchQueue.main.async {
                    isTextFieldFocused = true
                }
            } else {
                isTextFieldFocused = false
            }
        }
    }
}
