import AppKit
import Observation
import SwiftUI

/// Owns the stage: the deck being shown, its panels, and the narrated walk through its steps.
@MainActor @Observable final class StageController {
    let store = StageStore()
    @ObservationIgnored private var backdropPanel: StageBackdropPanel?
    @ObservationIgnored private var annotationPanel: StageAnnotationPanel?
    @ObservationIgnored private var controlPanel: StageControlPanel?
    @ObservationIgnored private var controlArea: CGRect?     // where the controls were last put
    @ObservationIgnored private var panels3D: [String: Stage3DPanelController] = [:]
    @ObservationIgnored private var targetScreen: NSScreen?
    @ObservationIgnored private var needsRaise = false
    private var deck: StageDeck?
    private(set) var isOpen = false
    private(set) var isPlaying = false
    private(set) var sessionVersion = 0      // goes up whenever there's something new on the stage
    @ObservationIgnored private var deckVersion = 0          // only for a new deck, so appending keeps what's drawn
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
    /// What's on the stage once every step has played, so a follow-up can name it.
    var deckItemSummaries: [String] {
        guard isOpen, let deck else { return [] }
        return Self.summaries(of: deck.steps)
    }

    // MARK: - Commands

    /// Does what the model asked, and says what happened in words meant for the model.
    func execute(_ command: StageCommand) -> String {
        switch command {
        case .open(let new):
            cancelPlayback()
            tearDown3D()
            deck = new
            store.state.dimBackdrop = new.dimBackdrop
            sessionVersion += 1
            deckVersion = sessionVersion
            targetScreen = resolveScreen(near: anchorPoint())
            show(from: 0)
            return "Explanation started on screen: “\(new.title)” (\(new.steps.count) steps; items: \(itemList())). Narration is running — reply very briefly without repeating the steps."
        case .append(let title, let more):
            guard isOpen, var grown = deck else {
                return execute(.open(StageDeck(title: title ?? "Explanation", dimBackdrop: true, steps: more)))
            }
            cancelPlayback()
            let firstNew = grown.steps.count
            grown.steps += Self.distinct(more, after: grown.steps)
            if let title { grown.title = title }
            deck = grown
            sessionVersion += 1
            show(from: firstNew)
            return "Explanation updated: “\(grown.title)” (\(grown.steps.count) steps; items: \(itemList())). Narration is running — reply very briefly without repeating the steps."
        case .clear:
            cancelPlayback()
            tearDown3D()
            deck = nil
            currentStep = 0
            store.state = StageRenderState(accent: accentColor())
            hide()
            return "Cleared the explanation."
        case .close:
            cancelPlayback()
            tearDown3D()
            hide()
            return "Closed the explanation."
        }
    }

    private func itemList() -> String {
        let all = deckItemSummaries
        return all.prefix(40).joined(separator: ", ") + (all.count > 40 ? ", …" : "")
    }

    static func summaries(of steps: [StageStep]) -> [String] {
        StageEngine.snapshot(steps: steps, upTo: steps.count - 1).items.map { item in
            let parts = item.scene3D?.parts.map(\.id) ?? []
            return "\(item.id) (\(item.kind.rawValue)\(parts.isEmpty ? "" : ": " + parts.joined(separator: ", ")))"
        }
    }

    // MARK: - Appending

    /// The made-up names (`item_s0_0`, `part_0`) start over with every call, so appended ones are
    /// renamed where they would overwrite something earlier. References from then on follow them.
    static func distinct(_ more: [StageStep], after old: [StageStep]) -> [StageStep] {
        func madeUp(_ id: String, _ pattern: String) -> Bool { id.range(of: pattern, options: .regularExpression) != nil }
        var usedItems = Set<String>(), usedParts: [String: Set<String>] = [:]
        for step in old {
            for item in step.add {
                usedItems.insert(item.id)
                usedParts[item.id, default: []].formUnion(item.scene3D?.parts.map(\.id) ?? [])
            }
            for addition in step.addParts { usedParts[addition.sceneID, default: []].insert(addition.part.id) }
        }
        // A new name mustn't land on one that's still to come, either.
        var taken = usedItems, takenParts = Set(usedParts.values.joined())
        for step in more {
            taken.formUnion(step.add.map(\.id))
            takenParts.formUnion(step.add.flatMap { $0.scene3D?.parts.map(\.id) ?? [] })
            takenParts.formUnion(step.addParts.map(\.part.id))
        }

        var items: [String: String] = [:], parts: [String: [String: String]] = [:]     // old name → new, parts by scene
        func item(_ id: String) -> String { items[id] ?? id }
        func ref(_ name: String) -> String {
            if let new = items[name] { return new }
            guard let dot = name.firstIndex(of: ".") else { return name }
            let scene = item(String(name[..<dot])), part = String(name[name.index(after: dot)...])
            return "\(scene).\(parts[scene]?[part] ?? part)"
        }
        func moved(_ motion: StageMotion) -> StageMotion {
            switch motion {
            case .orbit(let center, let around, let radius, let speed, let phase):
                .orbit(center: center, aroundID: around.map(ref), radius: radius, speed: speed, phase: phase)
            case .along(let path, let speed, let loop): .along(pathID: ref(path), speed: speed, loop: loop)
            default: motion
            }
        }

        return more.map { step in
            var step = step
            for added in step.add where usedItems.contains(added.id) && madeUp(added.id, #"^item_s\d+_\d+(_\d+)?$"#) {
                var n = 2
                while taken.contains("\(added.id)_\(n)") { n += 1 }
                items[added.id] = "\(added.id)_\(n)"
                taken.insert("\(added.id)_\(n)")
            }
            // Parts first, so that anything else in this step can follow them.
            step.addParts = step.addParts.map { addition in
                let scene = item(addition.sceneID), original = addition.part.id
                var id = original
                if usedParts[scene]?.contains(id) == true, madeUp(id, #"^part_\d+$"#) {
                    var n = 0
                    while takenParts.contains("part_\(n)") { n += 1 }
                    id = "part_\(n)"
                    parts[scene, default: [:]][original] = id
                    takenParts.insert(id)
                }
                return Stage3DPartAddition(sceneID: scene, part: addition.part.renamed(id))
            }
            step.add = step.add.map { old in
                var new = old.renamed(item(old.id))
                new.fromID = old.fromID.map(ref)
                new.toID = old.toID.map(ref)
                new.anchorID = old.anchorID.map(ref)
                new.motion = moved(old.motion)
                return new
            }
            step.animate = step.animate.map { old in
                var new = old.retargeted(ref(old.target))
                new.motion = old.motion.map(moved)
                return new
            }
            step.highlight = step.highlight.map(ref)
            return step
        }
    }

    // MARK: - Screen and panels

    /// The screen Fen is on. `anchor` is global with a top-left origin, as `Guide.dot` is.
    private func resolveScreen(near anchor: CGPoint) -> NSScreen? {
        let point = NSPoint(x: anchor.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - anchor.y)
        return NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// The screen the stage is on, if it's still plugged in, or else the one Fen is on.
    private func currentScreen() -> NSScreen? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let number = targetScreen?.deviceDescription[key] as? NSNumber
        targetScreen = NSScreen.screens.first { number != nil && $0.deviceDescription[key] as? NSNumber == number }
            ?? resolveScreen(near: anchorPoint())
        return targetScreen
    }

    /// Makes whatever panels are missing and fits them to the screen, leaving alone what's already right.
    private func ensurePanels(on screen: NSScreen) {
        let backdrop = backdropPanel ?? StageBackdropPanel(store: store)
        backdropPanel = backdrop
        let annotation = annotationPanel ?? StageAnnotationPanel(store: store)
        annotationPanel = annotation
        for panel in [backdrop, annotation] as [NSPanel] where panel.frame != screen.frame { panel.setFrame(screen.frame, display: true) }
        if controlPanel == nil {
            controlPanel = StageControlPanel(store: store, actions: actions())
            controlArea = nil
        }
        if controlArea != screen.visibleFrame {
            controlPanel?.position(on: screen)
            controlArea = screen.visibleFrame
        }
    }

    private func show(from index: Int) {
        if let screen = currentScreen() { ensurePanels(on: screen) }
        isOpen = true
        needsRaise = true
        backdropPanel?.orderFrontRegardless()
        startPlayback(from: index)
    }

    /// The 3D panels sit above the backdrop, so only what goes over them needs bringing forward.
    private func raise() {
        annotationPanel?.orderFrontRegardless()
        controlPanel?.orderFrontRegardless()
        needsRaise = false
    }

    private func hide() {
        backdropPanel?.orderOut(nil)
        annotationPanel?.orderOut(nil)
        controlPanel?.orderOut(nil)
        isOpen = false
    }

    private func tearDown3D() {
        panels3D.values.forEach { $0.teardown() }
        panels3D = [:]
        store.projections = [:]
    }

    private static func belongs(_ key: String, to scene: String) -> Bool { key == scene || key.hasPrefix("\(scene).") }

    /// With something else in the spotlight, `__dim__` matches no part, so the whole scene steps back.
    static func spotlight(for id: String, in snapshot: StageSnapshot) -> Set<String> {
        if let parts = snapshot.highlighted3DParts[id], !parts.isEmpty { return parts }
        let elsewhere = !snapshot.highlightedItemIDs.isEmpty || !snapshot.highlighted3DParts.isEmpty
        return elsewhere && !snapshot.highlightedItemIDs.contains(id) ? ["__dim__"] : []
    }

    /// One panel for each 3D scene in the picture, and none for those that have gone.
    private func sync3D(_ snapshot: StageSnapshot, transform: StageTransform, on screen: NSScreen) {
        let scenes = snapshot.items.filter { $0.kind == .scene3d }
        let visible = Set(scenes.map(\.id))
        for (id, controller) in panels3D where !visible.contains(id) {
            controller.teardown()                // which says nothing about its parts being gone
            panels3D[id] = nil
            store.projections = store.projections.filter { !Self.belongs($0.key, to: id) }
        }
        for item in scenes {
            let id = item.id
            let controller = panels3D[id] ?? Stage3DPanelController(sceneID: id) { [weak self] found in
                guard let self else { return }
                var all = store.projections.filter { !Self.belongs($0.key, to: id) }
                all.merge(found) { $1 }
                store.projections = all
            }
            if panels3D[id] == nil {
                panels3D[id] = controller
                needsRaise = true
            }
            controller.apply(
                item: item,
                panelRect: transform.toScreenRect(center: CGPoint(x: item.x, y: item.y), size: CGSize(width: item.width, height: item.height)),
                on: screen.frame, transform: transform, accent: accentColor(),
                highlightedPartIDs: Self.spotlight(for: id, in: snapshot),
                duration: snapshot.animationDuration, calm: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            controller.emitProjectionsNow()
        }
    }

    /// Called when screens come, go or change size.
    func recheck() {
        guard isOpen else { return }
        controlArea = nil
        needsRaise = true
        backdropPanel?.orderFrontRegardless()
        renderStep(currentStep, playing: store.state.isPlaying, speaking: store.state.isSpeaking, finished: store.state.isFinished, bumpGeneration: false)
    }

    private func actions() -> StageActions {
        StageActions(
            onPrevious: { [weak self] in self?.previous() },
            onTogglePlay: { [weak self] in self?.togglePlay() },
            onNext: { [weak self] in self?.next() },
            onJump: { [weak self] in self?.jump(to: $0) },
            onReplay: { [weak self] in self?.replay() },
            onToggleDim: { [weak self] in self?.toggleDim() },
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
    /// Carries on narrating if requested, playing, or finished; a paused stage only turns the page.
    func jump(to index: Int, autoplay: Bool = false) {
        guard isOpen, let deck, !deck.steps.isEmpty else { return }
        let target = min(max(index, 0), deck.steps.count - 1)
        if autoplay || isPlaying || store.state.isFinished { return startPlayback(from: target) }
        cancelPlayback()
        currentStep = target
        renderStep(target, playing: false, speaking: false, finished: false, bumpGeneration: true)
    }
    func replay() { startPlayback(from: 0) }
    func toggleDim() {
        store.state.dimBackdrop.toggle()
        deck?.dimBackdrop = store.state.dimBackdrop      // later steps keep the user's choice
    }
    func clear() { _ = execute(.clear) }
    func close() { _ = execute(.close) }
    func refreshAccent() {
        store.state.accent = accentColor()
        // The 3D panels are only told their color when a step is put up.
        if isOpen, !panels3D.isEmpty { renderStep(currentStep, playing: store.state.isPlaying, speaking: store.state.isSpeaking, finished: store.state.isFinished, bumpGeneration: false) }
    }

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
        let step = deck.steps[index], snapshot = StageEngine.snapshot(steps: deck.steps, upTo: index)
        let screen = currentScreen()
        var state = store.state
        state.title = deck.title
        state.stepIndex = index
        state.stepCount = deck.steps.count
        state.stepTitle = step.title
        state.narration = step.say
        state.isPlaying = playing
        state.isSpeaking = speaking
        state.isFinished = finished
        state.dimBackdrop = deck.dimBackdrop
        state.deckVersion = deckVersion
        if bumpGeneration { state.stepGeneration += 1 }
        state.snapshot = snapshot
        if let screen { state.transform = StageTransform.fit(screenFrame: screen.frame, visibleFrame: screen.visibleFrame) }
        state.accent = accentColor()
        state.has3DScenes = snapshot.items.contains { $0.kind == .scene3d }
        store.state = state
        guard let screen else { return }
        ensurePanels(on: screen)
        sync3D(snapshot, transform: state.transform, on: screen)
        if needsRaise { raise() }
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

// The names are constants, so giving something a new one means making it again, with everything in it.
extension StageItem {
    func renamed(_ id: String) -> StageItem {
        StageItem(
            id: id, kind: kind, x: x, y: y, width: width, height: height, rotation: rotation, scale: scale, opacity: opacity,
            color: color, fillOpacity: fillOpacity, strokeWidth: strokeWidth, cornerRadius: cornerRadius, dashed: dashed, glow: glow,
            zIndex: zIndex, text: text, subtitle: subtitle, labelSize: labelSize, pill: pill, symbol: symbol, points: points,
            smooth: smooth, closed: closed, from: from, to: to, fromID: fromID, toID: toID, anchorID: anchorID, offset: offset,
            curve: curve, bidirectional: bidirectional, flow: flow, xLabel: xLabel, yLabel: yLabel, showGrid: showGrid,
            axesOrigin: axesOrigin, motion: motion, scene3D: scene3D)
    }
}

extension Stage3DPart {
    func renamed(_ id: String) -> Stage3DPart {
        Stage3DPart(
            id: id, shape: shape, position: position, rotation: rotation, scale: scale, size: size, radius: radius, height: height,
            pipeRadius: pipeRadius, from: from, to: to, color: color, opacity: opacity, metallic: metallic, roughness: roughness,
            glow: glow, texture: texture, spin: spin, orbit: orbit)
    }
}

extension StageAnimation {
    func retargeted(_ target: String) -> StageAnimation {
        StageAnimation(
            target: target, duration: duration, x: x, y: y, dx: dx, dy: dy, width: width, height: height, rotation: rotation,
            scale: scale, opacity: opacity, color: color, text: text, subtitle: subtitle, points: points, motion: motion,
            position3D: position3D, rotation3D: rotation3D, scale3D: scale3D, glow: glow, spin3D: spin3D,
            cameraAngles: cameraAngles, cameraDistance: cameraDistance, autoSpin: autoSpin)
    }
}
