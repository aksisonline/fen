import AppKit
import Foundation

/// Turns the model's whiteboard calls into boards: reads the JSON, replays steps, and works out where everything goes.
/// Everything here is a pure function of its input, so the same steps always draw the same board.
enum WhiteboardEngine {
    // MARK: - Limits

    private static let maxSteps = 20, maxNodes = 50, maxEdges = 80
    private static let rankGap: CGFloat = 76, itemGap: CGFloat = 36
    private static let groupPad = NSEdgeInsets(top: 44, left: 24, bottom: 22, right: 24)
    private static let emptyGroup = CGSize(width: 180, height: 90)
    private static let arrowGap: CGFloat = 4
    private static let cylinderCap: CGFloat = 13

    // MARK: - Parsing

    static func parse(_ args: [String: Any]) throws -> BoardCommand {
        let action = text(args["action"], 40)?.lowercased() ?? "open"
        switch action {
        case "clear": return .clear
        case "close": return .close
        case "open", "append": break
        default: throw Screen.Problem(message: "“\(action)” isn’t a whiteboard action. Use open, append, clear or close.")
        }
        var mode: BoardLayoutMode?
        if let raw = text(args["layout"], 40)?.lowercased() {
            guard let known = BoardLayoutMode(rawValue: raw) else {
                throw Screen.Problem(message: "“\(raw)” isn’t a whiteboard layout. Use auto, flow_lr, flow_tb or grid.")
            }
            mode = known
        }
        let title = text(args["title"], 120)
        let steps = try parseSteps(try objects(args["steps"], "steps"), action)
        if action == "append" { return .append(title: title, layout: mode, steps: steps) }
        return .open(BoardDeck(title: title ?? "Whiteboard", layout: mode ?? .auto, steps: steps))
    }

    private static func parseSteps(_ raw: [[String: Any]], _ action: String) throws -> [BoardStep] {
        guard !raw.isEmpty else { throw Screen.Problem(message: "The whiteboard needs at least one step to \(action).") }
        // An edge that names itself keeps its name, so made-up names have to steer around those.
        var taken = Set<String>()
        for step in raw.prefix(maxSteps) {
            for edge in try objects(step["add_edges"], "add_edges") { if let id = text(edge["id"], .max) { taken.insert(id) } }
        }
        var steps: [BoardStep] = [], nodeIDs = Set<String>(), edgeIDs = Set<String>(), ordinals: [[String]: Int] = [:]
        var edgeEndpoints: [String: (String, String)] = [:], renamedEdges: [String: String] = [:]
        for (i, step) in raw.prefix(maxSteps).enumerated() {
            let place = "Step \(i + 1)"
            var out = BoardStep(title: text(step["title"], 120), say: text(step["say"], 600) ?? "")
            for item in try objects(step["add_nodes"], "add_nodes") {
                let node = try parseNode(item, place)
                guard nodeIDs.contains(node.id) || nodeIDs.count < maxNodes else { continue }
                nodeIDs.insert(node.id)
                out.addNodes.append(node)
            }
            for item in try objects(step["update_nodes"], "update_nodes") {
                guard let id = text(item["id"], .max) else { throw Screen.Problem(message: "\(place): every entry in update_nodes needs an id.") }
                out.updateNodes.append(BoardNodeUpdate(
                    id: id, label: text(item["label"], 120), subtitle: text(item["subtitle"], 180), shape: choice(item["shape"]),
                    color: choice(item["color"]), badge: text(item["badge"], 32), code: codeText(item["code"])))
            }
            var stepRemap: [String: String] = [:]
            for item in try objects(step["add_edges"], "add_edges") {
                guard let from = text(item["from"], .max), let to = text(item["to"], .max) else {
                    throw Screen.Problem(message: "\(place): every edge needs both from and to.")
                }
                var id = text(item["id"], .max) ?? ""
                if id.isEmpty {
                    repeat {
                        let n = ordinals[[from, to], default: 0]
                        ordinals[[from, to]] = n + 1
                        id = "\(from)->\(to)#\(n)"
                    } while taken.contains(id)
                    taken.insert(id)
                } else if let prev = edgeEndpoints[id], prev != (from, to) {
                    let original = id
                    var suffix = 2
                    repeat {
                        id = "\(original)#\(suffix)"
                        suffix += 1
                    } while taken.contains(id)
                    taken.insert(id)
                    renamedEdges[original] = id
                    stepRemap[original] = id
                }
                guard edgeIDs.contains(id) || edgeIDs.count < maxEdges else { continue }
                edgeIDs.insert(id)
                edgeEndpoints[id] = (from, to)
                taken.insert(id)
                out.addEdges.append(BoardEdge(
                    id: id, from: from, to: to, label: text(item["label"], 120), style: choice(item["style"]) ?? .solid,
                    bidirectional: item["bidirectional"] as? Bool ?? false, color: choice(item["color"])))
            }
            out.removeNodes = strings(step["remove_nodes"])
            out.highlight = strings(step["highlight"]).map { h in
                if nodeIDs.contains(h) { return h }
                return stepRemap[h] ?? renamedEdges[h] ?? h
            }
            steps.append(out)
        }
        addMissingGroups(&steps, &nodeIDs)
        return steps
    }

    private static func parseNode(_ item: [String: Any], _ place: String) throws -> BoardNode {
        guard let id = text(item["id"], .max) else { throw Screen.Problem(message: "\(place): every node needs an id.") }
        guard let label = text(item["label"], 120) else { throw Screen.Problem(message: "\(place): node “\(id)” needs a label.") }
        let group = text(item["group"], .max)
        return BoardNode(
            id: id, label: label, subtitle: text(item["subtitle"], 180), shape: choice(item["shape"]) ?? .box,
            color: choice(item["color"]), badge: text(item["badge"], 32), group: group == id ? nil : group,
            code: codeText(item["code"]), row: whole(item["row"]), col: whole(item["col"]))
    }

    /// Draws a container for any group that is mentioned but never added. With no room left, its members stand on their own.
    private static func addMissingGroups(_ steps: inout [BoardStep], _ known: inout Set<String>) {
        for s in steps.indices {
            var nodes: [BoardNode] = []
            for var node in steps[s].addNodes {
                if let group = node.group, !known.contains(group) {
                    if known.count < maxNodes {
                        known.insert(group)
                        nodes.append(impliedGroup(group))
                    } else {
                        node.group = nil
                    }
                }
                nodes.append(node)
            }
            steps[s].addNodes = nodes
        }
    }

    private static func impliedGroup(_ id: String) -> BoardNode {
        var spaced = "", last: Character = " "
        for c in id {
            if "_-./:".contains(c) { spaced.append(" ") } else {
                if c.isUppercase, last.isLowercase { spaced.append(" ") }
                spaced.append(c)
            }
            last = c
        }
        let words = spaced.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return BoardNode(id: id, label: String((words.isEmpty ? id : words.joined(separator: " ")).prefix(120)), shape: .group)
    }

    private static func objects(_ value: Any?, _ name: String) throws -> [[String: Any]] {
        guard let value, !(value is NSNull) else { return [] }
        guard let list = value as? [[String: Any]] else { throw Screen.Problem(message: "\(name) must be a list of objects.") }
        return list
    }

    /// Models sometimes send a bare number where a name belongs, which is clear enough to accept.
    private static func text(_ value: Any?, _ limit: Int) -> String? {
        var string = value as? String
        if string == nil, let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { string = n.stringValue }
        guard let clean = string?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else { return nil }
        return clean.count > limit ? String(clean.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines) : clean
    }

    /// Keeps the first line's indent, which plain trimming would lose.
    private static func codeText(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
        var code = lines.joined(separator: "\n")
        if code.count > 1200 { code = String(code.prefix(1200)) }
        while code.last?.isWhitespace == true { code.removeLast() }
        return code.isEmpty ? nil : code
    }

    private static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { text($0, .max) } }
        return text(value, .max).map { [$0] } ?? []
    }

    private static func whole(_ value: Any?) -> Int? {
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: n.doubleValue.rounded())
    }

    /// An unknown shape, style or color is only a matter of looks, so it falls back instead of failing the call.
    private static func choice<T: RawRepresentable>(_ value: Any?) -> T? where T.RawValue == String {
        text(value, 40).flatMap { T(rawValue: $0.lowercased()) }
    }

    // MARK: - Replay

    static func snapshot(steps: [BoardStep], upTo index: Int) -> BoardSnapshot {
        guard !steps.isEmpty else { return .empty }
        let current = min(max(index, 0), steps.count - 1)
        var nodes: [BoardNode] = [], edges: [BoardEdge] = []
        var oldNodes = Set<String>(), oldEdges = Set<String>(), updated = Set<String>()
        for step in steps[0...current] {
            oldNodes = Set(nodes.map(\.id))
            oldEdges = Set(edges.map(\.id))
            updated = []
            for node in step.addNodes {
                guard let at = nodes.firstIndex(where: { $0.id == node.id }) else { nodes.append(node); continue }
                if nodes[at] == node || node == impliedGroup(node.id) { continue } // a mention of a group must not rename the real one
                nodes[at] = node
                updated.insert(node.id)
            }
            for change in step.updateNodes {
                guard let at = nodes.firstIndex(where: { $0.id == change.id }) else { continue }
                apply(change, to: &nodes[at])
                updated.insert(change.id)
            }
            let gone = Set(step.removeNodes)
            if !gone.isEmpty {
                nodes.removeAll { gone.contains($0.id) }
                for i in nodes.indices { if let g = nodes[i].group, gone.contains(g) { nodes[i].group = nil } }
            }
            let here = Set(nodes.map(\.id))
            edges.removeAll { !here.contains($0.from) || !here.contains($0.to) }
            for edge in step.addEdges where here.contains(edge.from) && here.contains(edge.to) {
                if let at = edges.firstIndex(where: { $0.id == edge.id }) { edges[at] = edge } else { edges.append(edge) }
            }
        }

        let here = Set(nodes.map(\.id)), newNodes = here.subtracting(oldNodes)
        let newEdges = Set(edges.map(\.id)).subtracting(oldEdges)
        updated = updated.intersection(here).subtracting(newNodes)
        let wanted = steps[current].highlight, asked = Set(wanted), litNodes = asked.intersection(here)
        let litEdges = edges.filter { edge in
            if asked.contains(edge.id) || (litNodes.contains(edge.from) && litNodes.contains(edge.to)) { return true }
            return litNodes.count == 1 && newEdges.contains(edge.id) && (litNodes.contains(edge.from) || litNodes.contains(edge.to))
        }

        let groups = Set(nodes.filter { $0.shape == .group }.map(\.id)), order = nodes.map(\.id)
        var seen = Set<String>()
        let tiers = [order.filter(newNodes.contains), order.filter(updated.contains), wanted.filter { here.contains($0) && seen.insert($0).inserted }]
        let focus = tiers.map { $0.filter { !groups.contains($0) } }.first { !$0.isEmpty } ?? tiers.first { !$0.isEmpty } ?? []
        return BoardSnapshot(
            nodes: nodes, edges: edges, newNodeIDs: newNodes, newEdgeIDs: newEdges, updatedNodeIDs: updated,
            highlightedNodeIDs: litNodes, highlightedEdgeIDs: Set(litEdges.map(\.id)), focusNodeIDs: focus)
    }

    private static func apply(_ change: BoardNodeUpdate, to node: inout BoardNode) {
        if let v = change.label { node.label = v }
        if let v = change.subtitle { node.subtitle = v }
        if let v = change.shape { node.shape = v }
        if let v = change.color { node.color = v }
        if let v = change.badge { node.badge = v }
        if let v = change.code { node.code = v }
    }

    /// Every node and edge the deck ever shows, each node at its roomiest, so nothing moves or clips while steps play.
    static func unionGraph(steps: [BoardStep]) -> (nodes: [BoardNode], edges: [BoardEdge]) {
        var nodes: [BoardNode] = [], shapes: [String: [NodeShape]] = [:], at: [String: Int] = [:]
        var edges: [BoardEdge] = [], edgeAt: [String: Int] = [:]
        for step in steps {
            for node in step.addNodes {
                guard let i = at[node.id] else {
                    at[node.id] = nodes.count
                    nodes.append(node)
                    shapes[node.id] = [node.shape]
                    continue
                }
                if node == impliedGroup(node.id) { continue }
                var merged = node
                let old = nodes[i]
                merged.label = roomier(old.label, node.label) ?? node.label
                merged.subtitle = roomier(old.subtitle, node.subtitle, subtitleFont)
                merged.badge = roomier(old.badge, node.badge, badgeFont)
                merged.code = roomierCode(old.code, node.code)
                merged.color = node.color ?? old.color
                merged.group = node.group ?? old.group
                merged.row = node.row ?? old.row
                merged.col = node.col ?? old.col
                nodes[i] = merged
                shapes[node.id, default: []].append(node.shape)
            }
            for change in step.updateNodes {
                guard let i = at[change.id] else { continue }
                nodes[i].label = roomier(nodes[i].label, change.label) ?? nodes[i].label
                nodes[i].subtitle = roomier(nodes[i].subtitle, change.subtitle, subtitleFont)
                nodes[i].badge = roomier(nodes[i].badge, change.badge, badgeFont)
                nodes[i].code = roomierCode(nodes[i].code, change.code)
                nodes[i].color = change.color ?? nodes[i].color
                if let shape = change.shape { shapes[change.id, default: []].append(shape) }
            }
            for edge in step.addEdges {
                if let i = edgeAt[edge.id] { edges[i] = edge } else { edgeAt[edge.id] = edges.count; edges.append(edge) }
            }
        }
        for i in nodes.indices {
            let seen = shapes[nodes[i].id] ?? []
            if seen.contains(.group) { nodes[i].shape = .group; continue } // others may live inside it
            var best = nodes[i], bestArea: CGFloat = -1
            for shape in seen {
                var candidate = nodes[i]
                candidate.shape = shape
                let size = nodeSize(candidate), area = size.width * size.height
                if area >= bestArea { best = candidate; bestArea = area }
            }
            nodes[i] = best
        }
        return (nodes, edges.filter { at[$0.from] != nil && at[$0.to] != nil })
    }

    private static func roomier(_ a: String?, _ b: String?, _ font: NSFont = labelFont) -> String? {
        guard let a else { return b }
        guard let b else { return a }
        let x = measure(a, font, 198), y = measure(b, font, 198)
        return (y.height, y.width, CGFloat(b.count)) > (x.height, x.width, CGFloat(a.count)) ? b : a
    }

    private static func roomierCode(_ a: String?, _ b: String?) -> String? {
        guard let a else { return b }
        guard let b else { return a }
        let x = codeSize(a), y = codeSize(b)
        return (y.width * y.height, b.count) > (x.width * x.height, a.count) ? b : a
    }

    // MARK: - Measuring

    private static var labelFont: NSFont { .systemFont(ofSize: 14, weight: .semibold) }
    private static var subtitleFont: NSFont { .systemFont(ofSize: 11.5, weight: .regular) }
    private static var codeFont: NSFont { .monospacedSystemFont(ofSize: 11.5, weight: .regular) }
    private static var badgeFont: NSFont { .systemFont(ofSize: 10, weight: .semibold) }
    private static var edgeFont: NSFont { .systemFont(ofSize: 11, weight: .medium) }

    /// Text that has to wrap claims the whole width. That way more lines never means a narrower box.
    private static func measure(_ string: String, _ font: NSFont, _ width: CGFloat) -> CGSize {
        guard !string.isEmpty else { return .zero }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let natural = (string as NSString).size(withAttributes: attributes)
        let snug = CGSize(width: ceil(natural.width) + 2, height: ceil(natural.height)) // SwiftUI rounds text a little wider
        if snug.width <= width { return snug }
        let wrapped = (string as NSString).boundingRect(
            with: CGSize(width: width - 2, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        return CGSize(width: width, height: ceil(wrapped.height))
    }

    private static func codeSize(_ code: String) -> CGSize {
        let font = codeFont, lines = code.replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return CGSize(width: ceil(widest) + 2, height: CGFloat(lines.count) * (ceil(font.ascender - font.descender + font.leading) + 1))
    }

    /// Label, subtitle and badge stacked, no wider than `width`.
    private static func stack(_ node: BoardNode, _ width: CGFloat) -> CGSize {
        var size = measure(node.label, labelFont, width)
        if let subtitle = node.subtitle, !subtitle.isEmpty {
            let s = measure(subtitle, subtitleFont, width)
            size = CGSize(width: max(size.width, s.width), height: size.height + 4 + s.height)
        }
        if let badge = node.badge, !badge.isEmpty {
            size = CGSize(width: max(size.width, min(width, badgeWidth(badge))), height: size.height + 18)
        }
        return size
    }

    private static func badgeWidth(_ badge: String) -> CGFloat { measure(badge, badgeFont, .greatestFiniteMagnitude).width + 14 }

    static func nodeSize(_ node: BoardNode) -> CGSize {
        func padded(_ least: CGSize, _ most: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGSize {
            let content = stack(node, most - x)
            return CGSize(width: min(most, max(least.width, content.width + x)), height: max(least.height, content.height + y))
        }
        switch node.shape {
        case .box: return padded(CGSize(width: 148, height: 56), 230, 32, 24)
        case .callout: return padded(CGSize(width: 180, height: 62), 260, 42, 26)
        case .cylinder: return padded(CGSize(width: 148, height: 76), 230, 32, 24 + cylinderCap * 2)
        case .pill:
            // Tall text would poke through the round ends, so the ends grow until its corners fit.
            let content = stack(node, 210 - 52), half = content.height / 2
            let height = max(content.height + 24, min((half * half + 484) / 22, content.height + 72))
            return CGSize(width: min(210, max(128, content.width + 52)), height: ceil(max(46, height)))
        case .diamond:
            let content = stack(node, 158)
            let w = max(144, (content.width + 32) * 1.48), h = max(96, (content.height + 24) * 1.62)
            // A rectangle fits in a diamond when its two shares of the diagonals add up to at most one.
            let grow = max(1, (content.width / w + content.height / h) / 0.95)
            return CGSize(width: ceil(w * grow), height: ceil(h * grow))
        case .code:
            var size = stack(node, 340 - 28)
            if let code = node.code, !code.isEmpty {
                let c = codeSize(code)
                size = CGSize(width: max(size.width, c.width), height: size.height + 10 + c.height)
            }
            return CGSize(width: min(340, max(200, size.width + 28)), height: min(240, max(76, size.height + 24)))
        case .group:
            var header = measure(node.label, labelFont, .greatestFiniteMagnitude).width
            if let badge = node.badge, !badge.isEmpty { header += 8 + badgeWidth(badge) }
            return CGSize(width: max(emptyGroup.width, header + groupPad.left + groupPad.right), height: emptyGroup.height)
        }
    }

    // MARK: - Layout

    /// Who sits inside whom. Groups that contain each other are untangled here, so everything after can walk up safely.
    private struct Tree {
        var nodes: [BoardNode] = []
        var byID: [String: BoardNode] = [:]
        var parent: [String: String] = [:]

        init(_ all: [BoardNode]) {
            for node in all where byID[node.id] == nil { nodes.append(node); byID[node.id] = node }
            for node in nodes { if let g = node.group, g != node.id, byID[g]?.shape == .group { parent[node.id] = g } }
            for node in nodes where node.shape == .group {
                var seen: Set<String> = [node.id], up = parent[node.id]
                while let g = up, seen.insert(g).inserted { up = parent[g] }
                if up == node.id { parent[node.id] = nil }
            }
        }

        func children(of group: String?) -> [BoardNode] { nodes.filter { parent[$0.id] == group } }
        func isInside(_ id: String, _ group: String) -> Bool {
            var up = parent[id]
            while let g = up { if g == group { return true }; up = parent[g] }
            return false
        }
        /// The direct child of `container` that is, or holds, this node.
        func item(_ id: String, in container: String?) -> String? {
            var here = id
            while parent[here] != container {
                guard let up = parent[here] else { return nil }
                here = up
            }
            return here
        }
        /// The two neighbours an edge really connects, in the smallest container holding both ends.
        func neighbours(_ a: String, _ b: String) -> (String, String) {
            var container = parent[a]
            while true {
                if let x = item(a, in: container), let y = item(b, in: container) { return (x, y) }
                guard let c = container else { return (a, b) }
                container = parent[c]
            }
        }
    }

    private struct Link { let from: Int, to: Int, label: CGFloat }
    private struct Item { let id: String, size: CGSize, row: Int?, col: Int? }

    static func layout(nodes: [BoardNode], edges: [BoardEdge], mode: BoardLayoutMode) -> BoardLayoutResult {
        let tree = Tree(nodes)
        guard !tree.nodes.isEmpty else {
            var empty = BoardLayoutResult.empty
            if mode != .auto { empty.resolvedMode = mode }
            return empty
        }
        var links: [BoardEdge] = [], at: [String: Int] = [:]
        for edge in edges where tree.byID[edge.from] != nil && tree.byID[edge.to] != nil {
            if let i = at[edge.id] { links[i] = edge } else { at[edge.id] = links.count; links.append(edge) }
        }

        var resolved = mode, placed: Placed
        if mode == .auto {
            resolved = links.isEmpty ? .grid : .flowLR
            placed = place(tree, links, resolved)
            if resolved == .flowLR, placed.ranks > 5 || placed.size.height > placed.size.width * 1.6 {
                resolved = .flowTB
                placed = place(tree, links, resolved)
            }
        } else {
            placed = place(tree, links, resolved)
        }

        var result = BoardLayoutResult(resolvedMode: resolved, nodeFrames: [:], groupFrames: [:], edgeRoutes: [:], contentBounds: .zero)
        for node in tree.nodes {
            if node.shape == .group { result.groupFrames[node.id] = placed.frames[node.id] } else { result.nodeFrames[node.id] = placed.frames[node.id] }
        }
        let routes = Router(tree: tree, frames: placed.frames, mode: resolved).routes(links)

        var bounds = CGRect.null
        for frame in placed.frames.values { bounds = bounds.union(frame) }
        for edge in links {
            guard let r = routes[edge.id] else { continue }
            for p in [r.start, r.control1, r.control2, r.end] { bounds = bounds.union(CGRect(origin: p, size: .zero)) }
            let w = labelWidth(edge) + 12
            bounds = bounds.union(CGRect(x: r.labelPoint.x - w / 2, y: r.labelPoint.y - 10, width: w, height: 20))
        }
        bounds = bounds.insetBy(dx: -24, dy: -24)

        // Everything starts at zero, so the board can be drawn on a canvas of exactly this size.
        let dx = -bounds.minX, dy = -bounds.minY
        func moved(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        result.nodeFrames = result.nodeFrames.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        result.groupFrames = result.groupFrames.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        result.edgeRoutes = routes.mapValues {
            BoardEdgeRoute(
                edgeID: $0.edgeID, start: moved($0.start), control1: moved($0.control1), control2: moved($0.control2), end: moved($0.end),
                labelPoint: moved($0.labelPoint), startTangentAngle: $0.startTangentAngle, endTangentAngle: $0.endTangentAngle, isBackEdge: $0.isBackEdge)
        }
        result.contentBounds = CGRect(origin: .zero, size: bounds.size)
        return result
    }

    private struct Placed { var frames: [String: CGRect], size: CGSize, ranks: Int }

    /// Lays out a container's insides first, then treats each finished group as one big node.
    private static func place(_ tree: Tree, _ edges: [BoardEdge], _ mode: BoardLayoutMode, in container: String? = nil) -> Placed {
        var inside: [String: Placed] = [:], items: [Item] = [], ranks = 1
        for node in tree.children(of: container) {
            var size = nodeSize(node)
            if node.shape == .group, !tree.children(of: node.id).isEmpty {
                let block = place(tree, edges, mode, in: node.id)
                size = CGSize(width: max(size.width, block.size.width + groupPad.left + groupPad.right),
                              height: max(size.height, block.size.height + groupPad.top + groupPad.bottom))
                inside[node.id] = block
                ranks = max(ranks, block.ranks)
            }
            items.append(Item(id: node.id, size: size, row: node.row.map(sane), col: node.col.map(sane)))
        }
        var index: [String: Int] = [:]
        for (i, item) in items.enumerated() { index[item.id] = i }
        var links: [Link] = []
        for edge in edges {
            guard let a = tree.item(edge.from, in: container), let b = tree.item(edge.to, in: container), a != b,
                  let from = index[a], let to = index[b] else { continue }
            links.append(Link(from: from, to: to, label: labelWidth(edge)))
        }

        var rects: [CGRect]
        if mode == .grid || links.isEmpty {
            let n = items.count
            var columns = n <= 3 ? n : Int(ceil(Double(n).squareRoot()))
            if mode == .flowTB, n <= 3 { columns = 1 }
            if container != nil, n <= 4 { // unconnected members line up across the flow, like any other rank
                if mode == .flowLR { columns = 1 } else if mode == .flowTB { columns = n }
            }
            rects = grid(items, columns: columns, roomy: !links.isEmpty)
        } else {
            let flow = layered(items, links, horizontal: mode == .flowLR)
            rects = flow.rects
            ranks = max(ranks, flow.ranks)
        }
        separate(&rects)

        let bounds = rects.reduce(CGRect.null) { $0.union($1) }
        var out = Placed(frames: [:], size: bounds.size, ranks: ranks)
        for (item, rect) in zip(items, rects) {
            let frame = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            out.frames[item.id] = frame
            guard let block = inside[item.id] else { continue }
            let slack = frame.width - groupPad.left - groupPad.right - block.size.width // only when the header is wider than the contents
            let x = frame.minX + groupPad.left + slack / 2, y = frame.minY + groupPad.top
            for (id, child) in block.frames { out.frames[id] = child.offsetBy(dx: x, dy: y) }
        }
        return out
    }

    private static func sane(_ hint: Int) -> Int { min(max(hint, -9999), 9999) }

    private static func labelWidth(_ edge: BoardEdge) -> CGFloat {
        guard let label = edge.label, !label.isEmpty else { return 0 }
        return min(200, measure(label, edgeFont, .greatestFiniteMagnitude).width)
    }

    /// Moves anything that landed on an earlier neighbour down past it. Only ever moves down, so it always ends.
    private static func separate(_ rects: inout [CGRect]) {
        let order = rects.indices.sorted { (rects[$0].minY, rects[$0].minX, $0) < (rects[$1].minY, rects[$1].minX, $1) }
        var done: [CGRect] = []
        for i in order {
            while let hit = done.first(where: { $0.insetBy(dx: 0.01, dy: 0.01).intersects(rects[i]) }) { rects[i].origin.y = hit.maxY + itemGap }
            done.append(rects[i])
        }
    }

    // MARK: Grid

    private static func grid(_ items: [Item], columns: Int, roomy: Bool) -> [CGRect] {
        struct Cell: Hashable { var row: Int, col: Int }
        var cells = [Cell?](repeating: nil, count: items.count), used = Set<Cell>()
        func claim(_ i: Int, _ start: Cell, _ next: (inout Cell) -> Void) {
            var cell = start
            while used.contains(cell) { next(&cell) }
            used.insert(cell)
            cells[i] = cell
        }
        // The most particular go first: both hints, then one, then whatever is left in reading order.
        for (i, item) in items.enumerated() { if let r = item.row, let c = item.col { claim(i, Cell(row: r, col: c)) { $0.col += 1 } } }
        for (i, item) in items.enumerated() where cells[i] == nil {
            if let r = item.row { claim(i, Cell(row: r, col: 0)) { $0.col += 1 } } else if let c = item.col { claim(i, Cell(row: 0, col: c)) { $0.row += 1 } }
        }
        for i in items.indices where cells[i] == nil {
            claim(i, Cell(row: 0, col: 0)) { $0 = $0.col + 1 < columns ? Cell(row: $0.row, col: $0.col + 1) : Cell(row: $0.row + 1, col: 0) }
        }

        func tracks(_ key: (Cell) -> Int, _ length: (CGSize) -> CGFloat, _ gap: CGFloat) -> [Int: (start: CGFloat, length: CGFloat)] {
            var longest: [Int: CGFloat] = [:], out: [Int: (start: CGFloat, length: CGFloat)] = [:], at: CGFloat = 0
            for (cell, item) in zip(cells, items) { if let cell { longest[key(cell)] = max(longest[key(cell)] ?? 0, length(item.size)) } }
            for (k, l) in longest.sorted(by: { $0.key < $1.key }) { out[k] = (at, l); at += l + gap }
            return out
        }
        let cols = tracks(\.col, \.width, roomy ? rankGap : itemGap), rows = tracks(\.row, \.height, roomy ? 56 : itemGap)
        return items.indices.map { i in
            let size = items[i].size
            guard let cell = cells[i], let c = cols[cell.col], let r = rows[cell.row] else { return CGRect(origin: .zero, size: size) }
            return CGRect(x: c.start + (c.length - size.width) / 2, y: r.start + (r.length - size.height) / 2, width: size.width, height: size.height)
        }
    }

    // MARK: Ranks

    private static func layered(_ items: [Item], _ links: [Link], horizontal: Bool) -> (rects: [CGRect], ranks: Int) {
        let n = items.count
        var next = [[Int]](repeating: [], count: n), incoming = [Int](repeating: 0, count: n)
        for link in links { next[link.from].append(link.to); incoming[link.to] += 1 }

        // Walk from the sources. An edge back to a node still being walked closes a loop, so it counts the other way round.
        var color = [Int](repeating: 0, count: n), before = [Set<Int>](repeating: [], count: n), after = before
        func visit(_ v: Int) {
            color[v] = 1
            for w in next[v] {
                if color[w] == 1 { before[v].insert(w); after[w].insert(v); continue }
                before[w].insert(v); after[v].insert(w)
                if color[w] == 0 { visit(w) }
            }
            color[v] = 2
        }
        for v in 0..<n where incoming[v] == 0 && color[v] == 0 { visit(v) }
        for v in 0..<n where color[v] == 0 { visit(v) }

        // Longest path from a source, unless the model asked for a particular column (or row, going down).
        var rank = [Int](repeating: 0, count: n), waiting = before.map(\.count), ready = (0..<n).filter { before[$0].isEmpty }
        while !ready.isEmpty {
            let v = ready.removeFirst()
            rank[v] = (horizontal ? items[v].col : items[v].row) ?? before[v].map { rank[$0] + 1 }.max() ?? 0
            for w in after[v].sorted() { waiting[w] -= 1; if waiting[w] == 0 { ready.append(w) } }
        }
        let distinct = Set(rank).sorted()
        var dense: [Int: Int] = [:]
        for (i, r) in distinct.enumerated() { dense[r] = i }
        rank = rank.map { dense[$0] ?? 0 }
        var rows = [[Int]](repeating: [], count: distinct.count)
        for v in 0..<n { rows[rank[v]].append(v) }

        // Pull each node towards the middle of its neighbours, twice each way.
        var spot = [Double](repeating: 0, count: n)
        func settle(_ r: Int) { for (i, v) in rows[r].enumerated() { spot[v] = Double(i) - Double(rows[r].count - 1) / 2 } }
        func reorder(_ r: Int, _ key: (Int) -> Double) {
            let keyed = rows[r].enumerated().map { (key: key($0.element), at: $0.offset, node: $0.element) }
            rows[r] = keyed.sorted { ($0.key, $0.at) < ($1.key, $1.at) }.map(\.node)
            settle(r)
        }
        func middle(_ v: Int, _ near: [Int]) -> Double { near.isEmpty ? spot[v] : near.sorted().reduce(0) { $0 + spot[$1] } / Double(near.count) }
        for r in rows.indices { settle(r) }
        for _ in 0..<2 {
            for r in rows.indices { reorder(r) { v in middle(v, before[v].union(after[v]).filter { rank[$0] < r }) } }
            for r in rows.indices.reversed() { reorder(r) { v in middle(v, before[v].union(after[v]).filter { rank[$0] > r }) } }
        }
        for r in rows.indices {
            let places = Dictionary(uniqueKeysWithValues: rows[r].enumerated().map { ($0.element, $0.offset) })
            reorder(r) { v in Double((horizontal ? items[v].row : items[v].col) ?? places[v] ?? 0) }
        }

        // Side by side, a label sits in the gap between ranks, so the gap has to hold it.
        var gaps = [CGFloat](repeating: rankGap, count: rows.count)
        if horizontal {
            for link in links where link.label > 0 && abs(rank[link.from] - rank[link.to]) == 1 {
                let r = min(rank[link.from], rank[link.to])
                gaps[r] = max(gaps[r], min(180, link.label + 32))
            }
        }
        var rects = [CGRect](repeating: .zero, count: n), along: CGFloat = 0
        for (r, row) in rows.enumerated() {
            let depth = row.map { horizontal ? items[$0].size.width : items[$0].size.height }.max() ?? 0
            let span = row.reduce(CGFloat(row.count - 1) * itemGap) { $0 + (horizontal ? items[$1].size.height : items[$1].size.width) }
            var across = -span / 2
            for v in row {
                let size = items[v].size
                if horizontal {
                    rects[v] = CGRect(x: along + (depth - size.width) / 2, y: across, width: size.width, height: size.height)
                    across += size.height + itemGap
                } else {
                    rects[v] = CGRect(x: across, y: along + (depth - size.height) / 2, width: size.width, height: size.height)
                    across += size.width + itemGap
                }
            }
            along += depth + gaps[r]
        }
        return (rects, rows.count)
    }

    // MARK: - Edges

    /// Where a line from the middle of a shape towards `target` crosses its outline, and which way it was heading.
    private static func outline(_ shape: NodeShape, _ frame: CGRect, towards target: CGPoint) -> (point: CGPoint, heading: CGVector) {
        let d = unit(CGVector(dx: target.x - frame.midX, dy: target.y - frame.midY))
        let w = frame.width / 2, h = frame.height / 2, x = abs(d.dx), y = abs(d.dy)
        let side = x > 1e-9 ? w / x : .infinity, end = y > 1e-9 ? h / y : .infinity
        var reach = min(side, end)
        switch shape {
        case .diamond: reach = 1 / (x / w + y / h)
        case .pill:
            let r = min(w, h), cx = w - r, cy = h - r
            if (side <= end && side * y > cy) || (end < side && end * x > cx) { // it leaves through a round end
                let along = x * cx + y * cy
                reach = along + max(0, along * along - cx * cx - cy * cy + r * r).squareRoot()
            }
        case .cylinder:
            let cap = min(cylinderCap, h), straight = h - cap
            if side * y > straight { // (tx/w)² + ((ty - straight)/cap)² = 1
                let a = x * x / (w * w) + y * y / (cap * cap), b = y * straight / (cap * cap), c = straight * straight / (cap * cap) - 1
                reach = (b + max(0, b * b - a * c).squareRoot()) / a
            }
        case .box, .code, .callout, .group: break
        }
        if !reach.isFinite { reach = 0 }
        return (CGPoint(x: frame.midX + d.dx * reach, y: frame.midY + d.dy * reach), d)
    }

    private static func unit(_ v: CGVector) -> CGVector {
        let length = hypot(v.dx, v.dy)
        return length.isFinite && length > 1e-6 ? CGVector(dx: v.dx / length, dy: v.dy / length) : CGVector(dx: 1, dy: 0)
    }

    private struct Curve {
        var start: CGPoint, c1: CGPoint, c2: CGPoint, end: CGPoint

        func at(_ t: CGFloat) -> CGPoint {
            let u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * start.x + b * c1.x + c * c2.x + d * end.x, y: a * start.y + b * c1.y + c * c2.y + d * end.y)
        }
        /// Points along the way, starting from the middle, where the label sits.
        static let steps: [CGFloat] = (1..<32).map { CGFloat($0) / 32 }
    }

    private struct Router {
        let tree: Tree
        let frames: [String: CGRect]
        let mode: BoardLayoutMode

        private struct Obstacle {
            let rect: CGRect, shape: NodeShape, cost: Double
            /// Judged by the real outline: a line leaving a diamond's side is inside its frame but not on top of it.
            func covers(_ p: CGPoint) -> Bool {
                guard rect.contains(p) else { return false }
                guard shape == .diamond || shape == .pill || shape == .cylinder else { return true }
                let edge = outline(shape, rect, towards: p).point
                return hypot(p.x - rect.midX, p.y - rect.midY) < hypot(edge.x - rect.midX, edge.y - rect.midY)
            }
        }
        private typealias Option = (cost: Double, curves: [Curve])

        func routes(_ edges: [BoardEdge]) -> [String: BoardEdgeRoute] {
            var pairs: [[String]] = [], members: [[String]: [BoardEdge]] = [:]
            for edge in edges {
                let key = [edge.from, edge.to].sorted()
                if members[key] == nil { pairs.append(key) }
                members[key, default: []].append(edge)
            }
            var out: [String: BoardEdgeRoute] = [:], arcs = 0
            for pair in pairs {
                guard let list = members[pair], let a = frames[pair[0]], let b = frames[pair[1]] else { continue }
                let curves: [Curve]
                if pair[0] == pair[1] {
                    curves = loops(pair[0], a, list.count)
                } else if tree.isInside(pair[0], pair[1]) || tree.isInside(pair[1], pair[0]) {
                    curves = list.indices.map { stub(list[$0], CGFloat($0) - CGFloat(list.count - 1) / 2) }
                } else if list.count == 1, isBack(list[0]) {
                    curves = [arc(list[0], CGFloat(arcs) * 14)]
                    arcs += 1
                } else {
                    curves = fan(list, a, b)
                }
                for (edge, curve) in zip(list, curves) { out[edge.id] = route(edge, curve) }
            }
            return out
        }

        private func route(_ edge: BoardEdge, _ c: Curve) -> BoardEdgeRoute {
            func angle(_ from: CGPoint, _ to: CGPoint) -> Double { let d = unit(CGVector(dx: to.x - from.x, dy: to.y - from.y)); return atan2(d.dy, d.dx) }
            return BoardEdgeRoute(
                edgeID: edge.id, start: c.start, control1: c.c1, control2: c.c2, end: c.end, labelPoint: c.at(0.5),
                startTangentAngle: angle(c.start, c.c1), endTangentAngle: angle(c.c2, c.end), isBackEdge: isBack(edge))
        }

        /// Against the flow. Judged between the neighbours that were ranked, since members of two groups in one rank don't line up.
        private func isBack(_ edge: BoardEdge) -> Bool {
            if edge.from == edge.to { return true }
            let (a, b) = tree.neighbours(edge.from, edge.to)
            guard a != b, let from = frames[a], let to = frames[b] else { return false }
            switch mode {
            case .flowLR: return to.midX < from.midX - 1
            case .flowTB: return to.midY < from.midY - 1
            case .grid, .auto: return false
            }
        }

        /// Trims a curve to the two outlines, so it leaves and arrives in line with each shape's middle.
        private func joined(_ from: String, _ to: String, _ c1: CGPoint, _ c2: CGPoint) -> Curve {
            func port(_ id: String, _ control: CGPoint) -> (CGPoint, CGPoint) {
                let hit = outline(tree.byID[id]?.shape ?? .box, frames[id] ?? .zero, towards: control), d = hit.heading
                let p = CGPoint(x: hit.point.x + d.dx * arrowGap, y: hit.point.y + d.dy * arrowGap)
                let room = (control.x - p.x) * d.dx + (control.y - p.y) * d.dy
                return (p, room >= 8 ? control : CGPoint(x: p.x + d.dx * 8, y: p.y + d.dy * 8))
            }
            let (start, a) = port(from, c1), (end, b) = port(to, c2)
            return Curve(start: start, c1: a, c2: b, end: end)
        }

        // MARK: Steering

        private func obstacles(_ a: String, _ b: String) -> [Obstacle] {
            tree.nodes.compactMap { node in
                guard let frame = frames[node.id] else { return nil }
                if node.id == a || node.id == b { return Obstacle(rect: frame.insetBy(dx: 2, dy: 2), shape: node.shape, cost: 1000) }
                if node.shape != .group { return Obstacle(rect: frame.insetBy(dx: -4, dy: -4), shape: node.shape, cost: 1000) }
                return tree.isInside(a, node.id) || tree.isInside(b, node.id) ? nil : Obstacle(rect: frame, shape: .group, cost: 250)
            }
        }

        /// The cheapest option, where running over something costs far more than going the long way round.
        private func best(_ options: [Option], avoiding obstacles: [Obstacle]) -> [Curve] {
            var winner: [Curve] = [], least = Double.infinity
            for option in options.sorted(by: { $0.cost < $1.cost }) {
                if option.cost >= least { break }
                var cost = option.cost
                for curve in option.curves {
                    for t in Curve.steps {
                        let p = curve.at(t)
                        for o in obstacles where o.covers(p) { cost += o.cost }
                    }
                }
                if cost < least { least = cost; winner = option.curves }
            }
            return winner
        }

        // MARK: Shapes of route

        private static let shifts: [CGFloat] = [0, 50, -50, 80, -80, 120, -120, 170, -170, 230, -230, 300, -300]

        /// One edge, or several between the same two nodes spread apart so each label is readable.
        private func fan(_ list: [BoardEdge], _ a: CGRect, _ b: CGRect) -> [Curve] {
            let chord = unit(CGVector(dx: b.midX - a.midX, dy: b.midY - a.midY)), across = CGVector(dx: -chord.dy, dy: chord.dx)
            var spread: CGFloat = list.count == 2 ? 60 : 58
            let label = list.map(labelWidth).max() ?? 0
            if label > 0 { spread = max(spread, min(180, (abs(across.dx) * label + abs(across.dy) * 20 + 10) / 0.75)) } // the middle of a curve moves 3/4 as far as its controls
            var options: [Option] = []
            for scale in list.count == 1 ? [1] : [1, 1.6, 2.4, 3.4] as [CGFloat] {
                for shift in Self.shifts {
                    let curves = list.enumerated().map { i, edge in
                        let off = (CGFloat(i) - CGFloat(list.count - 1) / 2) * spread * scale + shift
                        return bowed(edge.from, edge.to, CGVector(dx: across.dx * off, dy: across.dy * off))
                    }
                    options.append((Double(abs(shift) + (scale - 1) * 60), curves))
                }
            }
            return best(options, avoiding: obstacles(list[0].from, list[0].to))
        }

        private func bowed(_ from: String, _ to: String, _ off: CGVector) -> Curve {
            let a = frames[from] ?? .zero, b = frames[to] ?? .zero
            var c1: CGPoint, c2: CGPoint
            let right = b.midX > a.midX, down = b.midY > a.midY
            let gapX = right ? b.minX - a.maxX : a.minX - b.maxX, gapY = down ? b.minY - a.maxY : a.minY - b.maxY
            if mode == .flowLR, gapX >= 20 {
                let x = (right ? a.maxX : b.maxX) + gapX / 2
                c1 = CGPoint(x: x, y: a.midY); c2 = CGPoint(x: x, y: b.midY)
            } else if mode == .flowTB, gapY >= 20 {
                let y = (down ? a.maxY : b.maxY) + gapY / 2
                c1 = CGPoint(x: a.midX, y: y); c2 = CGPoint(x: b.midX, y: y)
            } else {
                let p = outline(tree.byID[from]?.shape ?? .box, a, towards: CGPoint(x: b.midX, y: b.midY)).point
                let q = outline(tree.byID[to]?.shape ?? .box, b, towards: CGPoint(x: a.midX, y: a.midY)).point
                c1 = CGPoint(x: p.x + (q.x - p.x) / 3, y: p.y + (q.y - p.y) / 3)
                c2 = CGPoint(x: q.x + (p.x - q.x) / 3, y: q.y + (p.y - q.y) / 3)
            }
            c1.x += off.dx; c1.y += off.dy; c2.x += off.dx; c2.y += off.dy
            return joined(from, to, c1, c2)
        }

        /// Back against the flow: over the top going right, round the right going down. The other side only if that one is blocked.
        private func arc(_ edge: BoardEdge, _ extra: CGFloat) -> Curve {
            let a = frames[edge.from] ?? .zero, b = frames[edge.to] ?? .zero
            var options: [Option] = []
            for lift in [54, 80, 110, 150, 200, 260, 330, 420] as [CGFloat] {
                let far = lift + extra
                for other in [false, true] {
                    let c1: CGPoint, c2: CGPoint
                    if mode == .flowTB {
                        let x = other ? min(a.minX, b.minX) - far : max(a.maxX, b.maxX) + far, lean = (b.midY - a.midY) * 0.12
                        c1 = CGPoint(x: x, y: a.midY + lean); c2 = CGPoint(x: x, y: b.midY - lean)
                    } else {
                        let y = other ? max(a.maxY, b.maxY) + far : min(a.minY, b.minY) - far, lean = (b.midX - a.midX) * 0.12
                        c1 = CGPoint(x: a.midX + lean, y: y); c2 = CGPoint(x: b.midX - lean, y: y)
                    }
                    options.append((Double(lift) + (other ? 60 : 0), [joined(edge.from, edge.to, c1, c2)]))
                }
            }
            let chord = unit(CGVector(dx: b.midX - a.midX, dy: b.midY - a.midY))
            for shift in Self.shifts where shift != 0 {
                options.append((Double(abs(shift)) + 400, [bowed(edge.from, edge.to, CGVector(dx: -chord.dy * shift, dy: chord.dx * shift))]))
            }
            return best(options, avoiding: obstacles(edge.from, edge.to))[0]
        }

        /// From a node to itself, on whichever side is free.
        private func loops(_ id: String, _ frame: CGRect, _ count: Int) -> [Curve] {
            let sides: [CGVector] = mode == .flowTB
                ? [CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: 1)]
                : [CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0), CGVector(dx: -1, dy: 0)]
            let options: [Option] = sides.enumerated().map { i, side in
                let curves = (0..<count).map { k in
                    let reach = 54 + CGFloat(k) * 30
                    let wide = max(30, (side.dx == 0 ? frame.width : frame.height) * 0.35) + CGFloat(k) * 8
                    let x = frame.midX + side.dx * (frame.width / 2 + reach), y = frame.midY + side.dy * (frame.height / 2 + reach)
                    return joined(id, id, CGPoint(x: x - abs(side.dy) * wide, y: y - abs(side.dx) * wide), CGPoint(x: x + abs(side.dy) * wide, y: y + abs(side.dx) * wide))
                }
                return (Double(i), curves)
            }
            return best(options, avoiding: obstacles(id, id))
        }

        /// Between a group and something inside it: straight across the padding to the nearest wall, clear of the header.
        private func stub(_ edge: BoardEdge, _ slot: CGFloat) -> Curve {
            let outward = tree.isInside(edge.from, edge.to)
            let child = frames[outward ? edge.from : edge.to] ?? .zero, group = frames[outward ? edge.to : edge.from] ?? .zero
            let shape = tree.byID[outward ? edge.from : edge.to]?.shape ?? .box
            let left = child.minX - group.minX, right = group.maxX - child.maxX, bottom = group.maxY - child.maxY
            var wall: CGPoint, inward: CGVector
            if bottom <= min(left, right) {
                wall = CGPoint(x: child.midX + slot * 28, y: group.maxY); inward = CGVector(dx: 0, dy: -1)
            } else if left <= right {
                wall = CGPoint(x: group.minX, y: child.midY + slot * 22); inward = CGVector(dx: 1, dy: 0)
            } else {
                wall = CGPoint(x: group.maxX, y: child.midY + slot * 22); inward = CGVector(dx: -1, dy: 0)
            }
            wall.x += inward.dx * arrowGap; wall.y += inward.dy * arrowGap
            let hit = outline(shape, child, towards: wall)
            let p = CGPoint(x: hit.point.x + hit.heading.dx * arrowGap, y: hit.point.y + hit.heading.dy * arrowGap)
            func between(_ t: CGFloat) -> CGPoint { CGPoint(x: p.x + (wall.x - p.x) * t, y: p.y + (wall.y - p.y) * t) }
            let out = Curve(start: p, c1: between(1 / 3), c2: between(2 / 3), end: wall)
            return outward ? out : Curve(start: out.end, c1: out.c2, c2: out.c1, end: out.start)
        }
    }

    // MARK: - Camera

    static func visibleBounds(for snapshot: BoardSnapshot, in layout: BoardLayoutResult) -> CGRect {
        var bounds = CGRect.null
        for node in snapshot.nodes {
            if let frame = layout.nodeFrames[node.id] ?? layout.groupFrames[node.id] { bounds = bounds.union(frame) }
            if let group = node.group, let frame = layout.groupFrames[group] { bounds = bounds.union(frame) }
        }
        for edge in snapshot.edges {
            if let route = layout.edgeRoutes[edge.id] { bounds = bounds.union(CGRect(origin: route.labelPoint, size: .zero)) }
        }
        return bounds.isNull ? .zero : bounds.insetBy(dx: -32, dy: -32)
    }
}

// MARK: - Checks

extension WhiteboardEngine {
    static func check() {
        checkParsing()
        checkReplay()
        checkUnion()
        checkSizes()
        checkOutlines()
        checkLayout()
    }

    private static func json(_ source: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any] ?? ["action": "bad test JSON: \(source)"]
    }
    private static func steps(_ source: String) -> [BoardStep] {
        do {
            switch try parse(json(source)) {
            case .open(let deck): return deck.steps
            case .append(_, _, let steps): return steps
            case .clear, .close: return []
            }
        } catch {
            Guard.must(false, "whiteboard should read \(source): \((error as? Screen.Problem)?.message ?? "\(error)")")
            return []
        }
    }

    private static func checkParsing() {
        func fails(_ source: String, _ word: String) {
            do { _ = try parse(json(source)); Guard.must(false, "whiteboard should refuse \(source)") } catch {
                let message = (error as? Screen.Problem)?.message ?? ""
                Guard.must(message.contains(word), "whiteboard refusal of \(source) should mention \(word), not “\(message)”")
            }
        }
        for bad in [#"{"action":"explode"}"#] { fails(bad, "explode") }
        fails(#"{"layout":"spiral","steps":[{}]}"#, "spiral")
        for bad in [#"{}"#, #"{"steps":[]}"#, #"{"steps":null}"#, #"{"action":"append"}"#, #"{"action":"append","steps":[]}"#] { fails(bad, "at least one step") }
        fails(#"{"steps":"x"}"#, "list of objects")
        fails(#"{"steps":[{"add_nodes":[{"label":"A"}]}]}"#, "needs an id")
        fails(#"{"steps":[{"add_nodes":[{"id":"  ","label":"A"}]}]}"#, "needs an id")
        fails(#"{"steps":[{"add_nodes":[{"id":"a"}]}]}"#, "needs a label")
        fails(#"{"steps":[{"add_nodes":[{"id":"a","label":" \n "}]}]}"#, "needs a label")
        fails(#"{"steps":[{"update_nodes":[{"label":"A"}]}]}"#, "needs an id")
        fails(#"{"steps":[{"add_edges":[{"from":"a"}]}]}"#, "from and to")
        fails(#"{"steps":[{"add_edges":[{"to":"a","from":" "}]}]}"#, "from and to")

        Guard.must((try? parse(["action": " CLEAR "])) == .clear, "whiteboard clear")
        Guard.must((try? parse(["action": "close"])) == .close, "whiteboard close")
        let opened = try? parse(json(#"{"title":" Plan ","layout":"flow_tb","steps":[{"title":"One","say":" Hi ","add_nodes":[{"id":" a ","label":" A ","shape":"Pill","color":"teal","badge":"new","row":1,"col":2}]}]}"#))
        let node = BoardNode(id: "a", label: "A", shape: .pill, color: .teal, badge: "new", row: 1, col: 2)
        Guard.must(opened == .open(BoardDeck(title: "Plan", layout: .flowTB, steps: [BoardStep(title: "One", say: "Hi", addNodes: [node])])), "whiteboard opens by default")
        if case .open(let deck)? = try? parse(["steps": [["say": "x"]]]) { Guard.must(deck.layout == .auto && !deck.title.isEmpty, "whiteboard defaults") } else { Guard.must(false, "whiteboard default open") }
        if case .append(let title, let mode, let more)? = try? parse(["action": "append", "steps": [["say": "x"]]]) {
            Guard.must(title == nil && mode == nil && more.count == 1, "whiteboard append leaves the title and layout alone")
        } else { Guard.must(false, "whiteboard append") }

        let odd = steps(#"{"steps":[{"add_nodes":[{"id":7,"label":"A","shape":"blob","color":"mauve","group":"7","code":"\n  if x {\n  }\n"}],"add_edges":[{"from":7,"to":"7","style":"wavy","bidirectional":true}],"highlight":["7"]}]}"#)[0]
        Guard.must(odd.addNodes == [BoardNode(id: "7", label: "A", code: "  if x {\n  }")], "whiteboard forgives odd looks, and a node grouped in itself")
        Guard.must(odd.addEdges == [BoardEdge(id: "7->7#0", from: "7", to: "7", bidirectional: true)] && odd.highlight == ["7"], "whiteboard forgives an odd edge style")

        let grouped = steps(#"{"steps":[{"add_nodes":[{"id":"a","label":"A","group":"data_layer"},{"id":"b","label":"B","group":"data_layer"}]},{"add_nodes":[{"id":"c","label":"C","group":"edge"},{"id":"edge","label":"The Edge","shape":"group"}]}]}"#)
        Guard.must(grouped[0].addNodes.map(\.id) == ["data_layer", "a", "b"], "whiteboard adds a missing group once, before its members")
        Guard.must(grouped[0].addNodes[0].label == "Data Layer" && grouped[0].addNodes[0].shape == .group, "whiteboard names a missing group")
        Guard.must(grouped[1].addNodes.map(\.id) == ["c", "edge"], "whiteboard keeps a group that is really there")
        Guard.must(impliedGroup("authService").label == "Auth Service" && impliedGroup("API").label == "API" && impliedGroup("--").label == "--", "whiteboard group names")

        let twins = #"{"steps":[{"add_edges":[{"from":"a","to":"b"},{"from":"a","to":"b"},{"from":"b","to":"a"},{"id":"mine","from":"a","to":"b"}]},{"add_edges":[{"id":"","from":"a","to":"b"},{"id":"a->b#3","from":"a","to":"b"},{"from":"a","to":"b"}]}]}"#
        let ids = steps(twins).flatMap(\.addEdges).map(\.id)
        Guard.must(ids == ["a->b#0", "a->b#1", "b->a#0", "mine", "a->b#2", "a->b#3", "a->b#4"], "whiteboard edge names, got \(ids)")
        Guard.must(steps(twins) == steps(twins), "whiteboard reads the same call the same way")

        let reused = steps(#"{"steps":[{"add_nodes":[{"id":"a","label":"A"},{"id":"b","label":"B"}],"add_edges":[{"id":"e1","from":"a","to":"b"}]},{"add_nodes":[{"id":"x","label":"X"},{"id":"y","label":"Y"}],"add_edges":[{"id":"e1","from":"x","to":"y"}],"highlight":["e1"]}]}"#)
        let snap0 = snapshot(steps: reused, upTo: 0), snap1 = snapshot(steps: reused, upTo: 1)
        Guard.must(snap0.edges.count == 1 && snap0.edges[0].id == "e1" && snap0.edges[0].from == "a" && snap0.edges[0].to == "b", "reused edge preserves step 1")
        let xyEdge = snap1.edges.first { $0.from == "x" && $0.to == "y" }
        Guard.must(snap1.edges.count == 2 && xyEdge != nil && xyEdge!.id != "e1" && snap1.highlightedEdgeIDs == [xyEdge!.id], "reused edge remaps id and highlight: \(snap1)")

        let long = String(repeating: "x", count: 2000)
        let many: [[String: Any]] = (0..<60).map { ["id": "n\($0)", "label": long, "subtitle": long, "badge": long, "code": long, "group": $0 == 0 ? "late" : "n1"] }
        let links: [[String: Any]] = (0..<100).map { _ in ["from": "n0", "to": "n1", "label": long] }
        let full: [String: Any] = ["title": long, "say": long, "add_nodes": many, "add_edges": links]
        if case .open(let deck)? = try? parse(["title": long, "steps": [full] + Array(repeating: ["say": "x"] as [String: Any], count: 30)]) {
            let first = deck.steps[0], n = first.addNodes[0]
            Guard.must(deck.steps.count == 20 && first.addNodes.count == 50 && first.addEdges.count == 80, "whiteboard caps")
            Guard.must(!first.addNodes.contains { $0.id == "late" } && n.group == nil, "whiteboard with no room for a group leaves its members alone")
            let texts: [String?] = [deck.title, first.title, first.say, n.label, n.subtitle, n.badge, n.code, first.addEdges[0].label]
            let lengths = texts.map { $0?.count ?? 0 }
            Guard.must(lengths == [120, 120, 600, 120, 180, 32, 1200, 120], "whiteboard text caps")
        } else { Guard.must(false, "whiteboard should shorten an oversized deck") }
    }

    private static func checkReplay() {
        func box(_ id: String, _ group: String? = nil) -> BoardNode { BoardNode(id: id, label: id.uppercased(), group: group) }
        func edge(_ a: String, _ b: String, _ n: Int = 0) -> BoardEdge { BoardEdge(id: "\(a)->\(b)#\(n)", from: a, to: b) }
        let deck = [
            BoardStep(addNodes: [BoardNode(id: "g", label: "Group", shape: .group), box("a", "g"), box("b")], addEdges: [edge("a", "b"), edge("a", "ghost")]),
            BoardStep(addNodes: [box("c")], addEdges: [edge("b", "c")], updateNodes: [BoardNodeUpdate(id: "a", label: "New A", badge: "hot"), BoardNodeUpdate(id: "nobody", label: "x")], highlight: ["c"]),
            BoardStep(updateNodes: [BoardNodeUpdate(id: "b", color: .red)], highlight: ["b", "a", "b", "ghost"]),
            BoardStep(highlight: ["g", "c", "a->b#0"]),
            BoardStep(addNodes: [box("brief")], addEdges: [edge("brief", "a")], removeNodes: ["b", "g", "brief"]),
            BoardStep(addNodes: [box("a"), BoardNode(id: "h", label: "H", shape: .group)]),
            BoardStep(highlight: ["h"]),
        ]
        Guard.must(snapshot(steps: [], upTo: 3) == .empty, "an empty whiteboard")
        let s = deck.indices.map { snapshot(steps: deck, upTo: $0) }
        Guard.must(snapshot(steps: deck, upTo: -5) == s[0] && snapshot(steps: deck, upTo: 99) == s[6], "whiteboard steps stay in range")
        Guard.must(s[0].nodes.map(\.id) == ["g", "a", "b"] && s[0].edges.map(\.id) == ["a->b#0"], "whiteboard step 1 drops an edge to nowhere")
        Guard.must(s[0].newNodeIDs == ["g", "a", "b"] && s[0].newEdgeIDs == ["a->b#0"] && s[0].focusNodeIDs == ["a", "b"], "whiteboard focus skips groups")
        Guard.must(s[1].nodes.map(\.id) == ["g", "a", "b", "c"] && s[1].nodes[1] == BoardNode(id: "a", label: "New A", badge: "hot", group: "g"), "whiteboard updates in place")
        Guard.must(s[1].newNodeIDs == ["c"] && s[1].newEdgeIDs == ["b->c#0"] && s[1].updatedNodeIDs == ["a"] && s[1].focusNodeIDs == ["c"], "whiteboard knows what is new")
        Guard.must(s[1].highlightedNodeIDs == ["c"] && s[1].highlightedEdgeIDs == ["b->c#0"], "whiteboard lights the new edge of a lit node")
        Guard.must(s[2].newNodeIDs.isEmpty && s[2].updatedNodeIDs == ["b"] && s[2].focusNodeIDs == ["b"] && s[2].nodes[2].color == .red, "whiteboard focuses what changed")
        Guard.must(s[2].highlightedNodeIDs == ["a", "b"] && s[2].highlightedEdgeIDs == ["a->b#0"], "whiteboard lights an edge between lit nodes")
        Guard.must(s[3].highlightedNodeIDs == ["g", "c"] && s[3].highlightedEdgeIDs == ["a->b#0"] && s[3].focusNodeIDs == ["c"], "whiteboard lights an edge by name")
        Guard.must(s[4].nodes.map(\.id) == ["a", "c"] && s[4].edges.isEmpty && s[4].nodes[0].group == nil, "whiteboard removal takes edges along and frees members")
        Guard.must(s[4].newNodeIDs.isEmpty && s[4].newEdgeIDs.isEmpty, "whiteboard ignores what came and went in one step")
        Guard.must(s[5].updatedNodeIDs == ["a"] && s[5].newNodeIDs == ["h"] && s[5].nodes.map(\.id) == ["a", "c", "h"] && s[5].focusNodeIDs == ["a"], "whiteboard replaces a node added again")
        Guard.must(s[6].focusNodeIDs == ["h"], "whiteboard focuses a group when that is all there is")
        let named = [BoardStep(addNodes: [BoardNode(id: "g", label: "Real name", shape: .group)]), BoardStep(addNodes: [impliedGroup("g"), box("z", "g")])]
        Guard.must(snapshot(steps: named, upTo: 1).nodes[0].label == "Real name" && unionGraph(steps: named).nodes[0].label == "Real name", "whiteboard keeps a group's name when it is mentioned again")
    }

    private static func checkUnion() {
        let long = "A much longer label that certainly needs to wrap over lines"
        let deck = [
            BoardStep(addNodes: [BoardNode(id: "g", label: "G", shape: .group), BoardNode(id: "a", label: "Short", group: "g"), BoardNode(id: "b", label: long, subtitle: "Sub")],
                      addEdges: [BoardEdge(id: "e", from: "a", to: "b"), BoardEdge(id: "late", from: "a", to: "c"), BoardEdge(id: "lost", from: "a", to: "nowhere")]),
            BoardStep(updateNodes: [BoardNodeUpdate(id: "a", label: long, subtitle: "More", shape: .diamond, badge: "x"), BoardNodeUpdate(id: "b", label: "B")]),
            BoardStep(addNodes: [BoardNode(id: "c", label: "C"), BoardNode(id: "a", label: "A", row: 2)], removeNodes: ["b"]),
        ]
        let all = unionGraph(steps: deck)
        Guard.must(all.nodes.map(\.id) == ["g", "a", "b", "c"] && all.edges.map(\.id) == ["e", "late"], "whiteboard union")
        let a = all.nodes[1]
        Guard.must(a.label == long && a.subtitle == "More" && a.badge == "x" && a.shape == .diamond && a.group == "g" && a.row == 2, "whiteboard union keeps the roomiest version")
        Guard.must(all.nodes[2].label == long, "whiteboard union outlasts a shorter update and a removal")
        let sizes = Dictionary(uniqueKeysWithValues: all.nodes.map { ($0.id, nodeSize($0)) })
        let plan = layout(nodes: all.nodes, edges: all.edges, mode: .auto)
        for i in deck.indices {
            let now = snapshot(steps: deck, upTo: i), view = visibleBounds(for: now, in: plan)
            for node in now.nodes {
                let need = nodeSize(node), have = sizes[node.id] ?? .zero
                Guard.must(have.width >= need.width && have.height >= need.height, "whiteboard \(node.id) would clip at step \(i + 1)")
                let frame = plan.nodeFrames[node.id] ?? plan.groupFrames[node.id] ?? .zero
                Guard.must(!frame.isEmpty && view.contains(frame.insetBy(dx: -31, dy: -31)), "whiteboard view should hold \(node.id)")
            }
            for edge in now.edges { Guard.must(plan.edgeRoutes[edge.id].map { view.contains($0.labelPoint) } == true, "whiteboard view should hold \(edge.id)") }
        }
        let child = BoardSnapshot(nodes: [a], edges: [], newNodeIDs: [], newEdgeIDs: [], updatedNodeIDs: [], highlightedNodeIDs: [], highlightedEdgeIDs: [], focusNodeIDs: [])
        Guard.must(visibleBounds(for: child, in: plan).contains(plan.groupFrames["g"] ?? .infinite), "whiteboard view holds the group around a visible member")
        Guard.must(visibleBounds(for: .empty, in: plan) == .zero, "whiteboard view of nothing")
    }

    private static func checkSizes() {
        let long = String(repeating: "wide words ", count: 10), code = Array(repeating: String(repeating: "m", count: 90), count: 40).joined(separator: "\n")
        func size(_ shape: NodeShape, _ label: String = "A", _ code: String? = nil) -> CGSize { nodeSize(BoardNode(id: "a", label: label, shape: shape, code: code)) }
        for (shape, w, h) in [(.box, 148, 56), (.pill, 128, 46), (.diamond, 144, 96), (.cylinder, 148, 76), (.code, 200, 76), (.callout, 180, 62), (.group, 180, 90)] as [(NodeShape, CGFloat, CGFloat)] {
            Guard.must(size(shape) == CGSize(width: w, height: h), "whiteboard smallest \(shape) is \(size(shape))")
        }
        for (shape, w) in [(.box, 230), (.pill, 210), (.cylinder, 230), (.callout, 260)] as [(NodeShape, CGFloat)] {
            Guard.must(size(shape, long).width == w && size(shape, long).height > size(shape).height, "whiteboard long \(shape) should wrap")
        }
        Guard.must(size(.code, "A", code) == CGSize(width: 340, height: 240), "whiteboard code stops growing")
        Guard.must(size(.code, "A", "let x = 1\nlet y = 2\nlet z = 3").height > 76, "whiteboard code counts its lines")
        let text = stack(BoardNode(id: "a", label: long), 158), diamond = size(.diamond, long)
        Guard.must(text.width / diamond.width + text.height / diamond.height <= 0.96, "whiteboard text should fit inside its diamond")
        Guard.must(size(.group, long).width > measure(long, labelFont, .greatestFiniteMagnitude).width, "whiteboard group fits its header")
    }

    /// Every outline has to satisfy its own equation from any angle.
    private static func checkOutlines() {
        for frame in [CGRect(x: 10, y: -20, width: 200, height: 60), CGRect(x: 0, y: 0, width: 90, height: 160)] {
            let w = frame.width / 2, h = frame.height / 2
            for shape in NodeShape.allCases {
                for i in 0..<72 {
                    let angle = Double(i) * .pi / 36, target = CGPoint(x: frame.midX + cos(angle) * 500, y: frame.midY + sin(angle) * 500)
                    let p = outline(shape, frame, towards: target).point, x = abs(p.x - frame.midX), y = abs(p.y - frame.midY)
                    let off: CGFloat
                    switch shape {
                    case .diamond: off = x / w + y / h - 1
                    case .pill: let r = min(w, h); off = hypot(max(0, x - (w - r)), max(0, y - (h - r))) - r
                    case .cylinder:
                        let over = max(0, y - (h - cylinderCap)) / cylinderCap
                        off = over > 0 ? (x / w) * (x / w) + over * over - 1 : x - w
                    default: off = max(x / w, y / h) - 1
                    }
                    Guard.must(abs(off) < 1e-6, "whiteboard \(shape) outline at \(i * 5)° is off by \(off)")
                }
            }
            let stuck = outline(.box, frame, towards: CGPoint(x: frame.midX, y: frame.midY)).point
            Guard.must(stuck.x.isFinite && stuck.y.isFinite, "whiteboard outline with nowhere to go")
        }
    }

    private static func verify(_ nodes: [BoardNode], _ edges: [BoardEdge], _ mode: BoardLayoutMode, _ name: String) -> BoardLayoutResult {
        let result = layout(nodes: nodes, edges: edges, mode: mode), tree = Tree(nodes), what = "whiteboard \(name) (\(mode.rawValue))"
        Guard.must(result.resolvedMode != .auto && (mode == .auto || result.resolvedMode == mode), "\(what) mode")
        Guard.must(result == layout(nodes: nodes, edges: edges, mode: mode), "\(what) should be the same every time")
        let all = result.nodeFrames.merging(result.groupFrames) { a, _ in a }, ids = tree.nodes.map(\.id)
        func finite(_ values: CGFloat...) -> Bool { values.allSatisfy(\.isFinite) }
        for node in tree.nodes {
            let holder = node.shape == .group ? result.groupFrames : result.nodeFrames
            guard let f = holder[node.id] else { Guard.must(false, "\(what) lost \(node.id)"); continue }
            Guard.must(finite(f.minX, f.minY, f.width, f.height) && !f.isEmpty && result.contentBounds.contains(f), "\(what) frame of \(node.id): \(f)")
            if node.shape != .group, let g = node.group, tree.byID[g]?.shape == .group {
                Guard.must(result.groupFrames[g]?.insetBy(dx: 1, dy: 1).contains(f) == true, "\(what) \(node.id) should be inside \(g)")
            }
        }
        for (i, a) in ids.enumerated() {
            for b in ids[(i + 1)...] {
                guard let x = all[a], let y = all[b] else { continue }
                if tree.isInside(a, b) { Guard.must(y.contains(x), "\(what) \(a) should be inside \(b)") }
                else if tree.isInside(b, a) { Guard.must(x.contains(y), "\(what) \(b) should be inside \(a)") }
                else { Guard.must(!x.intersects(y), "\(what) \(a) and \(b) overlap") }
            }
        }
        var labels: [[String]: [CGPoint]] = [:]
        for edge in edges where all[edge.from] != nil && all[edge.to] != nil {
            guard let r = result.edgeRoutes[edge.id] else { Guard.must(false, "\(what) lost edge \(edge.id)"); continue }
            for p in [r.start, r.control1, r.control2, r.end, r.labelPoint] { Guard.must(finite(p.x, p.y) && result.contentBounds.contains(p), "\(what) edge \(edge.id) at \(p)") }
            Guard.must(r.startTangentAngle.isFinite && r.endTangentAngle.isFinite, "\(what) edge \(edge.id) angles")
            let mid = Curve(start: r.start, c1: r.control1, c2: r.control2, end: r.end).at(0.5)
            Guard.must(hypot(mid.x - r.labelPoint.x, mid.y - r.labelPoint.y) < 0.01, "\(what) label of \(edge.id)")
            Guard.must(abs(cos(r.endTangentAngle) * (r.end.y - r.control2.y) - sin(r.endTangentAngle) * (r.end.x - r.control2.x)) < 0.01, "\(what) arrow of \(edge.id)")
            if edge.from == edge.to { Guard.must(r.isBackEdge && hypot(r.start.x - r.end.x, r.start.y - r.end.y) > 8, "\(what) loop \(edge.id)") }
            let pair = [edge.from, edge.to].sorted()
            for other in labels[pair] ?? [] { Guard.must(hypot(other.x - r.labelPoint.x, other.y - r.labelPoint.y) > 12, "\(what) labels between \(pair) collide") }
            labels[pair, default: []].append(r.labelPoint)
        }
        return result
    }

    private static func crosses(_ route: BoardEdgeRoute?, _ frame: CGRect?) -> Bool {
        guard let r = route, let frame else { return true }
        let curve = Curve(start: r.start, c1: r.control1, c2: r.control2, end: r.end)
        return (0...100).contains { frame.contains(curve.at(CGFloat($0) / 100)) }
    }

    private static func checkLayout() {
        func boxes(_ names: String) -> [BoardNode] { names.map { BoardNode(id: String($0), label: "Node \($0)") } }
        func links(_ pairs: String...) -> [BoardEdge] { pairs.enumerated().map { BoardEdge(id: "\($0.element)#\($0.offset)", from: String($0.element.prefix(1)), to: String($0.element.suffix(1))) } }

        let blank = layout(nodes: [], edges: [], mode: .auto)
        Guard.must(blank.contentBounds == .zero && blank.nodeFrames.isEmpty, "an empty whiteboard has no size")
        for mode in BoardLayoutMode.allCases {
            _ = verify(boxes("A"), [], mode, "single")
            _ = verify(boxes("ABCDEFG"), [], mode, "loose")
            _ = verify(boxes("ABC"), links("AB", "BC", "CA"), mode, "cycle")
            _ = verify(boxes("AB"), links("AA", "AA", "AB"), mode, "self-loops")
            _ = verify(boxes("AB"), links("AB", "BA"), mode, "both ways")
            _ = verify(boxes("ABC"), links("AB", "AB", "AB", "BA", "AC", "CA", "BC"), mode, "parallel")
            _ = verify(boxes("ABCDEFG"), links("AB", "AC", "AD", "BE", "CE", "DE", "EF", "FG", "GA", "AG"), mode, "diamond")
        }

        let chain = verify(boxes("ABC"), links("AB", "BC", "AC", "CA"), .flowLR, "chain")
        func midX(_ id: String) -> CGFloat { chain.nodeFrames[id]?.midX ?? 0 }
        Guard.must(midX("A") < midX("B") && midX("B") < midX("C"), "whiteboard flows left to right")
        for id in ["AC#2", "CA#3"] { Guard.must(!crosses(chain.edgeRoutes[id], chain.nodeFrames["B"]), "whiteboard \(id) should go around B") }
        for shape in NodeShape.allCases where shape != .group {
            let pair = [BoardNode(id: "A", label: "Is it cached already?", shape: shape), BoardNode(id: "B", label: "B", shape: shape)]
            for mode in [BoardLayoutMode.flowLR, .flowTB, .grid] {
                let r = verify(pair, links("AB", "BA"), mode, "two \(shape)s"), whole = (r.nodeFrames["A"] ?? .zero).union(r.nodeFrames["B"] ?? .zero).insetBy(dx: -12, dy: -12)
                Guard.must(r.edgeRoutes.values.allSatisfy { whole.contains($0.labelPoint) }, "whiteboard neighbours (\(shape), \(mode.rawValue)) should be joined directly")
            }
        }
        let ring = verify(boxes("ABC"), links("AB", "BC", "CA"), .flowLR, "ring"), back = ring.edgeRoutes["CA#2"], b = ring.nodeFrames["B"]
        Guard.must(back?.isBackEdge == true && ring.edgeRoutes["AB#0"]?.isBackEdge == false, "whiteboard knows a back edge")
        Guard.must(!crosses(back, b) && (back?.labelPoint.y ?? 0) < (b?.minY ?? 0), "whiteboard back edge goes over the top")
        let tall = verify(boxes("ABC"), links("AB", "BC", "CA"), .flowTB, "ring"), right = tall.edgeRoutes["CA#2"]
        Guard.must((tall.nodeFrames["A"]?.maxY ?? 0) < (tall.nodeFrames["B"]?.minY ?? 0), "whiteboard flows down")
        Guard.must(!crosses(right, tall.nodeFrames["B"]) && (right?.labelPoint.x ?? 0) > (tall.nodeFrames["B"]?.maxX ?? 0), "whiteboard back edge goes round the right")
        Guard.must(layout(nodes: boxes("ABCD"), edges: [], mode: .auto).resolvedMode == .grid, "whiteboard with no edges is a grid")
        Guard.must(layout(nodes: boxes("ABC"), edges: links("AB", "BC"), mode: .auto).resolvedMode == .flowLR, "a short whiteboard goes across")
        Guard.must(layout(nodes: boxes("ABCDEFG"), edges: links("AB", "BC", "CD", "DE", "EF", "FG"), mode: .auto).resolvedMode == .flowTB, "a long whiteboard goes down")

        var hinted = boxes("ABCD")
        hinted[0].row = 5; hinted[0].col = 9; hinted[1].row = 5; hinted[1].col = 2; hinted[2].row = .max; hinted[2].col = .min; hinted[3].row = 5; hinted[3].col = 9
        for mode in BoardLayoutMode.allCases {
            let r = verify(hinted, links("AB", "CD"), mode, "hints")
            Guard.must((r.nodeFrames["B"]?.midX ?? 0) < (r.nodeFrames["A"]?.midX ?? 0), "whiteboard \(mode.rawValue) should follow column hints")
        }

        // Groups: several, one empty, one nested, a loop of groups, and a group that isn't there.
        var compound = [BoardNode(id: "1", label: "Clients", shape: .group), BoardNode(id: "2", label: "A group with quite a long name for one node", shape: .group, badge: "beta"),
                        BoardNode(id: "3", label: "Nothing here", shape: .group), BoardNode(id: "4", label: "Nested", shape: .group, group: "1")]
        let homes: [String: String] = ["A": "1", "B": "1", "C": "2", "D": "4", "E": "4", "G": "nowhere", "H": "F"]
        for var node in boxes("ABCDEFGH") { node.group = homes[node.id]; compound.append(node) }
        let wires = links("AB", "BC", "DE", "EA", "CF", "FA", "GH", "12", "21", "A1", "1D", "3A", "BB", "44")
        for mode in BoardLayoutMode.allCases {
            let r = verify(compound, wires, mode, "groups")
            Guard.must(r.groupFrames["3"]?.size == emptyGroup, "whiteboard empty group size")
            Guard.must((r.groupFrames["2"]?.width ?? 0) >= nodeSize(compound[1]).width, "whiteboard group should fit its header")
        }
        let tangled = [BoardNode(id: "1", label: "One", shape: .group, group: "2"), BoardNode(id: "2", label: "Two", shape: .group, group: "1"), BoardNode(id: "A", label: "A", group: "1"), BoardNode(id: "3", label: "Me", shape: .group, group: "3")]
        for mode in BoardLayoutMode.allCases { _ = verify(tangled, links("A2", "2A", "13", "33"), mode, "tangled groups") }

        // Many made-up boards, the same ones every run.
        var seed: UInt64 = 0x2545F491
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let shapes = NodeShape.allCases.filter { $0 != .group }
        for round in 0..<60 {
            let count = 2 + roll(22), groups = roll(5)
            var nodes: [BoardNode] = (0..<groups).map { BoardNode(id: "g\($0)", label: "Group \($0)", shape: .group, group: roll(3) == 0 ? "g\(roll(groups))" : nil) }
            for i in 0..<count {
                var node = BoardNode(id: "n\(i)", label: String(repeating: "word ", count: 1 + roll(9)))
                node.shape = shapes[roll(shapes.count)]
                if roll(3) == 0 { node.subtitle = "Something smaller" }
                if roll(5) == 0 { node.badge = "new" }
                if roll(4) == 0 { node.code = "a = 1\nb = 2" }
                if roll(2) == 0 { node.group = "g\(roll(5))" }
                if roll(8) == 0 { node.row = roll(4) }
                if roll(8) == 0 { node.col = roll(4) }
                nodes.append(node)
            }
            let edges = (0..<roll(30)).map { BoardEdge(id: "e\($0)", from: nodes[roll(nodes.count)].id, to: nodes[roll(nodes.count)].id, label: roll(3) == 0 ? "sends data" : nil) }
            _ = verify(nodes, edges, BoardLayoutMode.allCases[round % 4], "random \(round)")
        }
    }
}
