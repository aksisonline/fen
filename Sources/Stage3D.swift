import AppKit
import SceneKit
import SwiftUI
import simd

// MARK: - Procedural textures

/// Surface patterns drawn on this Mac with CoreGraphics, so there are no image files to ship or fetch.
@MainActor enum Stage3DTextures {
    private struct Key: Hashable { let texture: Stage3DTexture; let rgb: UInt32 }
    private typealias RGB = SIMD3<Float>
    private static var cache: [Key: CGImage] = [:]
    private static var studio: CGImage?

    /// A name for the picture a texture and colour make, to tell when a material needs a new one.
    static func key(_ texture: Stage3DTexture, _ color: NSColor) -> String {
        "\(texture.rawValue)/\(pack(rgb(color)))"
    }

    /// The picture for a texture tinted with `color`. Plain and wireframe surfaces have none.
    static func image(_ texture: Stage3DTexture, color: NSColor) -> CGImage? {
        guard texture != .none, texture != .wireframe else { return nil }
        let base = rgb(color)
        let key = Key(texture: texture, rgb: pack(base))
        if let hit = cache[key] { return hit }
        let made: CGImage? = switch texture {
        case .grid: grid(base)
        case .globe: globe(base)
        case .stripes: stripes(base)
        case .checker: checker(base)
        case .none, .wireframe: nil
        }
        if cache.count >= 48 { cache.removeAll() }
        cache[key] = made
        return made
    }

    /// A soft studio sky for physically based materials to reflect; without one, metals turn black.
    static func environment() -> CGImage? {
        if let studio { return studio }
        studio = pixels(width: 128, height: 64) { x, y in
            let u = Float(x) / 127, v = Float(y) / 63
            let sky = v < 0.5 ? mix(RGB(0.92, 0.94, 0.98), RGB(0.46, 0.47, 0.50), v * 2)
                : mix(RGB(0.46, 0.47, 0.50), RGB(0.12, 0.11, 0.11), (v - 0.5) * 2)
            let box = max(0, 1 - hypot((u - 0.3) * 6, (v - 0.22) * 4))
            return sky + RGB(repeating: box * 0.6)
        }
        return studio
    }

    private static func rgb(_ color: NSColor) -> RGB {
        guard let c = color.usingColorSpace(.sRGB) else { return RGB(0.5, 0.5, 0.5) }
        return RGB(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }

    private static func pack(_ c: RGB) -> UInt32 {
        let b = SIMD3<UInt32>(simd_clamp(c, RGB.zero, RGB.one) * 255)
        return b.x << 16 | b.y << 8 | b.z
    }

    private static func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB { a + (b - a) * min(max(t, 0), 1) }

    private static func cg(_ c: RGB, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: alpha)
    }

    private static func draw(width: Int, height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        body(context)
        return context.makeImage()
    }

    /// Fills a bitmap one pixel at a time; row 0 is the top.
    private static func pixels(width: Int, height: Int, _ color: (Int, Int) -> RGB) -> CGImage? {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = simd_clamp(color(x, y), RGB.zero, RGB.one) * 255
                let i = (y * width + x) * 4
                data[i] = UInt8(c.x)
                data[i + 1] = UInt8(c.y)
                data[i + 2] = UInt8(c.z)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func grid(_ base: RGB) -> CGImage? {
        let side = 512, cells = 12
        return draw(width: side, height: side) { context in
            context.setFillColor(cg(base * 0.4))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setStrokeColor(cg(mix(base, .one, 0.45)))
            context.setLineWidth(3)
            // Lines on both edges draw half each, so the pattern wraps without a seam.
            for i in 0...cells {
                let p = CGFloat(i) * CGFloat(side) / CGFloat(cells)
                context.move(to: CGPoint(x: p, y: 0))
                context.addLine(to: CGPoint(x: p, y: CGFloat(side)))
                context.move(to: CGPoint(x: 0, y: p))
                context.addLine(to: CGPoint(x: CGFloat(side), y: p))
            }
            context.strokePath()
        }
    }

    private static func stripes(_ base: RGB) -> CGImage? {
        let side = 512, period = 64
        return pixels(width: side, height: side) { x, y in
            // Distance from the middle of a band, softened over a pixel at each edge.
            let phase = Float((x + y) % period) / Float(period)
            let edge = (abs(phase - 0.5) - 0.25) * Float(period)
            return mix(base * 0.55, mix(base, .one, 0.25), edge + 0.5)
        }
    }

    private static func checker(_ base: RGB) -> CGImage? {
        let side = 512, cell = 64
        return draw(width: side, height: side) { context in
            context.setFillColor(cg(mix(base, .one, 0.16)))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(cg(base * 0.62))
            for row in 0..<side / cell {
                for column in 0..<side / cell where (row + column) % 2 == 1 {
                    context.fill(CGRect(x: column * cell, y: row * cell, width: cell, height: cell))
                }
            }
        }
    }

    /// An equirectangular planet: noise sampled on the sphere itself (so no seam or pinched poles),
    /// with ice caps and a graticule every 30°.
    private static func globe(_ base: RGB) -> CGImage? {
        let width = 1024, height = 512
        let sea = base * 0.68
        let shallows = mix(base, .one, 0.08) * 0.9
        let low = mix(base, RGB(0.36, 0.66, 0.36), 0.7)
        let high = mix(base, RGB(0.76, 0.68, 0.46), 0.7)
        let ice = mix(base, .one, 0.82)
        let lines = mix(base, .one, 0.8)
        return pixels(width: width, height: height) { x, y in
            let longitude = (Float(x) + 0.5) / Float(width) * 2 * .pi
            let latitude = (0.5 - (Float(y) + 0.5) / Float(height)) * .pi
            let p = RGB(cos(latitude) * cos(longitude), sin(latitude), cos(latitude) * sin(longitude))
            var h: Float = 0, gain: Float = 0.55, frequency: Float = 1.8
            for _ in 0..<5 {
                h += gain * noise(p * frequency + RGB(5.2, 1.3, 8.7))
                gain *= 0.5
                frequency *= 2.1
            }
            var c = h > 0.56 ? mix(low, high, (h - 0.6) * 5) : mix(sea, shallows, (h - 0.46) * 9)
            c = mix(c, ice, (abs(latitude) * 180 / .pi - 68 + (h - 0.5) * 24) / 6)
            let toMeridian = abs((Float(x) / Float(width) * 12).rounded() - Float(x) / Float(width) * 12) * Float(width) / 12
            let toParallel = abs((Float(y) / Float(height) * 6).rounded() - Float(y) / Float(height) * 6) * Float(height) / 6
            let equator = abs(Float(y) - Float(height) / 2)
            if equator < 2 { return mix(c, lines, 0.42) }
            if min(toMeridian, toParallel) < 1.2 { return mix(c, lines, 0.24) }
            return c
        }
    }

    /// Smooth value noise in 0...1.
    private static func noise(_ p: RGB) -> Float {
        let cell = p.rounded(.down)
        let f = p - cell
        let t = f * f * (RGB(repeating: 3) - 2 * f)
        let i = SIMD3<Int32>(cell)
        func corner(_ x: Int32, _ y: Int32, _ z: Int32) -> Float {
            var n = UInt32(bitPattern: (i.x &+ x) &* 374_761_393 &+ (i.y &+ y) &* 668_265_263 &+ (i.z &+ z) &* 1_440_662_683)
            n = (n ^ (n >> 13)) &* 1_274_126_177
            return Float((n ^ (n >> 16)) & 0xFFFF) / 65535
        }
        func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let near = lerp(lerp(corner(0, 0, 0), corner(1, 0, 0), t.x), lerp(corner(0, 1, 0), corner(1, 1, 0), t.x), t.y)
        let far = lerp(lerp(corner(0, 0, 1), corner(1, 0, 1), t.x), lerp(corner(0, 1, 1), corner(1, 1, 1), t.x), t.y)
        return lerp(near, far, t.z)
    }
}

// MARK: - View

/// What the 3D view does with the pointer is up to whoever owns its camera.
@MainActor protocol Stage3DViewInput: AnyObject {
    func stage3DGrabbed()
    func stage3DDragged(dx: CGFloat, dy: CGFloat)
    func stage3DZoomed(delta: CGFloat, precise: Bool)
    func stage3DReset()
}

/// A see-through SceneKit view that turns on the first click, without bringing the app forward.
final class Stage3DSceneView: SCNView {
    weak var input: Stage3DViewInput?
    private var lastDrag: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func setUp() {
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        autoenablesDefaultLighting = false
        allowsCameraControl = false
        rendersContinuously = false
        isPlaying = true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            lastDrag = nil
            input?.stage3DReset()
            return
        }
        lastDrag = event.locationInWindow
        NSCursor.closedHand.set()
        window?.invalidateCursorRects(for: self)
        input?.stage3DGrabbed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDrag else { return }
        let now = event.locationInWindow
        lastDrag = now
        input?.stage3DDragged(dx: now.x - last.x, dy: now.y - last.y)
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
        NSCursor.openHand.set()
        window?.invalidateCursorRects(for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        input?.stage3DZoomed(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: lastDrag == nil ? .openHand : .closedHand)
    }
}

/// Passes "a frame was drawn" from SceneKit's render thread to the main actor, one at a time.
private final class Stage3DRenderProxy: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false // guarded by lock
    private let onFrame: @MainActor @Sendable () -> Void

    init(onFrame: @escaping @MainActor @Sendable () -> Void) {
        self.onFrame = onFrame
    }

    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        let busy = lock.withLock {
            defer { pending = true }
            return pending
        }
        guard !busy else { return }
        DispatchQueue.main.async { [self] in
            lock.withLock { pending = false }
            MainActor.assumeIsolated { onFrame() }
        }
    }
}

// MARK: - Part nodes

/// The nodes that make up one part, each doing one job so that their animations never fight:
/// holder (orbit centre and tilt) → pivot (going round) → anchor (place) → spinner (spin) → body (pose).
@MainActor private final class Stage3DPartNodes {
    let holder = SCNNode()
    let pivot = SCNNode()
    let anchor = SCNNode()
    let spinner = SCNNode()
    let body = SCNNode()
    var content = SCNNode()
    var materials: [SCNMaterial] = []
    var textureKeys: [String] = []
    var part: Stage3DPart
    var spin: SIMD3<Float>?
    var orbit: Stage3DOrbit?

    init(part: Stage3DPart) {
        self.part = part
        holder.addChildNode(pivot)
        pivot.addChildNode(anchor)
        anchor.addChildNode(spinner)
        spinner.addChildNode(body)
        anchor.name = part.id
    }
}

// MARK: - Panel controller

/// One floating, see-through panel showing one `scene3d` item, which reports where its parts are on screen.
@MainActor final class Stage3DPanelController: Stage3DViewInput {
    let sceneID: String
    var onProjections: @MainActor ([String: Stage3DAnchorPoint]) -> Void

    private static let pitchLimit: Float = 82
    private static let distanceRange: ClosedRange<Float> = 2.2...22
    private static let fieldOfView: Float = 40

    private var panel: NSPanel?
    private var view: Stage3DSceneView?
    private var proxy: Stage3DRenderProxy?
    private let scene = SCNScene()
    private let cameraPivot = SCNNode()
    private let cameraNode = SCNNode()
    private let contentRoot = SCNNode()
    private var parts: [String: Stage3DPartNodes] = [:]

    private var panelRect: CGRect = .zero
    private var panelFrame: NSRect = .zero
    private var config = Stage3DSceneConfig()
    private var accent: Color = .orange
    private var highlighted: Set<String> = []
    private var calm = false
    private var hasApplied = false

    private(set) var pitch: Float = 20
    private(set) var yaw: Float = -28
    private(set) var distance: Float = 8
    private(set) var userOrbited = false
    private var userZoomed = false
    private var runningSpin: Double = 0
    private var contentRadius: Float = 1

    private var emitted: [String: Stage3DAnchorPoint] = [:]
    private var settleTask: Task<Void, Never>?
    private var frameAnimTask: Task<Void, Never>?
    var onUserDrag: (@MainActor () -> Void)?

    init(sceneID: String, onProjections: @escaping @MainActor ([String: Stage3DAnchorPoint]) -> Void = { _ in }) {
        self.sceneID = sceneID
        self.onProjections = onProjections
        buildScene()

        let view = Stage3DSceneView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), options: nil)
        view.setUp()
        view.input = self
        view.scene = scene
        view.pointOfView = cameraNode
        let proxy = Stage3DRenderProxy { [weak self] in self?.emitProjectionsNow() }
        view.delegate = proxy

        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.contentView = view

        self.view = view
        self.proxy = proxy
        self.panel = panel
    }

    private func buildScene() {
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Stage3DTextures.environment()
        scene.lightingEnvironment.intensity = 0.75

        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(Self.fieldOfView)
        camera.projectionDirection = .vertical
        camera.zNear = 0.05
        camera.zFar = 500
        cameraNode.camera = camera
        cameraPivot.addChildNode(cameraNode)

        // The three lamps travel with the camera, so whatever side is turned to stays readable.
        func lamp(_ color: NSColor, _ intensity: CGFloat, pitch: Float, yaw: Float) {
            let light = SCNLight()
            light.type = .directional
            light.color = color
            light.intensity = intensity
            let node = SCNNode()
            node.light = light
            node.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
            cameraPivot.addChildNode(node)
        }
        lamp(NSColor(srgbRed: 1, green: 0.94, blue: 0.85, alpha: 1), 780, pitch: -0.7, yaw: -0.65)
        lamp(NSColor(srgbRed: 0.72, green: 0.82, blue: 1, alpha: 1), 320, pitch: -0.1, yaw: 0.95)
        lamp(NSColor(srgbRed: 0.9, green: 0.94, blue: 1, alpha: 1), 540, pitch: -0.55, yaw: .pi - 0.6)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.color = NSColor(white: 1, alpha: 1)
        ambient.intensity = 160
        let ambientNode = SCNNode()
        ambientNode.light = ambient

        contentRoot.name = sceneID
        scene.rootNode.addChildNode(ambientNode)
        scene.rootNode.addChildNode(cameraPivot)
        scene.rootNode.addChildNode(contentRoot)
    }

    // MARK: Applying a step

    func apply(item: StageItem, panelRect: CGRect, on screenFrame: CGRect, transform: StageTransform, accent: Color,
               highlightedPartIDs: Set<String>, duration: Double, calm: Bool) {
        guard let panel else { return }
        let roundedRect = CGRect(
            x: panelRect.origin.x.rounded(),
            y: panelRect.origin.y.rounded(),
            width: max(1, panelRect.size.width.rounded()),
            height: max(1, panelRect.size.height.rounded())
        )
        let target = transform.appKitRect(forScreenLocal: roundedRect, on: screenFrame)
        guard [target.minX, target.minY, target.width, target.height].allSatisfy(\.isFinite),
              target.width >= 1, target.height >= 1 else { return }
        let time = calm || !duration.isFinite ? 0 : min(max(duration, 0), 10)
        let first = !hasApplied
        frameAnimTask?.cancel()
        frameAnimTask = nil
        if !first && roundedRect != self.panelRect && time > 0 {
            let startRect = self.panelRect
            let endRect = roundedRect
            let startDate = Date.now
            frameAnimTask = Task { @MainActor [weak self] in
                while !Task.isCancelled, let self, let panel = self.panel {
                    let raw = min(1.0, max(0.0, Date.now.timeIntervalSince(startDate) / time))
                    let e = CGFloat(raw < 0.5 ? 4 * raw * raw * raw : 1 - pow(-2 * raw + 2, 3) / 2)
                    let cur = CGRect(
                        x: (startRect.minX + (endRect.minX - startRect.minX) * e).rounded(),
                        y: (startRect.minY + (endRect.minY - startRect.minY) * e).rounded(),
                        width: max(1, (startRect.width + (endRect.width - startRect.width) * e).rounded()),
                        height: max(1, (startRect.height + (endRect.height - startRect.height) * e).rounded())
                    )
                    let appKit = transform.appKitRect(forScreenLocal: cur, on: screenFrame)
                    if appKit != self.panelFrame {
                        panel.setFrame(appKit, display: true)
                        self.panelFrame = appKit
                    }
                    self.panelRect = cur
                    self.emitProjectionsNow()
                    if raw >= 1.0 { break }
                    try? await Task.sleep(for: .milliseconds(16))
                }
                self?.frameAnimTask = nil
            }
        } else {
            if target != panelFrame {
                panel.setFrame(target, display: true)
                panelFrame = target
            }
            self.panelRect = roundedRect
        }
        let alpha = item.opacity.isFinite ? min(max(item.opacity, 0), 1) : 1
        panel.alphaValue = CGFloat(alpha)
        panel.ignoresMouseEvents = alpha < 0.05

        let previous = config
        config = item.scene3D ?? Stage3DSceneConfig()
        self.accent = accent
        self.calm = calm
        highlighted = highlightedPartIDs
        hasApplied = true

        let cameraChanged = !first && (config.cameraAngles != previous.cameraAngles || config.cameraDistance != previous.cameraDistance)
        if cameraChanged {
            userOrbited = false
            userZoomed = false
        } else if config.autoSpin != previous.autoSpin {
            userOrbited = false
        }

        var order: [String] = []
        var wanted: [String: Stage3DPart] = [:]
        for part in config.parts {
            if wanted[part.id] == nil { order.append(part.id) }
            wanted[part.id] = Self.sanitized(part)
        }

        for (id, nodes) in parts where wanted[id] == nil {
            parts[id] = nil
            if time > 0 {
                nodes.holder.runAction(.sequence([.fadeOut(duration: time), .removeFromParentNode()]))
            } else {
                nodes.holder.removeFromParentNode()
            }
        }

        // New parts are put together without animation, then fade and grow in.
        var existing: [String] = []
        transaction(0) {
            for id in order {
                guard let part = wanted[id] else { continue }
                if parts[id] != nil {
                    existing.append(id)
                    continue
                }
                let nodes = Stage3DPartNodes(part: part)
                parts[id] = nodes
                update(nodes, to: part, isNew: true, time: 0)
                contentRoot.addChildNode(nodes.holder)
                if time > 0 {
                    nodes.spinner.opacity = 0
                    nodes.spinner.simdScale = SIMD3(repeating: 0.6)
                    let enter = SCNAction.group([.fadeIn(duration: time), .scale(to: 1, duration: time)])
                    enter.timingMode = .easeInEaseOut
                    nodes.spinner.runAction(enter, forKey: "enter")
                }
            }
        }

        contentRadius = Self.radius(of: order.compactMap { wanted[$0] })
        transaction(time) {
            for id in existing {
                guard let nodes = parts[id], let part = wanted[id] else { continue }
                update(nodes, to: part, isNew: false, time: time)
            }
        }

        if first {
            aimAtConfig(time: 0)
        } else if cameraChanged {
            aimAtConfig(time: time)
        } else if config.cameraDistance == nil, !userZoomed, abs(fittedDistance() - distance) > 0.05 {
            distance = fittedDistance()
            transaction(time) { placeCamera() }
        }
        updateAutoSpin(reset: cameraChanged, time: time)

        panel.orderFrontRegardless()
        SCNTransaction.flush()
        emitProjectionsNow()
        settle(after: time)
    }

    private func transaction(_ duration: Double, _ body: () -> Void) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = duration
        SCNTransaction.disableActions = duration <= 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        body()
        SCNTransaction.commit()
    }

    /// One more look once an animation is over, in case its last frame wasn't reported.
    private func settle(after time: Double) {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time + 0.12))
            guard !Task.isCancelled else { return }
            self?.emitProjectionsNow()
        }
    }

    // MARK: Parts

    private func update(_ nodes: Stage3DPartNodes, to part: Stage3DPart, isNew: Bool, time: Double) {
        let old = nodes.part
        nodes.part = part
        if isNew || old.shape != part.shape || (old.texture == .wireframe) != (part.texture == .wireframe) {
            transaction(0) {
                buildContent(nodes)
                shape(nodes)
            }
        } else {
            shape(nodes)
        }
        paint(nodes)

        let rotation = Self.float(part.rotation) * (.pi / 180)
        nodes.body.simdEulerAngles = rotation
        nodes.body.simdScale = Self.float(part.scale)
        let dimmed = !highlighted.isEmpty && !highlighted.contains(part.id)
        nodes.body.opacity = CGFloat(part.opacity * (dimmed ? 0.35 : 1))

        place(nodes, isNew: isNew)
        spin(nodes, time: time)
    }

    /// Where the part sits, and going round if it orbits.
    private func place(_ nodes: Stage3DPartNodes, isNew: Bool) {
        let part = nodes.part
        var middle = SIMD3<Float>.zero
        if part.shape == .arrow3d {
            let ends = Self.ends(part)
            middle = (ends.from + ends.to) / 2
        }
        guard let orbit = part.orbit else {
            if nodes.orbit != nil {
                transaction(0) {
                    nodes.pivot.removeAction(forKey: "orbit")
                    nodes.pivot.simdEulerAngles = .zero
                }
                nodes.orbit = nil
            }
            nodes.holder.simdPosition = .zero
            nodes.holder.simdEulerAngles = .zero
            nodes.anchor.simdPosition = Self.float(part.position) + middle
            return
        }
        nodes.holder.simdPosition = Self.float(orbit.center)
        nodes.holder.simdEulerAngles = SIMD3(Float(orbit.tilt) * .pi / 180, 0, 0)
        nodes.anchor.simdPosition = SIMD3(Float(orbit.radius), 0, 0)

        let moving = !calm && abs(orbit.speed) > 0.01
        let wasMoving = nodes.pivot.action(forKey: "orbit") != nil
        if moving, wasMoving, nodes.orbit?.speed == orbit.speed {
            nodes.orbit = orbit
            return
        }
        transaction(0) {
            nodes.pivot.removeAction(forKey: "orbit")
            // A part's position, seen from the centre, says where on the circle it starts.
            if isNew || nodes.orbit == nil || calm {
                let dx = part.position.x - orbit.center.x, dz = part.position.z - orbit.center.z
                let phase = part.position == .zero || (dx == 0 && dz == 0) ? 0 : atan2(-dz, dx)
                nodes.pivot.simdEulerAngles = SIMD3(0, Float(phase), 0)
            }
        }
        if moving {
            nodes.pivot.runAction(Self.turning(SIMD3(0, orbit.speed, 0)), forKey: "orbit")
        }
        nodes.orbit = orbit
    }

    private func spin(_ nodes: Stage3DPartNodes, time: Double) {
        var wanted: SIMD3<Float>?
        if !calm, let spin = nodes.part.spin, spin != .zero { wanted = Self.float(spin) }
        guard wanted != nodes.spin else { return }
        nodes.spin = wanted
        nodes.spinner.removeAction(forKey: "spin")
        if let wanted {
            nodes.spinner.runAction(Self.turning(SIMD3<Double>(wanted)), forKey: "spin")
        } else if nodes.part.spin == nil || nodes.part.spin == .zero {
            // Spin taken away: ease back to the part's own pose.
            if time > 0 {
                nodes.spinner.runAction(.rotateTo(x: 0, y: 0, z: 0, duration: time, usesShortestUnitArc: true), forKey: "spin")
            } else {
                nodes.spinner.simdEulerAngles = .zero
            }
        }
    }

    /// Turns for ever at `speed` degrees a second about each axis, in steps small enough never to alias.
    private static func turning(_ speed: SIMD3<Double>) -> SCNAction {
        let fastest = max(abs(speed.x), abs(speed.y), abs(speed.z))
        let step = fastest > 90 ? 90 / fastest : 1
        let turn = speed * step * .pi / 180
        return .repeatForever(.rotateBy(x: CGFloat(turn.x), y: CGFloat(turn.y), z: CGFloat(turn.z), duration: step))
    }

    // MARK: Geometry and materials

    /// Makes empty geometry of the right kind; `shape` gives it its measurements.
    private func buildContent(_ nodes: Stage3DPartNodes) {
        nodes.content.removeFromParentNode()
        let content = SCNNode()
        let wire = nodes.part.texture == .wireframe
        var materials: [SCNMaterial] = []

        func material() -> SCNMaterial {
            let m = SCNMaterial()
            materials.append(m)
            return m
        }
        func solid(_ geometry: SCNGeometry) {
            geometry.materials = [material()]
            content.addChildNode(SCNNode(geometry: geometry))
        }
        func arrow() {
            let shaft = SCNCylinder(radius: 0.05, height: 1), head = SCNCone(topRadius: 0, bottomRadius: 0.12, height: 0.3)
            shaft.radialSegmentCount = wire ? 10 : 32
            head.radialSegmentCount = wire ? 10 : 32
            let m = material()
            shaft.materials = [m]
            head.materials = [m]
            let node = SCNNode()
            node.addChildNode(SCNNode(geometry: shaft))
            node.addChildNode(SCNNode(geometry: head))
            content.addChildNode(node)
        }

        switch nodes.part.shape {
        case .sphere:
            let g = SCNSphere(radius: 1)
            g.segmentCount = wire ? 24 : 72
            solid(g)
        case .box:
            let g = SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)
            if wire { (g.widthSegmentCount, g.heightSegmentCount, g.lengthSegmentCount) = (3, 3, 3) }
            g.chamferSegmentCount = wire ? 1 : 5
            solid(g)
        case .cylinder:
            let g = SCNCylinder(radius: 1, height: 1)
            g.radialSegmentCount = wire ? 20 : 64
            solid(g)
        case .cone:
            let g = SCNCone(topRadius: 0, bottomRadius: 1, height: 1)
            g.radialSegmentCount = wire ? 20 : 64
            solid(g)
        case .torus, .ring:
            let g = SCNTorus(ringRadius: 1, pipeRadius: 0.1)
            g.ringSegmentCount = wire ? 32 : 96
            g.pipeSegmentCount = wire ? 8 : 32
            solid(g)
        case .capsule:
            let g = SCNCapsule(capRadius: 0.5, height: 2)
            g.radialSegmentCount = wire ? 16 : 56
            g.capSegmentCount = wire ? 6 : 24
            solid(g)
        case .pyramid:
            let g = SCNPyramid(width: 1, height: 1, length: 1)
            if wire { (g.widthSegmentCount, g.heightSegmentCount, g.lengthSegmentCount) = (3, 3, 3) }
            solid(g)
        case .plane:
            let g = SCNPlane(width: 1, height: 1)
            if wire { (g.widthSegmentCount, g.heightSegmentCount) = (8, 8) }
            solid(g)
        case .arrow3d:
            arrow()
        case .axes3d:
            arrow(); arrow(); arrow()
        }

        nodes.content = content
        nodes.materials = materials
        nodes.textureKeys = Array(repeating: "", count: materials.count)
        nodes.body.addChildNode(content)
    }

    private func shape(_ nodes: Stage3DPartNodes) {
        let part = nodes.part
        let r = CGFloat(part.radius), h = CGFloat(part.height), pipe = CGFloat(part.pipeRadius)
        let size = part.size
        let node = nodes.content.childNodes.first
        switch part.shape {
        case .sphere:
            (node?.geometry as? SCNSphere)?.radius = r
        case .box:
            guard let g = node?.geometry as? SCNBox else { return }
            g.width = CGFloat(size.x)
            g.height = CGFloat(size.y)
            g.length = CGFloat(size.z)
            g.chamferRadius = part.texture == .wireframe ? 0 : CGFloat(min(size.x, size.y, size.z)) * 0.06
        case .cylinder:
            guard let g = node?.geometry as? SCNCylinder else { return }
            g.radius = r
            g.height = h
        case .cone:
            guard let g = node?.geometry as? SCNCone else { return }
            g.bottomRadius = r
            g.height = h
        case .torus:
            guard let g = node?.geometry as? SCNTorus else { return }
            g.ringRadius = r
            g.pipeRadius = pipe
        case .ring:
            guard let g = node?.geometry as? SCNTorus else { return }
            g.ringRadius = r
            g.pipeRadius = max(0.02, min(pipe, r * 0.14))
        case .capsule:
            guard let g = node?.geometry as? SCNCapsule else { return }
            g.capRadius = r
            g.height = max(h, r * 2)
        case .pyramid:
            guard let g = node?.geometry as? SCNPyramid else { return }
            g.width = CGFloat(size.x)
            g.height = CGFloat(size.y)
            g.length = CGFloat(size.z)
            node?.simdPosition = SIMD3(0, -Float(size.y) / 2, 0) // its origin is at the base
        case .plane:
            guard let g = node?.geometry as? SCNPlane else { return }
            g.width = CGFloat(size.x)
            g.height = CGFloat(size.y)
        case .arrow3d:
            guard let node else { return }
            let ends = Self.ends(part)
            let middle = (ends.from + ends.to) / 2
            shapeArrow(node, from: ends.from - middle, to: ends.to - middle, thickness: Float(part.pipeRadius) * 0.45)
        case .axes3d:
            let lengths = Self.axisLengths(part)
            for (i, arrow) in nodes.content.childNodes.enumerated() where i < 3 {
                var tip = SIMD3<Float>.zero
                tip[i] = lengths[i]
                shapeArrow(arrow, from: .zero, to: tip, thickness: Float(part.pipeRadius) * 0.25)
            }
        }
    }

    /// Lays a shaft and head along `from`→`to`. An arrow with no length is hidden rather than given a direction.
    private func shapeArrow(_ node: SCNNode, from: SIMD3<Float>, to: SIMD3<Float>, thickness: Float) {
        let along = to - from
        let length = simd_length(along)
        node.isHidden = !(length > 0.001)
        guard length > 0.001, node.childNodes.count == 2,
              let shaft = node.childNodes[0].geometry as? SCNCylinder,
              let head = node.childNodes[1].geometry as? SCNCone else { return }
        let radius = max(0.012, min(thickness, length * 0.06))
        let headLength = min(length * 0.35, radius * 6)
        let shaftLength = length - headLength
        shaft.radius = CGFloat(radius)
        shaft.height = CGFloat(shaftLength)
        head.bottomRadius = CGFloat(radius * 2.6)
        head.height = CGFloat(headLength)
        node.childNodes[0].simdPosition = SIMD3(0, -headLength / 2, 0)
        node.childNodes[1].simdPosition = SIMD3(0, shaftLength / 2, 0)
        node.simdPosition = (from + to) / 2
        let direction = along / length
        node.simdOrientation = direction.y < -0.9999
            ? simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0))
            : simd_quatf(from: SIMD3(0, 1, 0), to: direction)
    }

    private func paint(_ nodes: Stage3DPartNodes) {
        let part = nodes.part
        let lit = !highlighted.isEmpty && highlighted.contains(part.id)
        let glow = (part.glow ? 0.55 : 0) + (lit ? 0.22 : 0)
        let wire = part.texture == .wireframe
        for (i, m) in nodes.materials.enumerated() {
            let axis: [StageColor] = [.red, .green, .blue]
            let color = (part.shape == .axes3d && i < 3 ? axis[i] : part.color).nsColor(accent: accent)
            let texture = part.shape == .axes3d && !wire ? .none : part.texture
            // Wires are drawn unlit, so they stay crisp from every side.
            m.lightingModel = wire ? .constant : .physicallyBased
            m.fillMode = wire ? .lines : .fill
            m.isDoubleSided = wire || part.shape == .plane

            let key = Stage3DTextures.key(texture, color)
            if nodes.textureKeys[i] != key {
                nodes.textureKeys[i] = key
                let contents: Any = Stage3DTextures.image(texture, color: color) ?? color
                for property in [m.diffuse, m.emission] {
                    property.contents = contents
                    property.wrapS = .repeat
                    property.wrapT = .repeat
                    property.mipFilter = .linear
                    property.maxAnisotropy = 8
                }
            }
            m.emission.intensity = wire ? 0 : CGFloat(glow)
            m.metalness.contents = NSNumber(value: part.metallic)
            m.roughness.contents = NSNumber(value: part.roughness)
        }
    }

    // MARK: Measurements

    private static func sanitized(_ part: Stage3DPart) -> Stage3DPart {
        func number(_ v: Double, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : fallback
        }
        func vector(_ v: StageVec3, _ fallback: Double, _ range: ClosedRange<Double>) -> StageVec3 {
            StageVec3(x: number(v.x, fallback, range), y: number(v.y, fallback, range), z: number(v.z, fallback, range))
        }
        let far = -100.0...100.0, turn = -36000.0...36000.0
        var p = part
        p.position = vector(p.position, 0, far)
        p.rotation = vector(p.rotation, 0, turn)
        p.scale = vector(p.scale, 1, -50...50)
        p.size = vector(p.size, 1, 0.01...50)
        p.radius = number(p.radius, 0.6, 0.01...50)
        p.height = number(p.height, 1.2, 0.01...50)
        p.pipeRadius = number(p.pipeRadius, 0.14, 0.005...10)
        p.from = p.from.map { vector($0, 0, far) }
        p.to = p.to.map { vector($0, 0, far) }
        p.opacity = number(p.opacity, 1, 0...1)
        p.metallic = number(p.metallic, 0.15, 0...1)
        p.roughness = number(p.roughness, 0.35, 0.04...1)
        p.spin = p.spin.map { vector($0, 0, -720...720) }
        p.orbit = p.orbit.map {
            Stage3DOrbit(center: vector($0.center, 0, far), radius: number($0.radius, 2, 0...100),
                         speed: number($0.speed, 36, -720...720), tilt: number($0.tilt, 0, turn))
        }
        return p
    }

    private static func float(_ v: StageVec3) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }

    /// An arrow's ends, relative to the part's position.
    private static func ends(_ part: Stage3DPart) -> (from: SIMD3<Float>, to: SIMD3<Float>) {
        let from = part.from.map(float) ?? .zero
        return (from, part.to.map(float) ?? from + SIMD3(0, Float(part.height), 0))
    }

    private static func axisLengths(_ part: Stage3DPart) -> SIMD3<Float> {
        part.size == .one ? SIMD3(repeating: Float(part.height) * 1.5) : float(part.size)
    }

    /// Roughly how far a part reaches from its own middle.
    private static func reach(_ part: Stage3DPart) -> Float {
        let r = Float(part.radius), h = Float(part.height), size = float(part.size)
        let base: Float = switch part.shape {
        case .sphere: r
        case .box, .pyramid: size.max() * 0.62
        case .cylinder, .cone: max(r, h / 2) * 1.1
        case .torus: r + Float(part.pipeRadius)
        case .ring: r + max(0.02, min(Float(part.pipeRadius), r * 0.14))
        case .capsule: max(r, h / 2)
        case .plane: max(size.x, size.y) * 0.6
        case .arrow3d: simd_length(ends(part).to - ends(part).from) / 2
        case .axes3d: axisLengths(part).max()
        }
        return base * simd_reduce_max(simd_abs(float(part.scale)))
    }

    /// The sphere about the origin that holds every part, wherever its orbit takes it.
    private static func radius(of parts: [Stage3DPart]) -> Float {
        parts.reduce(0.8) { widest, part in
            var out: Float
            if let orbit = part.orbit {
                out = simd_length(float(orbit.center)) + Float(orbit.radius)
            } else if part.shape == .arrow3d {
                out = simd_length(float(part.position) + (ends(part).from + ends(part).to) / 2)
            } else {
                out = simd_length(float(part.position))
            }
            out += reach(part)
            return max(widest, out)
        }
    }

    // MARK: Camera

    private func fittedDistance() -> Float {
        let aspect = panelFrame.height > 0 ? Float(panelFrame.width / panelFrame.height) : 1
        let half = Self.fieldOfView / 2 * .pi / 180
        let narrowest = min(half, atan(tan(half) * max(aspect, 0.1)))
        return clampedDistance(contentRadius / sin(narrowest) * 1.04)
    }

    private func clampedDistance(_ d: Float) -> Float {
        d.isNaN ? 8 : min(max(d, Self.distanceRange.lowerBound), Self.distanceRange.upperBound)
    }

    private func aimAtConfig(time: Double) {
        let angles = config.cameraAngles
        let p = angles.first.flatMap { $0.isFinite ? Float($0) : nil } ?? 20
        let y = angles.count > 1 && angles[1].isFinite ? Float(angles[1].truncatingRemainder(dividingBy: 360)) : 0
        pitch = min(max(p, -Self.pitchLimit), Self.pitchLimit)
        yaw = y
        distance = config.cameraDistance.map { clampedDistance(Float($0)) } ?? fittedDistance()
        transaction(time) { placeCamera() }
    }

    private func placeCamera() {
        cameraPivot.simdOrientation = simd_quatf(angle: yaw * .pi / 180, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: -pitch * .pi / 180, axis: SIMD3(1, 0, 0))
        cameraNode.simdPosition = SIMD3(0, 0, distance)
    }

    /// Keeps the whole scene turning, unless someone has taken hold of it or motion is turned down.
    /// `reset` first brings it back to face the way the camera angles were written for.
    private func updateAutoSpin(reset: Bool, time: Double) {
        let asked = config.autoSpin ?? 0
        let speed = calm || userOrbited || !asked.isFinite || abs(asked) < 0.01 ? 0 : min(max(asked, -720), 720)
        guard reset || speed != runningSpin else { return }
        runningSpin = speed
        contentRoot.removeAction(forKey: "autoSpin")
        var actions: [SCNAction] = []
        if reset {
            if time > 0 {
                let back = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: time, usesShortestUnitArc: true)
                back.timingMode = .easeInEaseOut
                actions.append(back)
            } else {
                transaction(0) { contentRoot.simdEulerAngles = .zero }
            }
        }
        if speed != 0 { actions.append(Self.turning(SIMD3(0, speed, 0))) }
        if !actions.isEmpty {
            contentRoot.runAction(actions.count == 1 ? actions[0] : .sequence(actions), forKey: "autoSpin")
        }
    }

    // MARK: Pointer

    func stage3DGrabbed() {
        userOrbited = true
        runningSpin = 0
        contentRoot.removeAction(forKey: "autoSpin")
        emitProjectionsNow()
    }

    func stage3DDragged(dx: CGFloat, dy: CGFloat) {
        guard dx.isFinite, dy.isFinite else { return }
        onUserDrag?()
        yaw = (yaw - Float(dx) * 0.45).truncatingRemainder(dividingBy: 360)
        pitch = min(max(pitch - Float(dy) * 0.4, -Self.pitchLimit), Self.pitchLimit)
        transaction(0) { placeCamera() }
        SCNTransaction.flush()
        emitProjectionsNow()
    }

    func stage3DZoomed(delta: CGFloat, precise: Bool) {
        guard delta.isFinite, delta != 0 else { return }
        userZoomed = true
        distance = clampedDistance(distance * exp(-Float(delta) * (precise ? 0.005 : 0.08)))
        transaction(calm || precise ? 0 : 0.15) { placeCamera() }
        SCNTransaction.flush()
        emitProjectionsNow()
        settle(after: 0.15)
    }

    func stage3DReset() {
        userOrbited = false
        userZoomed = false
        let time = calm ? 0 : 0.45
        aimAtConfig(time: time)
        updateAutoSpin(reset: true, time: time)
        SCNTransaction.flush()
        emitProjectionsNow()
        settle(after: time)
    }

    // MARK: Projection

    /// Works out where the scene and each part are on screen (screen-local, top-left origin),
    /// and passes that on if anything has moved noticeably.
    func emitProjectionsNow() {
        guard let view, hasApplied, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let right = cameraNode.presentation.simdWorldRight
        var found: [String: Stage3DAnchorPoint] = [:]

        func screen(_ world: SIMD3<Float>) -> CGPoint? {
            guard world.x.isFinite, world.y.isFinite, world.z.isFinite else { return nil }
            let p = view.projectPoint(SCNVector3(world))
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite, p.z >= 0, p.z <= 1 else { return nil }
            // The view counts up from its bottom-left; the screen here counts down from the top-left.
            return CGPoint(x: panelRect.minX + p.x, y: panelRect.minY + (panelRect.height - p.y))
        }
        func add(_ key: String, at world: SIMD3<Float>, reach: Float) {
            guard let point = screen(world) else { return }
            let edge = screen(world + right * reach)
            let radius = edge.map { hypot($0.x - point.x, $0.y - point.y) } ?? 0
            found[key] = Stage3DAnchorPoint(point: point, radius: radius.isFinite ? radius : 0)
        }

        add(sceneID, at: contentRoot.presentation.simdWorldPosition, reach: contentRadius)
        for (id, nodes) in parts {
            add("\(sceneID).\(id)", at: nodes.anchor.presentation.simdWorldPosition, reach: Self.reach(nodes.part))
        }

        let moved = found.count != emitted.count || found.contains { key, now in
            guard let was = emitted[key] else { return true }
            return abs(now.point.x - was.point.x) > 0.4 || abs(now.point.y - was.point.y) > 0.4 || abs(now.radius - was.radius) > 0.4
        }
        guard moved else { return }
        emitted = found
        onProjections(found)
    }

    // MARK: Teardown

    /// Stops everything and lets go of the window, view and scene. The controller is spent afterwards.
    func teardown() {
        frameAnimTask?.cancel()
        frameAnimTask = nil
        settleTask?.cancel()
        settleTask = nil
        onUserDrag = nil
        onProjections = { _ in }
        view?.delegate = nil
        view?.input = nil
        view?.isPlaying = false
        scene.rootNode.enumerateHierarchy { node, _ in node.removeAllActions() }
        view?.pointOfView = nil
        view?.scene = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        contentRoot.childNodes.forEach { $0.removeFromParentNode() }
        scene.lightingEnvironment.contents = nil
        parts.removeAll()
        emitted.removeAll()
        proxy = nil
        view = nil
        panel = nil
    }
}
