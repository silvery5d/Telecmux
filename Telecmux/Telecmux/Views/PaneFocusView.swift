import SwiftUI

/// A terminal's rendered screen with a plain text input: an Orca terminal
/// or a cmux surface. Polls the backend and renders the snapshot as a
/// monospaced grid.
struct PaneFocusView: View {
    let link: HostLink
    let pane: RemotePane

    @State private var controller: RemoteController
    @State private var inputText = ""
    /// When true, every screen update auto-scrolls to the bottom. The user
    /// can disable this implicitly (by scrolling up) or re-enable by
    /// tapping the "jump to bottom" button.
    @State private var autoFollow = true
    /// Pinch zoom for the terminal grid: 1.0 = base footnote size (max);
    /// lower bound is computed per-layout so the full pane width fits.
    @State private var zoomScale: CGFloat = 1.0
    @State private var zoomGestureStart: CGFloat = 1.0
    /// True while a buffer-deepening fetch is in flight (dedupes triggers).
    @State private var isExtendingDepth = false

    init(link: HostLink, pane: RemotePane) {
        self.link = link
        self.pane = pane
        _controller = State(initialValue: RemoteController(link: link))
    }

    /// Columns the grid is laid out for; Orca does not report them.
    private var gridColumns: Int { pane.columns ?? 80 }

    var body: some View {
        // Outer GeometryReader pins the VStack to the container's actual
        // width, so a misbehaving child (e.g. ScrollView whose contentSize
        // exceeds the screen) can't push the whole layout into overflow.
        GeometryReader { geo in
            VStack(spacing: 0) {
                if let error = controller.sendError ?? controller.lastError {
                    IconLabel(error, Icons.warning)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity)
                        .padding(6)
                }
                screenView
                inputBar
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        .navigationTitle(pane.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { controller.startScreenPolling(pane.target, interval: 1.5) }
        .onDisappear { controller.stopPolling() }
    }

    // MARK: - screen

    /// Base monospaced size — matches .footnote; this is the 1.0-zoom (max)
    /// size. Pinching down shrinks toward fit-the-pane-width.
    private static let baseFontSize: CGFloat = 13
    /// SF Mono's glyph advance is exactly 0.6 em.
    private static let glyphWidthFactor: CGFloat = 0.6

    private var screenView: some View {
        // Terminal-grid mode: rows render un-wrapped at the pane's native
        // column width inside a two-axis ScrollView. Pinch zooms between
        // 1.0 (current footnote size) and "whole width fits on screen".
        GeometryReader { geo in
            let cols = CGFloat(max(gridColumns, 20))
            let fitZoom = min(1.0, geo.size.width / (cols * Self.baseFontSize * Self.glyphWidthFactor))
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView([.vertical, .horizontal]) {
                        // Plain VStack on purpose: LazyVStack only lays out
                        // visible rows, so the content's total width drifts
                        // as the widest row scrolls in/out of view — making
                        // horizontal position jump around. read-screen is a
                        // viewport (~50 rows), eager layout is cheap.
                        VStack(alignment: .leading, spacing: 0) {
                            // Top probe: minY grows past ~60 only when the
                            // user over-pulls beyond the very top.
                            GeometryReader { g in
                                Color.clear.preference(
                                    key: ScrollProbeKey.self,
                                    value: ["top": g.frame(in: .named("paneScroll")).minY])
                            }
                            .frame(height: 0)
                            // Identity by row index, NOT Line.id: ids are
                            // fresh UUIDs every poll, which voids SwiftUI's
                            // diff and rebuilds all rows — visible as a
                            // hitch mid-scroll. Row views stay alive and
                            // only their text updates.
                            ForEach(Array(CmuxScreenHighlighter.lines(
                                controller.screen,
                                paneColumns: gridColumns,
                                reflow: false
                            ).enumerated()), id: \.offset) { _, line in
                                render(line, fontSize: Self.baseFontSize * zoomScale)
                            }
                            // Bottom probe doubles as the auto-scroll anchor.
                            GeometryReader { g in
                                Color.clear.preference(
                                    key: ScrollProbeKey.self,
                                    value: ["bottom": g.frame(in: .named("paneScroll")).maxY])
                            }
                            .frame(height: 1)
                            .id("bottom")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                    }
                    .background(Color(white: 0.12))
                    .coordinateSpace(name: "paneScroll")
                    .onPreferenceChange(ScrollProbeKey.self) { probes in
                        handleScrollProbes(probes,
                                           viewportHeight: geo.size.height,
                                           proxy: proxy)
                    }
                    // Any drag the user makes turns off auto-follow. They can
                    // tap the floating "jump" button to opt back in.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 5)
                            .onChanged { _ in
                                if autoFollow { autoFollow = false }
                            }
                    )
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { value in
                                zoomScale = min(max(zoomGestureStart * value.magnification, fitZoom), 1.0)
                            }
                            .onEnded { _ in
                                zoomGestureStart = zoomScale
                            }
                    )
                    .onChange(of: controller.lastScreenUpdate) { _, _ in
                        guard autoFollow else { return }
                        // No animation: an animated scroll racing the row
                        // content swap reads as jitter; an instant snap to
                        // the tail looks like a terminal.
                        proxy.scrollTo("bottom", anchor: UnitPoint(x: 0, y: 1))
                    }

                // "Jump to bottom" appears when the user has scrolled away
                // from the tail.
                VStack(alignment: .trailing, spacing: 10) {
                    if !autoFollow {
                        Button {
                            autoFollow = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("bottom", anchor: UnitPoint(x: 0, y: 1))
                            }
                        } label: {
                            Icon(Icons.arrowDown, size: 15)
                                .frame(width: 38, height: 38)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Jump to latest")
                        .transition(.opacity.combined(with: .scale))
                    }
                }
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
                }
                .animation(.easeOut(duration: 0.15), value: autoFollow)
            }
        }
    }

    /// Renders one classified line in terminal-grid mode: single un-wrapped
    /// row at its natural width, monospaced at the current zoom's font size.
    /// Colors/backgrounds by kind.
    @ViewBuilder
    private func render(_ line: CmuxScreenHighlighter.Line, fontSize: CGFloat) -> some View {
        switch line.kind {
        case .divider:
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(Color.gray.opacity(0.6))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

        case .codeFence:
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(Color(white: 0.5))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .diffAdded:
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 4)
                .background(Color.blue.opacity(0.22))
                .textSelection(.enabled)

        case .diffRemoved:
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 4)
                .background(Color.red.opacity(0.22))
                .textSelection(.enabled)

        case .codeBody:
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .modeIndicator(let color):
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize, weight: .bold))
                .foregroundColor(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .status:
            // Claude's spinner line is its rust/orange brand color on the
            // Mac — gray undersold it.
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(Color(red: 0.85, green: 0.49, blue: 0.34))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .userInput:
            // Reverse video — black text on a near-white fill, terminal
            // convention for the user's own command echoes.
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(.black)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 4)
                .background(Color(white: 0.92))
                .textSelection(.enabled)

        case .toolResult(let isError):
            // "⎿ Read 124 lines" — secondary info, dimmed; errors pop red.
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(isError ? Color(red: 1.0, green: 0.45, blue: 0.4) : Color(white: 0.55))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .todo(let done):
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(done ? Color(white: 0.5) : Color(white: 0.92))
                .strikethrough(done, color: Color(white: 0.5))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .menuOption:
            // Un-selected numbered choices — brighter + semibold so the
            // option list stands out from prose.
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .tableRow:
            // Normally handled by tableBlock(); this fallback covers a lone
            // table row that slipped through grouping.
            Text(CmuxScreenHighlighter.gridAttributed(line.text, fontSize: fontSize))
                .foregroundColor(CmuxScreenHighlighter.defaultColor)
                .lineLimit(1)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)

        case .normal(let color):
            Text(CmuxScreenHighlighter.gridAttributed(line.text.isEmpty ? " " : line.text,
                                                      fontSize: fontSize,
                                                      inlineHighlights: true))
                .foregroundColor(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Type and press Enter", text: $inputText, axis: .vertical)
                .lineLimit(1...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 19))
            Button(action: sendInputText) {
                Icon(Icons.send, size: 16)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(inputText.isEmpty ? Color(white: 0.25) : .accentColor, in: Circle())
            }
            .disabled(inputText.isEmpty || !pane.writable)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func sendInputText() {
        let text = inputText
        inputText = ""
        Task {
            if await controller.submit(text, to: pane.target) {
                await controller.refreshScreen(pane.target)
            } else if inputText.isEmpty {
                inputText = text
            }
        }
    }

    // MARK: - seamless scrollback

    /// Scroll-geometry handler. No modes: polling always carries several
    /// screens of history. Nearing the loaded top quietly deepens the
    /// buffer; arriving at the bottom resumes tail-follow.
    private func handleScrollProbes(_ probes: [String: CGFloat],
                                    viewportHeight: CGFloat,
                                    proxy: ScrollViewProxy) {
        if let top = probes["top"],
           top > -(viewportHeight * 2),          // less than 2 screens above
           !isExtendingDepth {
            Task { await extendDepth(proxy: proxy) }
        }
        if !autoFollow,
           let bottom = probes["bottom"],
           bottom <= viewportHeight + 30 {
            autoFollow = true                    // back at the live tail
        }
    }

    /// Deepen the scrollback buffer by 300 rows and restore the viewport to
    /// the same content row (prepended rows shift indices by a known count,
    /// and rows are identified by index — so scrolling to `added` puts the
    /// old first row back at the top, no visual jump).
    private func extendDepth(proxy: ScrollViewProxy) async {
        let t = pane.target, c = controller
        let oldRows = c.screen.split(separator: "\n", omittingEmptySubsequences: false).count
        // Fewer rows than requested = history exhausted; nothing to extend.
        guard oldRows >= c.scrollbackDepth, c.scrollbackDepth < 3000 else { return }
        isExtendingDepth = true
        defer { isExtendingDepth = false }

        c.scrollbackDepth = min(c.scrollbackDepth + 300, 3000)
        await c.refreshScreen(t)
        let newRows = c.screen.split(separator: "\n", omittingEmptySubsequences: false).count
        let added = newRows - oldRows
        if added > 0, !autoFollow {
            proxy.scrollTo(added, anchor: UnitPoint(x: 0, y: 0))
        }
    }
}

/// Scroll-geometry probe values keyed "top" / "bottom", merged across the
/// two GeometryReader probes inside the pane's scroll content.
private struct ScrollProbeKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}
