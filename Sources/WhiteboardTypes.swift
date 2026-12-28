import Foundation
import Observation
import SwiftUI

enum BoardColor: String, CaseIterable, Equatable, Hashable, Sendable {
    case accent, blue, green, orange, red, purple, yellow, teal, gray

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
        case .gray: Color(0x8E95A2)
        }
    }
}

enum NodeShape: String, CaseIterable, Equatable, Hashable, Sendable {
    case box, pill, diamond, cylinder, group, code, callout
}

enum EdgeStyle: String, CaseIterable, Equatable, Hashable, Sendable {
    case solid, dashed
}

enum BoardLayoutMode: String, CaseIterable, Equatable, Hashable, Sendable {
    case auto
    case flowLR = "flow_lr"
    case flowTB = "flow_tb"
    case grid
}

struct BoardNode: Identifiable, Equatable, Sendable {
    let id: String
    var label: String
    var subtitle: String? = nil
    var shape: NodeShape = .box
    var color: BoardColor? = nil
    var badge: String? = nil
    var group: String? = nil
    var code: String? = nil
    var row: Int? = nil
    var col: Int? = nil
}

struct BoardNodeUpdate: Equatable, Sendable {
    let id: String
    var label: String? = nil
    var subtitle: String? = nil
    var shape: NodeShape? = nil
    var color: BoardColor? = nil
    var badge: String? = nil
    var code: String? = nil
}

struct BoardEdge: Identifiable, Equatable, Sendable {
    let id: String
    let from: String
    let to: String
    var label: String? = nil
    var style: EdgeStyle = .solid
    var bidirectional: Bool = false
    var color: BoardColor? = nil
}

struct BoardStep: Equatable, Sendable {
    var title: String? = nil
    var say: String = ""
    var addNodes: [BoardNode] = []
    var addEdges: [BoardEdge] = []
    var updateNodes: [BoardNodeUpdate] = []
    var removeNodes: [String] = []
    var highlight: [String] = []
}

struct BoardDeck: Equatable, Sendable {
    var title: String
    var layout: BoardLayoutMode
    var steps: [BoardStep]
}

enum BoardCommand: Equatable, Sendable {
    case open(BoardDeck)
    case append(title: String?, layout: BoardLayoutMode?, steps: [BoardStep])
    case clear
    case close
}

struct BoardSnapshot: Equatable, Sendable {
    var nodes: [BoardNode]
    var edges: [BoardEdge]
    var newNodeIDs: Set<String>
    var newEdgeIDs: Set<String>
    var updatedNodeIDs: Set<String>
    var highlightedNodeIDs: Set<String>
    var highlightedEdgeIDs: Set<String>
    var focusNodeIDs: [String]

    static let empty = BoardSnapshot(
        nodes: [],
        edges: [],
        newNodeIDs: [],
        newEdgeIDs: [],
        updatedNodeIDs: [],
        highlightedNodeIDs: [],
        highlightedEdgeIDs: [],
        focusNodeIDs: []
    )
}

struct BoardEdgeRoute: Equatable, Sendable {
    let edgeID: String
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint
    let labelPoint: CGPoint
    let startTangentAngle: Double
    let endTangentAngle: Double
    let isBackEdge: Bool
}

struct BoardLayoutResult: Equatable, Sendable {
    var resolvedMode: BoardLayoutMode
    var nodeFrames: [String: CGRect]
    var groupFrames: [String: CGRect]
    var edgeRoutes: [String: BoardEdgeRoute]
    var contentBounds: CGRect

    static let empty = BoardLayoutResult(
        resolvedMode: .flowLR,
        nodeFrames: [:],
        groupFrames: [:],
        edgeRoutes: [:],
        contentBounds: .zero
    )
}

struct BoardRenderState: Equatable {
    var title: String = ""
    var stepIndex: Int = 0
    var stepCount: Int = 0
    var stepTitle: String? = nil
    var narration: String = ""
    var isPlaying: Bool = false
    var isSpeaking: Bool = false
    var isFinished: Bool = false
    var stepGeneration: Int = 0
    var deckVersion: Int = 0
    var snapshot: BoardSnapshot = .empty
    var layout: BoardLayoutResult = .empty
    var visibleBounds: CGRect = .zero
    var accent: Color = Color(0xF08C3E)
}

@MainActor @Observable final class WhiteboardStore {
    var state = BoardRenderState()
}

struct WhiteboardActions {
    var onPrevious: @MainActor () -> Void
    var onTogglePlay: @MainActor () -> Void
    var onNext: @MainActor () -> Void
    var onJump: @MainActor (Int) -> Void
    var onReplay: @MainActor () -> Void
    var onClear: @MainActor () -> Void
    var onClose: @MainActor () -> Void
}
