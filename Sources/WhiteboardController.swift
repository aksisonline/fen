import AppKit
import Observation
import SwiftUI

/// Owns the whiteboard: the deck being shown, its panel, and the narrated walk through its steps.
@MainActor @Observable final class WhiteboardController {
    let store = WhiteboardStore()
    @ObservationIgnored private var panel: WhiteboardPanel?
    private var deck: BoardDeck?
    @ObservationIgnored private var fullLayout: BoardLayoutResult = .empty
    private(set) var isOpen = false
    private(set) var isPlaying = false
    private(set) var sessionVersion = 0      // goes up whenever there's something new on the board
    @ObservationIgnored private var currentStep = 0
    @ObservationIgnored private var playbackToken = 0
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var holdingMic = false

    @ObservationIgnored var speak: @MainActor (String) async -> Void = { _ in }
    @ObservationIgnored var stopSpeech: @MainActor () -> Void = {}
    @ObservationIgnored var isVoiceEnabled: @MainActor () -> Bool = { false }
    @ObservationIgnored var accentColor: @MainActor () -> Color = { Color(0xF08C3E) }
    @ObservationIgnored var anchorPoint: @MainActor () -> CGPoint = { .zero }
    @ObservationIgnored var onPlaybackChange: @MainActor (Bool) -> Void = { _ in }
    @ObservationIgnored var onMicHold: @MainActor (Bool) -> Void = { _ in }

    var activeTitle: String? { isOpen ? deck?.title : nil }
    var visibleNodeIDs: [String] { isOpen ? store.state.snapshot.nodes.map(\.id) : [] }
    var deckNodeSummaries: [String] {
        guard isOpen, let deck else { return [] }
        return WhiteboardEngine.unionGraph(steps: deck.steps).nodes.map { "\($0.id) (\($0.label))" }
    }

    // MARK: - Commands

    /// Does what the model asked, and says what happened in words meant for the model.
    func execute(_ command: BoardCommand) -> String {
        switch command {
        case .open(let new):
            cancelPlayback()
            deck = new
            let ids = relayout(new)
            show(from: 0)
            return "Whiteboard opened: “\(new.title)” (\(new.steps.count) steps; nodes: \(ids)). Narration has started — reply very briefly without repeating the steps."
        case .append(let title, let layout, let more):
            guard isOpen, var grown = deck else {
                return execute(.open(BoardDeck(title: title ?? "Whiteboard", layout: layout ?? .auto, steps: more)))
            }
            cancelPlayback()
            let firstNew = grown.steps.count
            grown.steps += Self.distinct(more, after: grown.steps)
            if let title { grown.title = title }
            if let layout { grown.layout = layout }
            deck = grown
            let ids = relayout(grown)
            show(from: firstNew)
            return "Whiteboard updated: “\(grown.title)” (\(grown.steps.count) steps; nodes: \(ids)). Narration has started — reply very briefly without repeating the steps."
        case .clear:
            cancelPlayback()
            deck = nil
            fullLayout = .empty
            currentStep = 0
            store.state = BoardRenderState(accent: accentColor())
            hide()
            return "Whiteboard cleared."
        case .close:
            cancelPlayback()
            hide()
            return "Whiteboard closed."
        }
    }

    private func relayout(_ deck: BoardDeck) -> String {
        let graph = WhiteboardEngine.unionGraph(steps: deck.steps)
        fullLayout = WhiteboardEngine.layout(nodes: graph.nodes, edges: graph.edges, mode: deck.layout)
        return graph.nodes.map(\.id).joined(separator: ", ")
    }

    private func show(from index: Int) {
        sessionVersion += 1
        let panel = panel ?? WhiteboardPanel(store: store, actions: actions())
        self.panel = panel
        isOpen = true
        panel.present(near: anchorPoint())
        startPlayback(from: index)
    }

    private func hide() {
        panel?.orderOut(nil)
        isOpen = false
    }

    /// Keeps appended edge IDs from colliding with or overwriting earlier steps, and remaps matching highlights.
    private static func distinct(_ more: [BoardStep], after old: [BoardStep]) -> [BoardStep] {
        var used = Set<String>()
        var endpoints: [String: (String, String)] = [:]
        var knownNodes = Set(old.flatMap { $0.addNodes.map(\.id) })
        for step in old {
            for edge in step.addEdges {
                used.insert(edge.id)
                endpoints[edge.id] = (edge.from, edge.to)
            }
        }
        for step in more {
            for node in step.addNodes { knownNodes.insert(node.id) }
        }
        var renamed: [String: String] = [:]
        return more.map { step in
            var step = step
            var stepRemap: [String: String] = [:]
            step.addEdges = step.addEdges.map { edge in
                let original = edge.id
                var id = original
                if used.contains(id) {
                    let stem = "\(edge.from)->\(edge.to)#"
                    if id.hasPrefix(stem), var n = Int(id.dropFirst(stem.count)) {
                        repeat { n += 1; id = stem + String(n) } while used.contains(id)
                    } else if let prev = endpoints[id], prev != (edge.from, edge.to) {
                        var suffix = 2
                        repeat { id = "\(original)#\(suffix)"; suffix += 1 } while used.contains(id)
                    }
                }
                if id != original {
                    renamed[original] = id
                    stepRemap[original] = id
                }
                used.insert(id)
                endpoints[id] = (edge.from, edge.to)
                return BoardEdge(id: id, from: edge.from, to: edge.to, label: edge.label, style: edge.style, bidirectional: edge.bidirectional, color: edge.color)
            }
            step.highlight = step.highlight.map { h in
                if knownNodes.contains(h) { return h }
                return stepRemap[h] ?? renamed[h] ?? h
            }
            return step
        }
    }

    private func actions() -> WhiteboardActions {
        WhiteboardActions(
            onPrevious: { [weak self] in self?.previous() },
            onTogglePlay: { [weak self] in self?.togglePlay() },
            onNext: { [weak self] in self?.next() },
            onJump: { [weak self] in self?.jump(to: $0) },
            onReplay: { [weak self] in self?.replay() },
            onClear: { [weak self] in self?.clear() },
            onClose: { [weak self] in self?.close() })
    }

    // MARK: - Controls

    func play() {
        if store.state.isFinished { return replay() }
        startPlayback(from: currentStep)
    }
    func pause() { cancelPlayback() }
    func togglePlay() { isPlaying ? pause() : play() }
    func next(autoplay: Bool = false) {
        guard let deck, currentStep + 1 < deck.steps.count else { return }
        jump(to: currentStep + 1, autoplay: autoplay)
    }
    func previous(autoplay: Bool = false) {
        guard currentStep > 0 else { return }
        jump(to: currentStep - 1, autoplay: autoplay)
    }
    /// Carries on narrating if requested, playing, or finished; a paused board only turns the page.
    func jump(to index: Int, autoplay: Bool = false) {
        guard let deck, !deck.steps.isEmpty else { return }
        let target = min(max(index, 0), deck.steps.count - 1)
        if autoplay || isPlaying || store.state.isFinished { return startPlayback(from: target) }
        cancelPlayback()
        currentStep = target
        renderStep(target, playing: false, speaking: false, finished: false, bumpGeneration: true)
    }
    func replay() { startPlayback(from: 0) }
    func clear() { _ = execute(.clear) }
    func close() { _ = execute(.close) }
    func refreshAccent() { store.state.accent = accentColor() }

    // MARK: - Playback

    private func setPlaybackActive(_ active: Bool) {
        isPlaying = active
        if active != holdingMic {
            holdingMic = active
            onMicHold(active)
        }
        onPlaybackChange(active)
    }

    private func cancelPlayback() {
        playbackToken += 1
        playbackTask?.cancel()
        playbackTask = nil
        store.state.isPlaying = false
        store.state.isSpeaking = false
        stopSpeech()
        setPlaybackActive(false)
    }

    private func renderStep(_ index: Int, playing: Bool, speaking: Bool, finished: Bool, bumpGeneration: Bool) {
        guard let deck, deck.steps.indices.contains(index) else { return }
        let step = deck.steps[index], snapshot = WhiteboardEngine.snapshot(steps: deck.steps, upTo: index)
        var state = store.state
        state.title = deck.title
        state.stepIndex = index
        state.stepCount = deck.steps.count
        state.stepTitle = step.title
        state.narration = step.say
        state.isPlaying = playing
        state.isSpeaking = speaking
        state.isFinished = finished
        state.deckVersion = sessionVersion
        if bumpGeneration { state.stepGeneration += 1 }
        state.snapshot = snapshot
        state.layout = fullLayout
        state.visibleBounds = WhiteboardEngine.visibleBounds(for: snapshot, in: fullLayout)
        state.accent = accentColor()
        store.state = state
    }

    /// Puts a step up at once, so controls pressed in quick succession always count from the right place.
    private func present(_ index: Int) {
        currentStep = index
        setPlaybackActive(true)
        renderStep(index, playing: true, speaking: false, finished: false, bumpGeneration: true)
    }

    private func startPlayback(from start: Int) {
        cancelPlayback()
        guard isOpen, let deck, deck.steps.indices.contains(start) else { return }
        present(start)
        let token = playbackToken
        playbackTask = Task { await run(from: start, token: token) }
    }

    /// Walks on from a step that's already up. Anything that cancels it also changes the token.
    private func run(from start: Int, token: Int) async {
        var current: Bool { !Task.isCancelled && token == playbackToken }
        func wait(_ time: Duration) async -> Bool { try? await Task.sleep(for: time); return current }
        var i = start
        while current, let deck, deck.steps.indices.contains(i) {
            if i != start { present(i) }
            let say = deck.steps[i].say
            // Time for it to draw in.
            guard await wait(.milliseconds(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 100 : 450)) else { return }
            if say.isEmpty {
                guard await wait(.seconds(1.8)) else { return }
            } else if isVoiceEnabled() {
                store.state.isSpeaking = true
                await speak(say)
                guard current else { return }
                store.state.isSpeaking = false
            } else {
                guard await wait(.seconds(max(2.4, min(10.0, Double(say.count) / 15.0)))) else { return }
            }
            guard i + 1 < deck.steps.count else { break }
            guard await wait(.milliseconds(450)) else { return }
            i += 1
        }
        guard current else { return }
        store.state.isPlaying = false
        store.state.isSpeaking = false
        store.state.isFinished = true
        playbackTask = nil
        setPlaybackActive(false)
    }
}
