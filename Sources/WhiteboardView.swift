import AppKit
import SwiftUI

// MARK: - Panel & AppKit Host

@MainActor
final class WhiteboardPanel: NSPanel {
    private let actions: WhiteboardActions
    private let isPlayingProvider: @MainActor () -> Bool
    private var hasPresented = false

    init(store: WhiteboardStore, actions: WhiteboardActions) {
        self.actions = actions
        self.isPlayingProvider = { store.state.isPlaying }
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = false
        minSize = NSSize(width: 560, height: 420)
        contentView = WhiteboardHostView(rootView: WhiteboardView(store: store, actions: actions))
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: // Space
            actions.onTogglePlay()
        case 123: // Left Arrow
            actions.onPrevious()
        case 124: // Right Arrow
            actions.onNext()
        case 53: // Escape
            if isPlayingProvider() {
                actions.onTogglePlay()
            } else {
                actions.onClose()
            }
        default:
            super.keyDown(with: event)
        }
    }

    /// Presents the whiteboard near `anchor` (global top-left coordinates as used by `Guide.dot`).
    func present(near anchor: CGPoint) {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let safeX = anchor.x.isFinite ? anchor.x : 0
        let safeY = anchor.y.isFinite ? anchor.y : 0
        let appKitAnchor = NSPoint(x: safeX, y: primaryMaxY - safeY)
        let targetScreen = NSScreen.screens.first { $0.frame.contains(appKitAnchor) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if !hasPresented {
            if let screen = targetScreen {
                let visible = screen.visibleFrame
                if visible.width.isFinite, visible.height.isFinite, visible.width > 0, visible.height > 0 {
                    let maxW = max(minSize.width, floor(visible.width * 0.84))
                    let maxH = max(minSize.height, floor(visible.height * 0.84))
                    let width = min(visible.width, min(820, maxW))
                    let height = min(visible.height, min(580, maxH))

                    var x = visible.midX - width * 0.5
                    var y = visible.midY - height * 0.5

                    // Gently shift away horizontally if the centered panel would sit directly on top of Fen.
                    let candidate = NSRect(x: x, y: y, width: width, height: height)
                    if candidate.insetBy(dx: -36, dy: -36).contains(appKitAnchor) {
                        let margin: CGFloat = 24
                        if appKitAnchor.x < visible.midX {
                            let shifted = min(visible.maxX - width - margin, appKitAnchor.x + 84)
                            if shifted > x { x = shifted }
                        } else {
                            let shifted = max(visible.minX + margin, appKitAnchor.x - 84 - width)
                            if shifted < x { x = shifted }
                        }
                    }

                    x = min(max(x, visible.minX), max(visible.minX, visible.maxX - width))
                    y = min(max(y, visible.minY), max(visible.minY, visible.maxY - height))
                    setFrame(NSRect(x: round(x), y: round(y), width: round(width), height: round(height)), display: false)
                }
            }
            hasPresented = true
        } else {
            let probe = frame.insetBy(
                dx: min(40, max(0, frame.width * 0.2)),
                dy: min(40, max(0, frame.height * 0.2))
            )
            let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(probe) }
            if !onAnyScreen, let screen = targetScreen {
                let visible = screen.visibleFrame
                if visible.width > 0, visible.height > 0 {
                    let width = min(visible.width, max(minSize.width, frame.width))
                    let height = min(visible.height, max(minSize.height, frame.height))
                    let x = visible.midX - width * 0.5
                    let y = visible.midY - height * 0.5
                    setFrame(NSRect(x: round(x), y: round(y), width: round(width), height: round(height)), display: false)
                }
            }
        }

        orderFrontRegardless()
    }
}

@MainActor
final class WhiteboardHostView: NSHostingView<WhiteboardView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Main Whiteboard View

struct WhiteboardView: View {
    let store: WhiteboardStore
    let actions: WhiteboardActions

    @Environment(\.accessibilityReduceMotion) private var calm

    @State private var userTransform = false
    @State private var manualScale: CGFloat = 1
    @State private var manualOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize? = nil
    @State private var pinchStartScale: CGFloat? = nil
    @State private var pinchStartOffset: CGSize? = nil
    @State private var canvasSize: CGSize = .zero

    @State private var pointerWorldPoint: CGPoint? = nil
    @State private var pointerVisible = false

    private let panelRadius: CGFloat = 16
    private let surfaceColor = Color(0x111217)

    var body: some View {
        let state = store.state
        let panelShape = RoundedRectangle(cornerRadius: panelRadius, style: .continuous)

        VStack(spacing: 0) {
            headerBar(state: state)
            Rectangle()
                .fill(.white.opacity(0.09))
                .frame(height: 1)

            canvasArea(state: state)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(.white.opacity(0.10))
                .frame(height: 1)

            narrationBar(state: state)
        }
        .foregroundStyle(.white)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                surfaceColor.opacity(0.95)
            }
        }
        .clipShape(panelShape)
        .overlay(panelShape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .onChange(of: state.deckVersion) {
            userTransform = false
        }
        .onChange(of: state.stepCount) { _, newCount in
            if newCount == 0 {
                userTransform = false
            }
        }
    }

    // MARK: - Top Header Bar

    private func headerBar(state: BoardRenderState) -> some View {
        let trimmed = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmed.isEmpty ? "Whiteboard" : trimmed

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "scribble.variable")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(state.accent)
                    .frame(width: 24, height: 24)
                    .background(state.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(state.accent.opacity(0.28), lineWidth: 0.75)
                    )

                Text(displayTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if state.stepCount > 0 {
                    let displayStep = min(max(state.stepIndex + 1, 1), state.stepCount)
                    Text("Step \(displayStep) of \(state.stepCount)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.74))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.08), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.75))
                        .fixedSize()
                }
            }
            .allowsHitTesting(false)

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                HStack(spacing: 1) {
                    headerIconButton(systemName: "minus", help: "Zoom out") {
                        adjustZoom(factor: 1 / 1.2)
                    }
                    Button {
                        resetToFit()
                    } label: {
                        Text("Fit")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(userTransform ? state.accent : .white.opacity(0.75))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Fit diagram to view")
                    .accessibilityLabel("Fit diagram to view")

                    headerIconButton(systemName: "plus", help: "Zoom in") {
                        adjustZoom(factor: 1.2)
                    }
                }
                .padding(.horizontal, 2)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(0.09), lineWidth: 0.75)
                )

                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 4)

                headerIconButton(systemName: "trash", help: "Clear whiteboard", boxed: true) {
                    actions.onClear()
                }

                headerIconButton(systemName: "xmark", help: "Close whiteboard", boxed: true) {
                    actions.onClose()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(WindowDragHandle())
    }

    private func headerIconButton(
        systemName: String,
        help: String,
        boxed: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 26, height: 24)
                .background(boxed ? .white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    if boxed {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(.white.opacity(0.09), lineWidth: 0.75)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - Interactive Canvas

    private func canvasArea(state: BoardRenderState) -> some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let targetCamera = activeCamera(for: state, in: viewport)
            let isInteracting = dragStartOffset != nil || pinchStartScale != nil
            let cameraAnim: Animation? = (calm || isInteracting) ? nil : .spring(duration: 0.55, bounce: 0.08)

            CameraViewport(
                scale: targetCamera.scale,
                offsetX: targetCamera.offset.width,
                offsetY: targetCamera.offset.height
            ) { liveScale, liveOffset in
                ZStack {
                    DotGridBackground(scale: liveScale, offset: liveOffset)
                        .allowsHitTesting(false)

                    if state.stepCount == 0 || state.snapshot.nodes.isEmpty {
                        emptyStateView(accent: state.accent)
                            .allowsHitTesting(false)
                    } else {
                        diagramLayers(
                            state: state,
                            scale: liveScale,
                            offset: liveOffset,
                            viewport: viewport
                        )
                    }
                }
                .frame(width: viewport.width, height: viewport.height)
            }
            .animation(cameraAnim, value: targetCamera)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                resetToFit()
            }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        let startOffset: CGSize
                        if let existing = dragStartOffset {
                            startOffset = existing
                        } else {
                            let current = activeCamera(for: state, in: viewport)
                            manualScale = current.scale
                            manualOffset = current.offset
                            dragStartOffset = current.offset
                            userTransform = true
                            startOffset = current.offset
                        }
                        let dx = value.translation.width.isFinite ? value.translation.width : 0
                        let dy = value.translation.height.isFinite ? value.translation.height : 0
                        manualOffset = CGSize(
                            width: startOffset.width + dx,
                            height: startOffset.height + dy
                        )
                    }
                    .onEnded { _ in
                        dragStartOffset = nil
                    }
                    .simultaneously(
                        with: MagnifyGesture()
                            .onChanged { value in
                                let baseScale: CGFloat
                                let baseOffset: CGSize
                                if let s = pinchStartScale, let o = pinchStartOffset {
                                    baseScale = s
                                    baseOffset = o
                                } else {
                                    let current = activeCamera(for: state, in: viewport)
                                    manualScale = current.scale
                                    manualOffset = current.offset
                                    pinchStartScale = current.scale
                                    pinchStartOffset = current.offset
                                    userTransform = true
                                    baseScale = current.scale
                                    baseOffset = current.offset
                                }
                                let mag = value.magnification.isFinite && value.magnification > 0 ? value.magnification : 1
                                let newScale = clampValue(baseScale * mag, min: 0.3, max: 2.5)
                                let ratio = baseScale > 0 ? newScale / baseScale : 1
                                manualScale = newScale
                                manualOffset = CGSize(
                                    width: baseOffset.width * ratio,
                                    height: baseOffset.height * ratio
                                )
                            }
                            .onEnded { _ in
                                pinchStartScale = nil
                                pinchStartOffset = nil
                            }
                    )
            )
            .clipped()
            .onAppear {
                canvasSize = viewport
            }
            .onChange(of: viewport) { _, newSize in
                canvasSize = newSize
            }
            .task(id: FocusAnimationKey(
                generation: state.stepGeneration,
                focusIDs: state.snapshot.focusNodeIDs,
                calm: calm
            )) {
                await animateFocusPointer(for: state)
            }
        }
    }

    private func emptyStateView(accent: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "scribble.variable")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(accent.opacity(0.8))
                .frame(width: 48, height: 48)
                .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(accent.opacity(0.24), lineWidth: 1)
                )
            Text("Ready to draw")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
        }
    }

    @ViewBuilder
    private func diagramLayers(
        state: BoardRenderState,
        scale: CGFloat,
        offset: CGSize,
        viewport: CGSize
    ) -> some View {
        let snapshot = state.snapshot
        let layout = state.layout
        let hasSpotlight = !snapshot.highlightedNodeIDs.isEmpty || !snapshot.highlightedEdgeIDs.isEmpty
        let groupNodes = snapshot.nodes.filter { $0.shape == .group }
        let regularNodes = snapshot.nodes.filter { $0.shape != .group }

        // Precompute which groups have a highlighted member node.
        let highlightedGroupIDs: Set<String> = {
            var ids = Set<String>()
            for node in regularNodes where snapshot.highlightedNodeIDs.contains(node.id) {
                if let gid = node.group {
                    ids.insert(gid)
                }
            }
            return ids
        }()

        ZStack {
            // Layer 1: Groups
            ForEach(groupNodes) { group in
                if let frame = layout.groupFrames[group.id] ?? layout.nodeFrames[group.id], isValidRect(frame) {
                    let screenCenter = worldToScreen(
                        CGPoint(x: frame.midX, y: frame.midY),
                        scale: scale,
                        offset: offset,
                        viewport: viewport
                    )
                    let isHighlighted = snapshot.highlightedNodeIDs.contains(group.id) || highlightedGroupIDs.contains(group.id)
                    let isDimmed = hasSpotlight && !isHighlighted
                    let tint = (group.color ?? .gray).color(accent: state.accent)

                    WhiteboardGroupView(
                        node: group,
                        tint: tint,
                        isHighlighted: isHighlighted,
                        isDimmed: isDimmed,
                        calm: calm
                    )
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(scale)
                    .position(screenCenter)
                }
            }

            // Layer 2: Edges
            ForEach(snapshot.edges) { edge in
                if let route = layout.edgeRoutes[edge.id], isValidRoute(route) {
                    let isNew = snapshot.newEdgeIDs.contains(edge.id)
                    let isHighlighted = snapshot.highlightedEdgeIDs.contains(edge.id)
                    let isDimmed = hasSpotlight && !isHighlighted

                    WhiteboardEdgeView(
                        edge: edge,
                        route: route,
                        accent: state.accent,
                        isNew: isNew,
                        isHighlighted: isHighlighted,
                        isDimmed: isDimmed,
                        stepGeneration: state.stepGeneration,
                        scale: scale,
                        offset: offset,
                        viewport: viewport,
                        calm: calm
                    )
                }
            }

            // Layer 3: Nodes
            ForEach(regularNodes) { node in
                if let frame = layout.nodeFrames[node.id] ?? layout.groupFrames[node.id], isValidRect(frame) {
                    let screenCenter = worldToScreen(
                        CGPoint(x: frame.midX, y: frame.midY),
                        scale: scale,
                        offset: offset,
                        viewport: viewport
                    )
                    let isNew = snapshot.newNodeIDs.contains(node.id)
                    let isUpdated = snapshot.updatedNodeIDs.contains(node.id)
                    let isHighlighted = snapshot.highlightedNodeIDs.contains(node.id)
                    let isDimmed = hasSpotlight && !isHighlighted

                    WhiteboardNodeView(
                        node: node,
                        accent: state.accent,
                        isNew: isNew,
                        isUpdated: isUpdated,
                        isHighlighted: isHighlighted,
                        isDimmed: isDimmed,
                        stepGeneration: state.stepGeneration,
                        calm: calm
                    )
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(scale)
                    .position(screenCenter)
                }
            }

            // Layer 4: Animated Pen Pointer
            if !calm, pointerVisible, let worldPt = pointerWorldPoint, isValidPoint(worldPt) {
                let screenPt = worldToScreen(worldPt, scale: scale, offset: offset, viewport: viewport)
                PenPointerView(accent: state.accent)
                    .position(screenPt)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.5)))
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Bottom Narration & Playback Bar

    private func narrationBar(state: BoardRenderState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let stepTitle = state.stepTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !stepTitle.isEmpty {
                    Text(stepTitle.uppercased())
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .tracking(0.5)
                        .foregroundStyle(state.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(state.accent.opacity(0.14), in: Capsule())
                }

                if state.stepCount > 0 {
                    SpeakingEqualizer(
                        active: state.isSpeaking && !calm,
                        accent: state.accent
                    )
                    .accessibilityHidden(true)
                }

                Spacer(minLength: 8)

                if state.stepCount > 0 {
                    stepProgressDots(state: state)
                }
            }

            HStack(alignment: .center, spacing: 14) {
                Group {
                    if !state.narration.isEmpty {
                        Text(state.narration)
                            .font(.system(size: 13))
                            .lineSpacing(2)
                            .lineLimit(3)
                            .foregroundStyle(.white.opacity(0.90))
                            .textSelection(.enabled)
                    } else if state.stepCount > 0 {
                        Text("Step \(min(max(state.stepIndex + 1, 1), state.stepCount))")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.42))
                    } else {
                        Text("Diagrams and explanations appear here as Fen walks through them.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.42))
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)

                playbackControls(state: state)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Color.black.opacity(0.22))
    }

    private func stepProgressDots(state: BoardRenderState) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<state.stepCount, id: \.self) { index in
                let isCurrent = index == state.stepIndex
                let isCompleted = index < state.stepIndex
                Button {
                    actions.onJump(index)
                } label: {
                    Capsule()
                        .fill(
                            isCurrent
                                ? state.accent
                                : (isCompleted ? state.accent.opacity(0.50) : .white.opacity(0.22))
                        )
                        .frame(width: isCurrent ? 18 : 6, height: 6)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 2)
                        .contentShape(Rectangle())
                        .animation(calm ? nil : .spring(duration: 0.28, bounce: 0.2), value: state.stepIndex)
                }
                .buttonStyle(.plain)
                .help("Go to step \(index + 1)")
                .accessibilityLabel("Step \(index + 1)")
            }
        }
    }

    private func playbackControls(state: BoardRenderState) -> some View {
        let canPrevious = state.stepIndex > 0
        let canNext = state.stepCount > 0 && state.stepIndex < state.stepCount - 1
        let canPlayAction = state.stepCount > 0

        let primaryIcon: String
        let primaryLabel: String
        let primaryHelp: String
        if state.isPlaying {
            primaryIcon = "pause.fill"
            primaryLabel = "Pause"
            primaryHelp = "Pause (Space)"
        } else if state.isFinished {
            primaryIcon = "arrow.counterclockwise"
            primaryLabel = "Replay"
            primaryHelp = "Replay from beginning"
        } else {
            primaryIcon = "play.fill"
            primaryLabel = "Play"
            primaryHelp = "Play (Space)"
        }

        return HStack(spacing: 6) {
            Button {
                actions.onPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(canPrevious ? 0.88 : 0.30))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(canPrevious ? 0.10 : 0.05), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canPrevious)
            .help("Previous step (←)")
            .accessibilityLabel("Previous step")

            Button {
                if state.isFinished && !state.isPlaying {
                    actions.onReplay()
                } else {
                    actions.onTogglePlay()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: primaryIcon)
                        .font(.system(size: 10.5, weight: .bold))
                    Text(primaryLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(canPlayAction ? Color(0x111217) : .white.opacity(0.35))
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(
                    canPlayAction ? state.accent : .white.opacity(0.08),
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canPlayAction)
            .help(primaryHelp)
            .accessibilityLabel(primaryLabel)

            Button {
                actions.onNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(canNext ? 0.88 : 0.30))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(canNext ? 0.10 : 0.05), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canNext)
            .help("Next step (→)")
            .accessibilityLabel("Next step")
        }
    }

    // MARK: - Camera & Focus Helpers

    private func activeCamera(for state: BoardRenderState, in viewport: CGSize) -> WhiteboardCamera {
        if userTransform {
            let safeScale = clampValue(manualScale, min: 0.3, max: 2.5)
            let safeOffset = CGSize(
                width: manualOffset.width.isFinite ? manualOffset.width : 0,
                height: manualOffset.height.isFinite ? manualOffset.height : 0
            )
            return WhiteboardCamera(scale: safeScale, offset: safeOffset)
        }
        let fitted = fitCamera(for: activeBounds(for: state), in: viewport)
        return WhiteboardCamera(scale: fitted.scale, offset: fitted.offset)
    }

    private func activeBounds(for state: BoardRenderState) -> CGRect {
        if isValidRect(state.visibleBounds) {
            return state.visibleBounds
        }
        if isValidRect(state.layout.contentBounds) {
            return state.layout.contentBounds
        }
        var unionRect = CGRect.null
        for node in state.snapshot.nodes {
            let frame = node.shape == .group
                ? state.layout.groupFrames[node.id]
                : state.layout.nodeFrames[node.id]
            if let frame, isValidRect(frame) {
                unionRect = unionRect.isNull ? frame : unionRect.union(frame)
            }
        }
        return unionRect.isNull ? .zero : unionRect
    }

    private func fitCamera(for bounds: CGRect, in viewport: CGSize) -> (scale: CGFloat, offset: CGSize) {
        guard isValidPositiveSize(viewport), isValidRect(bounds) else {
            return (1, .zero)
        }

        let effectiveW = max(bounds.width, 560)
        let effectiveH = max(bounds.height, 340)

        let availW = max(1, viewport.width - 80)
        let availH = max(1, viewport.height - 72)

        let rawScale = min(availW / effectiveW, availH / effectiveH)
        let scale = clampValue(rawScale, min: 0.35, max: 1.18)

        let offset = CGSize(
            width: -bounds.midX * scale,
            height: -bounds.midY * scale
        )
        guard scale.isFinite, offset.width.isFinite, offset.height.isFinite else {
            return (1, .zero)
        }
        return (scale, offset)
    }

    private func adjustZoom(factor: CGFloat) {
        let current = activeCamera(for: store.state, in: canvasSize)
        let newScale = clampValue(current.scale * factor, min: 0.3, max: 2.5)
        let ratio = current.scale > 0 ? newScale / current.scale : 1
        let newOffset = CGSize(
            width: current.offset.width * ratio,
            height: current.offset.height * ratio
        )
        userTransform = true
        manualScale = newScale
        manualOffset = newOffset
    }

    private func resetToFit() {
        userTransform = false
    }

    private func animateFocusPointer(for state: BoardRenderState) async {
        let focusIDs = state.snapshot.focusNodeIDs
        guard !calm, !focusIDs.isEmpty else {
            pointerVisible = false
            return
        }

        var targets: [CGPoint] = []
        for id in focusIDs {
            if let frame = state.layout.nodeFrames[id] ?? state.layout.groupFrames[id],
               isValidRect(frame) {
                // Rest slightly above top-right corner so the dot guides the eye without blocking labels.
                targets.append(CGPoint(x: frame.maxX - 8, y: frame.minY + 4))
            }
        }
        guard !targets.isEmpty else {
            pointerVisible = false
            return
        }

        for (index, point) in targets.enumerated() {
            if Task.isCancelled { return }
            if index == 0 && !pointerVisible {
                pointerWorldPoint = point
                withAnimation(.easeOut(duration: 0.22)) {
                    pointerVisible = true
                }
            } else {
                withAnimation(.spring(duration: 0.36, bounce: 0.18)) {
                    pointerWorldPoint = point
                    pointerVisible = true
                }
            }
            if index < targets.count - 1 {
                try? await Task.sleep(for: .milliseconds(380))
            }
        }
    }
}

// MARK: - Camera Transform & Geometry Helpers

private struct WhiteboardCamera: Equatable {
    var scale: CGFloat
    var offset: CGSize
}

private struct FocusAnimationKey: Equatable {
    let generation: Int
    let focusIDs: [String]
    let calm: Bool
}

private struct CameraViewport<Content: View>: View, Animatable {
    var scale: CGFloat
    var offsetX: CGFloat
    var offsetY: CGFloat
    let content: (CGFloat, CGSize) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(scale, AnimatablePair(offsetX, offsetY)) }
        set {
            scale = newValue.first
            offsetX = newValue.second.first
            offsetY = newValue.second.second
        }
    }

    var body: some View {
        content(scale, CGSize(width: offsetX, height: offsetY))
    }
}

private func worldToScreen(
    _ point: CGPoint,
    scale: CGFloat,
    offset: CGSize,
    viewport: CGSize
) -> CGPoint {
    let px = point.x.isFinite ? point.x : 0
    let py = point.y.isFinite ? point.y : 0
    let s = (scale.isFinite && scale > 0) ? scale : 1
    let ox = offset.width.isFinite ? offset.width : 0
    let oy = offset.height.isFinite ? offset.height : 0
    let vw = (viewport.width.isFinite && viewport.width > 0) ? viewport.width : 0
    let vh = (viewport.height.isFinite && viewport.height > 0) ? viewport.height : 0
    return CGPoint(
        x: vw * 0.5 + px * s + ox,
        y: vh * 0.5 + py * s + oy
    )
}

private func clampValue(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
    guard value.isFinite else { return lower }
    return Swift.min(Swift.max(value, lower), upper)
}

private func isValidPoint(_ p: CGPoint) -> Bool {
    p.x.isFinite && p.y.isFinite
}

private func isValidPositiveSize(_ s: CGSize) -> Bool {
    s.width.isFinite && s.height.isFinite && s.width > 0 && s.height > 0
}

private func isValidRect(_ r: CGRect) -> Bool {
    !r.isNull
        && r.origin.x.isFinite
        && r.origin.y.isFinite
        && r.size.width.isFinite
        && r.size.height.isFinite
        && r.size.width > 0
        && r.size.height > 0
}

private func isValidRoute(_ route: BoardEdgeRoute) -> Bool {
    isValidPoint(route.start)
        && isValidPoint(route.control1)
        && isValidPoint(route.control2)
        && isValidPoint(route.end)
        && isValidPoint(route.labelPoint)
        && route.startTangentAngle.isFinite
        && route.endTangentAngle.isFinite
}

// MARK: - Dot Grid Background

private struct DotGridBackground: View {
    let scale: CGFloat
    let offset: CGSize

    var body: some View {
        Canvas { context, size in
            guard isValidPositiveSize(size) else { return }
            let safeScale = clampValue(scale, min: 0.25, max: 3.0)
            var spacing = 24.0 * safeScale
            if spacing < 10 {
                spacing *= 2
            }
            guard spacing.isFinite, spacing >= 6 else { return }

            let originX = size.width * 0.5 + (offset.width.isFinite ? offset.width : 0)
            let originY = size.height * 0.5 + (offset.height.isFinite ? offset.height : 0)

            var startX = originX.truncatingRemainder(dividingBy: spacing)
            if startX < 0 { startX += spacing }
            var startY = originY.truncatingRemainder(dividingBy: spacing)
            if startY < 0 { startY += spacing }

            let dotDiameter = clampValue(1.55 * sqrt(safeScale), min: 1.0, max: 2.3)
            let half = dotDiameter * 0.5
            var path = Path()

            var y = startY
            while y <= size.height {
                var x = startX
                while x <= size.width {
                    path.addEllipse(in: CGRect(x: x - half, y: y - half, width: dotDiameter, height: dotDiameter))
                    x += spacing
                }
                y += spacing
            }

            context.fill(path, with: .color(.white.opacity(0.085)))
        }
    }
}

// MARK: - Layer 1: Groups

private struct WhiteboardGroupView: View {
    let node: BoardNode
    let tint: Color
    let isHighlighted: Bool
    let isDimmed: Bool
    let calm: Bool

    var body: some View {
        let cornerRadius: CGFloat = 14
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack(alignment: .topLeading) {
            shape
                .fill(tint.opacity(isHighlighted ? 0.11 : 0.07))
                .overlay(
                    shape.strokeBorder(
                        tint.opacity(isHighlighted ? 0.72 : 0.42),
                        style: StrokeStyle(lineWidth: isHighlighted ? 1.6 : 1.2, dash: [6, 5])
                    )
                )

            HStack(spacing: 6) {
                Circle()
                    .fill(tint.opacity(0.9))
                    .frame(width: 6, height: 6)

                Text(node.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)

                if let badge = node.badge?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(tint.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(0x111217).opacity(0.88), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 0.8))
            .padding(.top, 9)
            .padding(.leading, 10)
        }
        .opacity(isDimmed ? 0.42 : 1.0)
        .animation(calm ? nil : .easeInOut(duration: 0.25), value: isDimmed)
        .animation(calm ? nil : .easeInOut(duration: 0.25), value: isHighlighted)
    }
}

// MARK: - Layer 2: Edges

private struct WhiteboardEdgeView: View {
    let edge: BoardEdge
    let route: BoardEdgeRoute
    let accent: Color
    let isNew: Bool
    let isHighlighted: Bool
    let isDimmed: Bool
    let stepGeneration: Int
    let scale: CGFloat
    let offset: CGSize
    let viewport: CGSize
    let calm: Bool

    @State private var drawProgress: CGFloat

    init(
        edge: BoardEdge,
        route: BoardEdgeRoute,
        accent: Color,
        isNew: Bool,
        isHighlighted: Bool,
        isDimmed: Bool,
        stepGeneration: Int,
        scale: CGFloat,
        offset: CGSize,
        viewport: CGSize,
        calm: Bool
    ) {
        self.edge = edge
        self.route = route
        self.accent = accent
        self.isNew = isNew
        self.isHighlighted = isHighlighted
        self.isDimmed = isDimmed
        self.stepGeneration = stepGeneration
        self.scale = scale
        self.offset = offset
        self.viewport = viewport
        self.calm = calm
        _drawProgress = State(initialValue: (isNew && !calm) ? 0 : 1)
    }

    var body: some View {
        let startPt = worldToScreen(route.start, scale: scale, offset: offset, viewport: viewport)
        let ctrl1Pt = worldToScreen(route.control1, scale: scale, offset: offset, viewport: viewport)
        let ctrl2Pt = worldToScreen(route.control2, scale: scale, offset: offset, viewport: viewport)
        let endPt = worldToScreen(route.end, scale: scale, offset: offset, viewport: viewport)
        let labelPt = worldToScreen(route.labelPoint, scale: scale, offset: offset, viewport: viewport)

        let baseTint: Color = edge.color?.color(accent: accent) ?? .white.opacity(0.54)
        let strokeColor: Color = isHighlighted
            ? (edge.color?.color(accent: accent) ?? accent)
            : baseTint
        let strokeScale = clampValue(scale, min: 0.72, max: 1.25)
        let lineWidth = (isHighlighted ? 2.5 : 1.75) * strokeScale
        let dashPattern: [CGFloat] = edge.style == .dashed ? [6 * strokeScale, 5 * strokeScale] : []
        let strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dashPattern)

        let curvePath = Path { path in
            path.move(to: startPt)
            path.addCurve(to: endPt, control1: ctrl1Pt, control2: ctrl2Pt)
        }

        let headLength = (isHighlighted ? 10.5 : 9.0) * strokeScale
        let endHeadPath = arrowheadPath(at: endPt, angle: route.endTangentAngle, length: headLength)
        let startHeadPath = edge.bidirectional
            ? arrowheadPath(at: startPt, angle: route.startTangentAngle + .pi, length: headLength)
            : Path()

        ZStack {
            if isHighlighted {
                curvePath
                    .trim(from: 0, to: drawProgress)
                    .stroke(
                        strokeColor.opacity(0.32),
                        style: StrokeStyle(lineWidth: lineWidth + 4.5, lineCap: .round, lineJoin: .round)
                    )
                    .blur(radius: 3)
            }

            curvePath
                .trim(from: 0, to: drawProgress)
                .stroke(strokeColor, style: strokeStyle)

            endHeadPath
                .fill(strokeColor)
                .opacity(drawProgress >= 1 ? 1 : 0)
                .animation(calm ? nil : .easeIn(duration: 0.18).delay(0.36), value: drawProgress)

            if edge.bidirectional {
                startHeadPath
                    .fill(strokeColor)
                    .opacity(drawProgress >= 1 ? 1 : 0)
                    .animation(calm ? nil : .easeIn(duration: 0.18).delay(0.12), value: drawProgress)
            }

            if let label = edge.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(isHighlighted ? 0.98 : 0.84))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(0x111217).opacity(0.95), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(strokeColor.opacity(isHighlighted ? 0.62 : 0.28), lineWidth: 0.85)
                    )
                    .scaleEffect(clampValue(scale, min: 0.68, max: 1.15))
                    .position(labelPt)
                    .opacity(drawProgress >= 1 ? 1 : 0)
                    .animation(calm ? nil : .easeOut(duration: 0.22).delay(0.24), value: drawProgress)
            }
        }
        .opacity(isDimmed ? 0.25 : 1.0)
        .animation(calm ? nil : .easeInOut(duration: 0.25), value: isDimmed)
        .onAppear {
            if drawProgress < 1 {
                withAnimation(calm ? nil : .easeOut(duration: 0.55)) {
                    drawProgress = 1
                }
            }
        }
        .onChange(of: stepGeneration) {
            if isNew && !calm {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    drawProgress = 0
                }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.55)) {
                        drawProgress = 1
                    }
                }
            } else {
                drawProgress = 1
            }
        }
    }

    private func arrowheadPath(at tip: CGPoint, angle: Double, length: CGFloat) -> Path {
        guard isValidPoint(tip), angle.isFinite, length.isFinite, length > 0 else {
            return Path()
        }
        let spread: Double = 0.42
        let p1 = CGPoint(
            x: tip.x - length * CGFloat(cos(angle - spread)),
            y: tip.y - length * CGFloat(sin(angle - spread))
        )
        let notch = CGPoint(
            x: tip.x - length * 0.72 * CGFloat(cos(angle)),
            y: tip.y - length * 0.72 * CGFloat(sin(angle))
        )
        let p2 = CGPoint(
            x: tip.x - length * CGFloat(cos(angle + spread)),
            y: tip.y - length * CGFloat(sin(angle + spread))
        )
        return Path { path in
            path.move(to: tip)
            path.addLine(to: p1)
            path.addLine(to: notch)
            path.addLine(to: p2)
            path.closeSubpath()
        }
    }
}

// MARK: - Layer 3: Nodes

private struct WhiteboardNodeView: View {
    let node: BoardNode
    let accent: Color
    let isNew: Bool
    let isUpdated: Bool
    let isHighlighted: Bool
    let isDimmed: Bool
    let stepGeneration: Int
    let calm: Bool

    @State private var appearScale: CGFloat
    @State private var appearOpacity: Double
    @State private var updatePulse: Double = 0

    init(
        node: BoardNode,
        accent: Color,
        isNew: Bool,
        isUpdated: Bool,
        isHighlighted: Bool,
        isDimmed: Bool,
        stepGeneration: Int,
        calm: Bool
    ) {
        self.node = node
        self.accent = accent
        self.isNew = isNew
        self.isUpdated = isUpdated
        self.isHighlighted = isHighlighted
        self.isDimmed = isDimmed
        self.stepGeneration = stepGeneration
        self.calm = calm
        let animateIn = isNew && !calm
        _appearScale = State(initialValue: animateIn ? 0.85 : 1.0)
        _appearOpacity = State(initialValue: animateIn ? 0.0 : 1.0)
    }

    private var hasExplicitColor: Bool { node.color != nil }

    private var tint: Color {
        node.color?.color(accent: accent) ?? accent
    }

    private var borderColor: Color {
        if isHighlighted {
            return tint
        }
        if hasExplicitColor {
            return tint.opacity(0.62)
        }
        return .white.opacity(0.22)
    }

    var body: some View {
        nodeContent
            .scaleEffect(appearScale)
            .opacity(appearOpacity * (isDimmed ? 0.36 : 1.0))
            .shadow(
                color: isHighlighted ? tint.opacity(0.42) : .black.opacity(0.28),
                radius: isHighlighted ? 12 : 6,
                y: isHighlighted ? 0 : 3
            )
            .animation(calm ? nil : .easeInOut(duration: 0.25), value: isDimmed)
            .animation(calm ? nil : .easeInOut(duration: 0.25), value: isHighlighted)
            .onAppear {
                if appearOpacity < 1 || appearScale < 1 {
                    withAnimation(calm ? nil : .spring(duration: 0.42, bounce: 0.24)) {
                        appearScale = 1.0
                        appearOpacity = 1.0
                    }
                }
                if isUpdated && !calm {
                    triggerUpdatePulse()
                }
            }
            .onChange(of: stepGeneration) {
                if isNew && !calm {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        appearScale = 0.85
                        appearOpacity = 0.0
                    }
                    DispatchQueue.main.async {
                        withAnimation(.spring(duration: 0.42, bounce: 0.24)) {
                            appearScale = 1.0
                            appearOpacity = 1.0
                        }
                    }
                } else {
                    appearScale = 1.0
                    appearOpacity = 1.0
                }
                if isUpdated && !calm {
                    triggerUpdatePulse()
                }
            }
    }

    private func triggerUpdatePulse() {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            updatePulse = 1.0
        }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.85)) {
                updatePulse = 0.0
            }
        }
    }

    @ViewBuilder
    private var nodeContent: some View {
        switch node.shape {
        case .box, .group:
            boxNode
        case .pill:
            pillNode
        case .diamond:
            diamondNode
        case .cylinder:
            cylinderNode
        case .code:
            codeNode
        case .callout:
            calloutNode
        }
    }

    // 1. Box
    private var boxNode: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 3) {
            if let badge = nonEmpty(node.badge) {
                badgePill(badge)
            }

            Text(node.label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(nil)
                .minimumScaleFactor(0.85)

            if let subtitle = nonEmpty(node.subtitle) {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.66))
                    .multilineTextAlignment(.center)
                    .lineLimit(nil)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                shape.fill(Color(0x181B24))
                if hasExplicitColor {
                    shape.fill(tint.opacity(0.11))
                }
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(borderColor, lineWidth: isHighlighted ? 2.0 : 1.25))
        .overlay(
            shape.strokeBorder(tint.opacity(0.55 * updatePulse), lineWidth: 3)
                .blur(radius: 2)
        )
    }

    // 2. Pill
    private var pillNode: some View {
        let shape = Capsule()
        return VStack(spacing: 2) {
            if let badge = nonEmpty(node.badge) {
                badgePill(badge)
            }

            Text(node.label)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(nil)
                .minimumScaleFactor(0.82)

            if let subtitle = nonEmpty(node.subtitle) {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .lineLimit(nil)
                    .minimumScaleFactor(0.82)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                shape.fill(Color(0x181B24))
                shape.fill(tint.opacity(hasExplicitColor ? 0.18 : 0.10))
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isHighlighted ? tint : tint.opacity(hasExplicitColor ? 0.65 : 0.36),
                lineWidth: isHighlighted ? 2.0 : 1.25
            )
        )
        .overlay(
            shape.strokeBorder(tint.opacity(0.55 * updatePulse), lineWidth: 3)
                .blur(radius: 2)
        )
    }

    // 3. Diamond
    private var diamondNode: some View {
        let shape = DiamondShape()
        return GeometryReader { proxy in
            let w = max(1, proxy.size.width)
            let h = max(1, proxy.size.height)

            ZStack {
                shape.fill(Color(0x181B24))
                shape.fill(tint.opacity(hasExplicitColor ? 0.14 : 0.08))
                shape.stroke(
                    isHighlighted ? tint : (hasExplicitColor ? tint.opacity(0.68) : .white.opacity(0.32)),
                    style: StrokeStyle(lineWidth: isHighlighted ? 2.0 : 1.35, lineJoin: .round)
                )
                if updatePulse > 0.01 {
                    shape.stroke(tint.opacity(0.55 * updatePulse), lineWidth: 3)
                        .blur(radius: 2)
                }

                VStack(spacing: 2) {
                    if let badge = nonEmpty(node.badge) {
                        badgePill(badge)
                    }
                    Text(node.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(nil)
                        .minimumScaleFactor(0.75)

                    if let subtitle = nonEmpty(node.subtitle) {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.66))
                            .multilineTextAlignment(.center)
                            .lineLimit(nil)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, w * 0.20)
                .padding(.vertical, h * 0.18)
            }
        }
    }

    // 4. Cylinder
    private var cylinderNode: some View {
        GeometryReader { proxy in
            let w = max(1, proxy.size.width)
            let h = max(1, proxy.size.height)
            let capH = min(22, max(12, h * 0.22))
            let shape = CylinderShape(capHeight: capH)
            let rimColor = isHighlighted ? tint : (hasExplicitColor ? tint.opacity(0.65) : .white.opacity(0.28))

            ZStack(alignment: .top) {
                shape.fill(Color(0x181B24))
                shape.fill(tint.opacity(hasExplicitColor ? 0.12 : 0.05))

                // Subtle shading band under the top rim to accentuate cylinder depth.
                LinearGradient(
                    colors: [.black.opacity(0.24), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: capH * 1.15)
                .offset(y: capH * 0.5)
                .clipShape(shape)

                // Top cap ellipse
                Ellipse()
                    .fill(Color(0x202430))
                    .overlay(Ellipse().fill(tint.opacity(hasExplicitColor ? 0.20 : 0.09)))
                    .overlay(Ellipse().strokeBorder(rimColor.opacity(0.85), lineWidth: 1.1))
                    .frame(width: w, height: capH)

                shape.stroke(rimColor, lineWidth: isHighlighted ? 2.0 : 1.3)

                if updatePulse > 0.01 {
                    shape.stroke(tint.opacity(0.55 * updatePulse), lineWidth: 3)
                        .blur(radius: 2)
                }

                VStack(spacing: 2.5) {
                    if let badge = nonEmpty(node.badge) {
                        badgePill(badge)
                    }
                    Text(node.label)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(nil)
                        .minimumScaleFactor(0.82)

                    if let subtitle = nonEmpty(node.subtitle) {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.66))
                            .multilineTextAlignment(.center)
                            .lineLimit(nil)
                            .minimumScaleFactor(0.82)
                    }
                }
                .padding(.top, capH * 0.95)
                .padding(.bottom, capH * 0.4)
                .padding(.horizontal, 12)
                .frame(width: w, height: h)
            }
        }
    }

    // 5. Code Card
    private var codeNode: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let codeBody = nonEmpty(node.code) ?? nonEmpty(node.subtitle) ?? ""

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.9))

                Text(node.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let badge = nonEmpty(node.badge) {
                    badgePill(badge)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.045))

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)

            Text(codeBody)
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .minimumScaleFactor(0.80)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(0x0B0C10))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isHighlighted ? tint : (hasExplicitColor ? tint.opacity(0.55) : .white.opacity(0.16)),
                lineWidth: isHighlighted ? 2.0 : 1.15
            )
        )
        .overlay(
            shape.strokeBorder(tint.opacity(0.55 * updatePulse), lineWidth: 3)
                .blur(radius: 2)
        )
    }

    // 6. Callout
    private var calloutNode: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let accentBarColor = node.color?.color(accent: accent) ?? accent

        return HStack(spacing: 0) {
            Rectangle()
                .fill(accentBarColor)
                .frame(width: 3.5)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(node.label)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(nil)
                        .minimumScaleFactor(0.85)

                    Spacer(minLength: 4)

                    if let badge = nonEmpty(node.badge) {
                        badgePill(badge)
                    }
                }

                if let subtitle = nonEmpty(node.subtitle) {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.leading)
                        .lineLimit(nil)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .background {
            ZStack {
                Color(0x161820)
                accentBarColor.opacity(0.06)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isHighlighted ? accentBarColor : .white.opacity(0.14),
                lineWidth: isHighlighted ? 2.0 : 1.0
            )
        )
        .overlay(
            shape.strokeBorder(accentBarColor.opacity(0.55 * updatePulse), lineWidth: 3)
                .blur(radius: 2)
        )
    }

    private func badgePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 0.6))
            .fixedSize()
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Custom Vector Shapes

private struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard isValidRect(rect) else { return Path() }
        return Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
        }
    }
}

private struct CylinderShape: Shape {
    let capHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        guard isValidRect(rect) else { return Path() }
        let safeCap = clampValue(capHeight, min: 4, max: rect.height * 0.45)
        let rx = rect.width * 0.5
        let ry = safeCap * 0.5
        let topY = rect.minY + ry
        let bottomY = rect.maxY - ry
        let k: CGFloat = 0.5522847498

        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: topY))
            // Top arch (left -> top -> right)
            path.addCurve(
                to: CGPoint(x: rect.midX, y: rect.minY),
                control1: CGPoint(x: rect.minX, y: topY - ry * k),
                control2: CGPoint(x: rect.midX - rx * k, y: rect.minY)
            )
            path.addCurve(
                to: CGPoint(x: rect.maxX, y: topY),
                control1: CGPoint(x: rect.midX + rx * k, y: rect.minY),
                control2: CGPoint(x: rect.maxX, y: topY - ry * k)
            )
            // Right edge down
            path.addLine(to: CGPoint(x: rect.maxX, y: bottomY))
            // Bottom arch (right -> bottom -> left)
            path.addCurve(
                to: CGPoint(x: rect.midX, y: rect.maxY),
                control1: CGPoint(x: rect.maxX, y: bottomY + ry * k),
                control2: CGPoint(x: rect.midX + rx * k, y: rect.maxY)
            )
            path.addCurve(
                to: CGPoint(x: rect.minX, y: bottomY),
                control1: CGPoint(x: rect.midX - rx * k, y: rect.maxY),
                control2: CGPoint(x: rect.minX, y: bottomY + ry * k)
            )
            path.closeSubpath()
        }
    }
}

// MARK: - Layer 4: Animated Pen Pointer

private struct PenPointerView: View {
    let accent: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.28))
                .frame(width: 22, height: 22)
                .blur(radius: 2)

            Circle()
                .fill(accent)
                .frame(width: 10, height: 10)
                .overlay(
                    Circle()
                        .fill(.white.opacity(0.78))
                        .frame(width: 4, height: 4)
                )
                .shadow(color: accent.opacity(0.65), radius: 5)
        }
    }
}

// MARK: - Speaking Equalizer

private struct SpeakingEqualizer: View {
    let active: Bool
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<4, id: \.self) { index in
                    let height = barHeight(for: index, time: t)
                    Capsule()
                        .fill(active ? accent : .white.opacity(0.24))
                        .frame(width: 2.5, height: height)
                }
            }
            .frame(height: 14, alignment: .center)
        }
    }

    private func barHeight(for index: Int, time: TimeInterval) -> CGFloat {
        guard active, time.isFinite else {
            return [4.5, 6.5, 5.0, 4.0][index]
        }
        let speed = 5.2 + Double(index) * 1.35
        let phase = Double(index) * 1.15
        let wave = (sin(time * speed + phase) + 1.0) * 0.5
        let harmonic = (cos(time * (speed * 0.6) - phase) + 1.0) * 0.5
        let combined = wave * 0.65 + harmonic * 0.35
        return CGFloat(3.5 + combined * 10.0)
    }
}
