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

    @ObservationIgnored var speak: @MainActor (String) async -> Void = { _ in }
    @ObservationIgnored var stopSpeech: @MainActor () -> Void = {}
    @ObservationIgnored var isVoiceEnabled: @MainActor () -> Bool = { false }
    @ObservationIgnored var accentColor: @MainActor () -> Color = { Color(0xF08C3E) }
    @ObservationIgnored var anchorPoint: @MainActor () -> CGPoint = { .zero }

    var activeTitle: String? { isOpen ? deck?.title : nil }
    var visibleNodeIDs: [String] { isOpen ? store.state.snapshot.nodes.map(\.id) : [] }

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
            guard var grown = deck else {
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

    /// Made-up edge names (`from->to#N`) start again with every command, so appended ones move past those already taken.
    private static func distinct(_ more: [BoardStep], after old: [BoardStep]) -> [BoardStep] {
        var used = Set(old.flatMap { $0.addEdges.map(\.id) })
        return more.map { step in
            var step = step
            step.addEdges = step.addEdges.map { edge in
                let stem = "\(edge.from)->\(edge.to)#"
                var id = edge.id
                if used.contains(id), id.hasPrefix(stem), var n = Int(id.dropFirst(stem.count)) {
                    repeat { n += 1; id = stem + String(n) } while used.contains(id)
                }
                used.insert(id)
                return BoardEdge(id: id, from: edge.from, to: edge.to, label: edge.label, style: edge.style, bidirectional: edge.bidirectional, color: edge.color)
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
    func next() { jump(to: currentStep + 1) }
    func previous() { jump(to: currentStep - 1) }
    /// Carries on narrating if it was, or had finished; a paused board only turns the page.
    func jump(to index: Int) {
        guard let deck, !deck.steps.isEmpty else { return }
        let target = min(max(index, 0), deck.steps.count - 1)
        if isPlaying || store.state.isFinished { return startPlayback(from: target) }
        cancelPlayback()
        currentStep = target
        renderStep(target, playing: false, speaking: false, finished: false, bumpGeneration: true)
    }
    func replay() { startPlayback(from: 0) }
    func clear() { _ = execute(.clear) }
    func close() { _ = execute(.close) }
    func refreshAccent() { store.state.accent = accentColor() }

    // MARK: - Playback

    private func cancelPlayback() {
        playbackToken += 1
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
        store.state.isPlaying = false
        store.state.isSpeaking = false
        stopSpeech()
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
        isPlaying = true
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
        isPlaying = false
        store.state.isPlaying = false
        store.state.isSpeaking = false
        store.state.isFinished = true
        playbackTask = nil
    }
}
