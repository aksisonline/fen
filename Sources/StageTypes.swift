import AppKit
import Foundation
import Observation
import SwiftUI

enum StageColor: String, CaseIterable, Equatable, Hashable, Sendable {
    case accent, blue, green, orange, red, purple, yellow, teal, pink, cyan, white, gray

    func color(accent: Color) -> Color {
        switch self {
        case .accent: accent
        case .blue: Color(0x4C93F0)
        case .green: Color(0x3FB871)
        case .orange: Color(0xF08C3E)
        case .red: Color(0xF0574A)
        case .purple: Color(0x9D72FF)
        case .yellow: Color(0xF2C230)
        case .teal: Color(0x2EC4B6)
        case .pink: Color(0xF472B6)
        case .cyan: Color(0x38BDF8)
        case .white: Color(0xF8FAFC)
        case .gray: Color(0x94A3B8)
        }
    }

    func nsColor(accent: Color) -> NSColor {
        NSColor(color(accent: accent))
    }
}

struct StageVec3: Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    var z: Double

    static let zero = StageVec3(x: 0, y: 0, z: 0)
    static let one = StageVec3(x: 1, y: 1, z: 1)
}

enum Stage3DShape: String, CaseIterable, Equatable, Hashable, Sendable {
    case sphere, box, cylinder, cone, torus, capsule, pyramid, plane, arrow3d, ring, axes3d
}

enum Stage3DTexture: String, CaseIterable, Equatable, Hashable, Sendable {
    case none, grid, globe, stripes, checker, wireframe
}

struct Stage3DOrbit: Equatable, Hashable, Sendable {
    var center: StageVec3 = .zero
    var radius: Double = 2.0
    var speed: Double = 36
    var tilt: Double = 0
}

struct Stage3DPart: Identifiable, Equatable, Sendable {
    let id: String
    var shape: Stage3DShape = .sphere
    var position: StageVec3 = .zero
    var rotation: StageVec3 = .zero
    var scale: StageVec3 = .one
    var size: StageVec3 = StageVec3(x: 1, y: 1, z: 1)
    var radius: Double = 0.6
    var height: Double = 1.2
    var pipeRadius: Double = 0.14
    var from: StageVec3? = nil
    var to: StageVec3? = nil
    var color: StageColor = .accent
    var opacity: Double = 1.0
    var metallic: Double = 0.15
    var roughness: Double = 0.35
    var glow: Bool = false
    var texture: Stage3DTexture = .none
    var spin: StageVec3? = nil
    var orbit: Stage3DOrbit? = nil
}

struct Stage3DSceneConfig: Equatable, Sendable {
    var cameraAngles: [Double] = [20, -28]
    var cameraDistance: Double? = nil
    var autoSpin: Double? = 14
    var parts: [Stage3DPart] = []
}

enum StageMotion: Equatable, Sendable {
    case none
    case spin(speed: Double)
    case orbit(center: CGPoint?, aroundID: String?, radius: Double, speed: Double, phase: Double)
    case pulse(amount: Double, speed: Double)
    case bob(amplitude: Double, speed: Double)
    case along(pathID: String, speed: Double, loop: Bool)
}

enum StageItemKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case circle, rect, polygon, path, axes, arrow, label, symbol, scene3d
}

enum StageLabelSize: String, CaseIterable, Equatable, Hashable, Sendable {
    case small, medium, large, title
}

enum StageAxesOrigin: String, CaseIterable, Equatable, Hashable, Sendable {
    case bottomLeft = "bottom_left"
    case center
}

struct StageItem: Identifiable, Equatable, Sendable {
    let id: String
    var kind: StageItemKind
    var x: Double = 500
    var y: Double = 310
    var width: Double = 120
    var height: Double = 80
    var rotation: Double = 0
    var scale: Double = 1
    var opacity: Double = 1
    var color: StageColor? = nil
    var fillOpacity: Double? = nil
    var strokeWidth: Double? = nil
    var cornerRadius: Double? = nil
    var dashed: Bool = false
    var glow: Bool = false
    var zIndex: Double = 0
    var text: String? = nil
    var subtitle: String? = nil
    var labelSize: StageLabelSize = .medium
    var pill: Bool = true
    var symbol: String? = nil
    var points: [CGPoint] = []
    var smooth: Bool = true
    var closed: Bool = false
    var from: CGPoint? = nil
    var to: CGPoint? = nil
    var fromID: String? = nil
    var toID: String? = nil
    var anchorID: String? = nil
    var offset: CGPoint = .zero
    var curve: Double = 0
    var bidirectional: Bool = false
    var flow: Bool = false
    var xLabel: String? = nil
    var yLabel: String? = nil
    var showGrid: Bool = true
    var axesOrigin: StageAxesOrigin = .bottomLeft
    var motion: StageMotion = .none
    var scene3D: Stage3DSceneConfig? = nil
}

struct Stage3DPartAddition: Equatable, Sendable {
    let sceneID: String
    let part: Stage3DPart
}

struct StageAnimation: Equatable, Sendable {
    let target: String
    var duration: Double = 0.75
    var x: Double? = nil
    var y: Double? = nil
    var dx: Double? = nil
    var dy: Double? = nil
    var width: Double? = nil
    var height: Double? = nil
    var rotation: Double? = nil
    var scale: Double? = nil
    var opacity: Double? = nil
    var color: StageColor? = nil
    var text: String? = nil
    var subtitle: String? = nil
    var points: [CGPoint]? = nil
    var motion: StageMotion? = nil
    var position3D: StageVec3? = nil
    var rotation3D: StageVec3? = nil
    var scale3D: StageVec3? = nil
    var glow: Bool? = nil
    var spin3D: StageVec3? = nil
    var cameraAngles: [Double]? = nil
    var cameraDistance: Double? = nil
    var autoSpin: Double? = nil
}

struct StageStep: Equatable, Sendable {
    var title: String? = nil
    var say: String = ""
    var add: [StageItem] = []
    var addParts: [Stage3DPartAddition] = []
    var animate: [StageAnimation] = []
    var remove: [String] = []
    var highlight: [String] = []
}

struct StageDeck: Equatable, Sendable {
    var title: String
    var dimBackdrop: Bool = true
    var steps: [StageStep]
}

enum StageCommand: Equatable, Sendable {
    case open(StageDeck)
    case append(title: String?, steps: [StageStep])
    case clear
    case close
}

struct StageSnapshot: Equatable, Sendable {
    var items: [StageItem]
    var newItemIDs: Set<String>
    var animatedItemIDs: Set<String>
    var highlightedItemIDs: Set<String>
    var highlighted3DParts: [String: Set<String>]
    var new3DPartIDs: [String: Set<String>]
    var animationDuration: Double

    static let empty = StageSnapshot(
        items: [],
        newItemIDs: [],
        animatedItemIDs: [],
        highlightedItemIDs: [],
        highlighted3DParts: [:],
        new3DPartIDs: [:],
        animationDuration: 0.75
    )
}

struct StageTransform: Equatable, Sendable {
    static let logicalSize = CGSize(width: 1000, height: 620)

    var screenSize: CGSize
    var stageOrigin: CGPoint
    var scale: CGFloat

    func toScreen(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: stageOrigin.x + pt.x * scale, y: stageOrigin.y + pt.y * scale)
    }

    func toScreenSize(_ sz: CGSize) -> CGSize {
        CGSize(width: sz.width * scale, height: sz.height * scale)
    }

    func toScreenRect(center: CGPoint, size: CGSize) -> CGRect {
        let s = toScreenSize(size)
        let c = toScreen(center)
        return CGRect(x: c.x - s.width * 0.5, y: c.y - s.height * 0.5, width: s.width, height: s.height)
    }

    /// Converts a screen-local top-left rectangle into global AppKit bottom-left coordinates on `screenFrame`.
    func appKitRect(forScreenLocal rect: CGRect, on screenFrame: CGRect) -> NSRect {
        NSRect(
            x: screenFrame.minX + rect.minX,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    static func fit(screenFrame: CGRect, visibleFrame: CGRect, controlInsetBottom: CGFloat = 112) -> StageTransform {
        guard screenFrame.width.isFinite, screenFrame.height.isFinite,
              screenFrame.width > 0, screenFrame.height > 0,
              visibleFrame.width.isFinite, visibleFrame.height.isFinite,
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            return .identity
        }
        let localVisLeft = max(0, visibleFrame.minX - screenFrame.minX)
        let localVisTop = max(0, screenFrame.maxY - visibleFrame.maxY)
        let localVisWidth = min(screenFrame.width - localVisLeft, visibleFrame.width)
        let localVisHeight = min(screenFrame.height - localVisTop, visibleFrame.height)

        let padX: CGFloat = 28
        let padTop: CGFloat = 24
        let padBottom = max(0, controlInsetBottom)
        let availW = max(1, localVisWidth - padX * 2)
        let availH = max(1, localVisHeight - padTop - padBottom)
        let s = min(availW / logicalSize.width, availH / logicalSize.height)
        guard s.isFinite, s > 0 else { return .identity }

        let fittedW = logicalSize.width * s
        let fittedH = logicalSize.height * s
        let originX = localVisLeft + padX + (availW - fittedW) * 0.5
        let originY = localVisTop + padTop + (availH - fittedH) * 0.5
        return StageTransform(
            screenSize: screenFrame.size,
            stageOrigin: CGPoint(x: originX, y: originY),
            scale: s
        )
    }

    static let identity = StageTransform(screenSize: logicalSize, stageOrigin: .zero, scale: 1)
}

struct Stage3DAnchorPoint: Equatable, Sendable {
    var point: CGPoint
    var radius: CGFloat
}

struct StageRenderState: Equatable {
    var title: String = ""
    var stepIndex: Int = 0
    var stepCount: Int = 0
    var stepTitle: String? = nil
    var narration: String = ""
    var isPlaying: Bool = false
    var isSpeaking: Bool = false
    var isFinished: Bool = false
    var dimBackdrop: Bool = true
    var stepGeneration: Int = 0
    var deckVersion: Int = 0
    var previousItems: [String: StageItem] = [:]
    var transitionStart: Date = .distantPast
    var transitionDuration: Double = 0
    var motionStarts: [String: Date] = [:]
    var dismissed3DHints: Set<String> = []
    var snapshot: StageSnapshot = .empty
    var transform: StageTransform = .identity
    var accent: Color = Color(0xF08C3E)
    var has3DScenes: Bool = false
}

@MainActor @Observable final class StageStore {
    var state = StageRenderState()
    var projections: [String: Stage3DAnchorPoint] = [:]
}

struct StageActions {
    var onPrevious: @MainActor () -> Void
    var onTogglePlay: @MainActor () -> Void
    var onNext: @MainActor () -> Void
    var onJump: @MainActor (Int) -> Void
    var onReplay: @MainActor () -> Void
    var onToggleDim: @MainActor () -> Void
    var onClear: @MainActor () -> Void
    var onClose: @MainActor () -> Void
}
