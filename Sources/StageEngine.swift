import CoreGraphics
import Foundation

/// Turns the model's stage calls into decks and replays their steps.
/// Everything here is a pure function of its input, so the same steps always give the same picture.
enum StageEngine {
    // MARK: - Limits

    private static let maxSteps = 20, maxItems = 80, maxParts = 40
    /// Far beyond the 1000 × 620 stage, yet small enough that sums and doublings stay finite.
    private static let maxMagnitude = 1_000_000.0

    // MARK: - Parsing

    static func parse(_ args: [String: Any]) throws -> StageCommand {
        let action = text(args["action"], 40)?.lowercased() ?? "open"
        switch action {
        case "clear": return .clear
        case "close": return .close
        case "open", "append": break
        default: throw Screen.Problem(message: "“\(action)” isn’t a stage action. Use open, append, clear or close.")
        }
        let title = text(args["title"], 120)
        let raw = try objects(args["steps"], "steps")
        guard !raw.isEmpty else { throw Screen.Problem(message: "The stage needs at least one step to \(action).") }
        let steps = try parseSteps(Array(raw.prefix(maxSteps)))
        if action == "append" { return .append(title: title, steps: steps) }
        return .open(StageDeck(title: title ?? "Explanation", dimBackdrop: flag(args["dim_backdrop"]) ?? true, steps: steps))
    }

    private static func parseSteps(_ raw: [[String: Any]]) throws -> [StageStep] {
        // Anything that names itself keeps its name, so made-up names have to steer around all of those.
        var takenItems = Set<String>(), namedParts: [String: Set<String>] = [:]
        for step in raw {
            for item in try objects(step["add"], "add") { if let id = identifier(item["id"]) { takenItems.insert(id) } }
            for entry in try objects(step["add_parts"], "add_parts") {
                guard let scene = sceneID(entry), let id = identifier(try partFields(entry, "add_parts")["id"]) else { continue }
                namedParts[scene, default: []].insert(id)
            }
        }

        var steps: [StageStep] = [], itemIDs = Set<String>(), takenParts = namedParts
        for (s, step) in raw.enumerated() {
            let place = "Step \(s + 1)"
            var out = StageStep(title: text(step["title"], 120), say: text(step["say"], 600) ?? "")
            for (i, fields) in try objects(step["add"], "add").enumerated() {
                let id = identifier(fields["id"]) ?? freeName("item_s\(s)_\(i)", &takenItems)
                var parts = namedParts[id] ?? []
                let item = try parseItem(fields, id: id, takenParts: &parts, place)
                guard itemIDs.contains(id) || itemIDs.count < maxItems else { continue }
                itemIDs.insert(id)
                takenParts[id] = parts
                out.add.append(item)
            }
            for (i, entry) in try objects(step["add_parts"], "add_parts").enumerated() {
                guard let scene = sceneID(entry) else {
                    throw Screen.Problem(message: "\(place): every entry in add_parts needs a scene_id.")
                }
                let part = parsePart(try partFields(entry, place), index: i, taken: &takenParts[scene, default: []])
                out.addParts.append(Stage3DPartAddition(sceneID: scene, part: part))
            }
            out.animate = try objects(step["animate"], "animate").map { try parseAnimation($0, place) }
            out.remove = strings(step["remove"])
            out.highlight = strings(step["highlight"])
            steps.append(out)
        }
        return steps
    }

    private static func kind(_ value: Any?) -> StageItemKind? {
        switch keyword(value) {
        case "circle", "ellipse": .circle
        case "rect", "rectangle", "box": .rect
        case "polygon", "poly": .polygon
        case "path", "curve", "line", "wave": .path
        case "axes", "grid", "chart": .axes
        case "arrow", "pointer", "connector": .arrow
        case "label", "text", "title": .label
        case "symbol", "icon": .symbol
        case "scene3d", "3d", "model3d", "scene": .scene3d
        default: nil
        }
    }

    private static func parseItem(
        _ d: [String: Any], id: String, takenParts: inout Set<String>, _ place: String
    ) throws -> StageItem {
        guard let kind = read(d, "kind", "type", as: kind) else {
            let names = StageItemKind.allCases.map(\.rawValue).joined(separator: ", ")
            guard let given = read(d, "kind", "type", as: { text($0, 40) }) else {
                throw Screen.Problem(message: "\(place): item “\(id)” needs a kind. Use one of \(names).")
            }
            throw Screen.Problem(message: "\(place): “\(given)” isn’t a kind of stage item. Use one of \(names).")
        }
        var item = StageItem(id: id, kind: kind)

        // Styling
        item.rotation = read(d, "rotation", "rot", as: number) ?? 0
        item.scale = number(d["scale"]) ?? 1
        item.opacity = unit(d["opacity"]) ?? 1
        item.zIndex = read(d, "z_index", "zIndex", "z", as: number) ?? 0
        item.color = choice(d["color"])
        item.fillOpacity = unit(d["fill_opacity"])
        item.strokeWidth = length(d["stroke_width"])
        item.cornerRadius = length(d["corner_radius"])
        item.dashed = flag(d["dashed"]) ?? false
        item.glow = flag(d["glow"]) ?? false

        // Content
        item.text = read(d, "text", "label", as: { text($0, 300) })
        item.subtitle = read(d, "subtitle", "sub", as: { text($0, 300) })
        item.labelSize = choice(d["label_size"]) ?? .medium
        item.pill = flag(d["pill"]) ?? true
        item.symbol = read(d, "symbol", "icon", as: { text($0, 120) })

        // Ends and anchors. A name where a point belongs means the thing with that name.
        item.from = point(d["from"])
        item.to = point(d["to"])
        item.fromID = read(d, "from_id", "fromID", as: identifier) ?? identifier(d["from"] as? String)
        item.toID = read(d, "to_id", "toID", as: identifier) ?? identifier(d["to"] as? String)
        item.anchorID = read(d, "anchor_id", "anchorID", as: identifier)
        item.offset = point(d["offset"]) ?? .zero
        item.curve = number(d["curve"]) ?? 0
        item.bidirectional = flag(d["bidirectional"]) ?? false
        item.flow = flag(d["flow"]) ?? false

        // Outline
        item.points = points(d["points"]) ?? []
        if kind == .path, item.points.isEmpty, let from = item.from, let to = item.to { item.points = [from, to] }
        item.smooth = flag(d["smooth"]) ?? true
        item.closed = flag(d["closed"]) ?? (kind == .polygon)

        // Place and size. For paths and polygons with points, the points' bounds center wins so shifts stay exact.
        let at = read(d, "at", "position", "pos", as: point)
        let middle = kind == .path || kind == .polygon ? boundingCenter(item.points) : nil
        if let middle {
            item.x = Double(middle.x)
            item.y = Double(middle.y)
        } else {
            if let x = number(d["x"]) ?? at.map({ Double($0.x) }) { item.x = x }
            if let y = number(d["y"]) ?? at.map({ Double($0.y) }) { item.y = y }
        }
        let across = read(d, "radius", "r", as: length).map { $0 * 2 }
        if let width = read(d, "width", "w", as: length) ?? across { item.width = width }
        if let height = read(d, "height", "h", as: length) ?? across { item.height = height }

        // Axes
        item.xLabel = text(d["x_label"], 120)
        item.yLabel = text(d["y_label"], 120)
        item.showGrid = flag(d["show_grid"]) ?? true
        item.axesOrigin = choice(d["axes_origin"]) ?? .bottomLeft

        item.motion = try parseMotion(d["motion"], place) ?? StageMotion.none
        if kind == .scene3d { item.scene3D = try parseScene(d, taken: &takenParts) }
        return item
    }

    /// An unknown kind of motion is ignored. `nil` means no motion was given, which is not the same as asking for none.
    private static func parseMotion(_ value: Any?, _ place: String) throws -> StageMotion? {
        let d = value as? [String: Any] ?? [:]
        let speed = number(d["speed"])
        switch keyword(value) ?? read(d, "type", "kind", as: keyword) {
        case "none":
            return StageMotion.none
        case "spin":
            return .spin(speed: speed ?? 45)
        case "orbit":
            return .orbit(
                center: point(d["center"]), aroundID: read(d, "around_id", "aroundID", "around", as: identifier),
                radius: length(d["radius"]) ?? 80, speed: speed ?? 40, phase: number(d["phase"]) ?? 0)
        case "pulse":
            return .pulse(amount: number(d["amount"]) ?? 0.12, speed: speed ?? 1.5)
        case "bob":
            return .bob(amplitude: number(d["amplitude"]) ?? 10, speed: speed ?? 0.8)
        case "along":
            guard let path = read(d, "path_id", "pathID", "path", as: identifier) else {
                throw Screen.Problem(message: "\(place): an “along” motion needs the path_id of the path to follow.")
            }
            return .along(pathID: path, speed: speed ?? 0.25, loop: flag(d["loop"]) ?? true)
        default:
            return nil
        }
    }

    private static func parseScene(_ d: [String: Any], taken: inout Set<String>) throws -> Stage3DSceneConfig {
        var scene = Stage3DSceneConfig()
        if let angles = cameraAngles(d["camera_angles"]) { scene.cameraAngles = angles }
        scene.cameraDistance = distance(d["camera_distance"])
        if let spin = autoSpin(d["auto_spin"]) { scene.autoSpin = spin }
        let raw = try objects(d["parts"], "parts")
        for fields in raw { if let id = identifier(fields["id"]) { taken.insert(id) } }
        for (i, fields) in raw.enumerated() { place(parsePart(fields, index: i, taken: &taken), in: &scene) }
        return scene
    }

    /// An unknown shape is only a matter of looks, so it falls back to a sphere instead of failing the call.
    private static func shape(_ value: Any?) -> Stage3DShape? {
        guard let word = keyword(value) else { return nil }
        switch word {
        case "arrow": return .arrow3d
        case "axes": return .axes3d
        case "cube": return .box
        case "tube", "donut": return .torus
        default: return Stage3DShape(rawValue: word)
        }
    }

    private static func parsePart(_ d: [String: Any], index: Int, taken: inout Set<String>) -> Stage3DPart {
        var id = identifier(d["id"]) ?? ""
        if id.isEmpty {
            var n = index
            while taken.contains("part_\(n)") { n += 1 }
            id = "part_\(n)"
        }
        taken.insert(id)
        var part = Stage3DPart(id: id)
        part.shape = read(d, "shape", "kind", "type", as: shape) ?? .sphere
        part.position = read(d, "position", "pos", as: { vector($0) }) ?? .zero
        part.rotation = read(d, "rotation", "rot", as: aroundY) ?? .zero
        part.scale = uniform(d["scale"]) ?? .one
        part.size = uniform(d["size"]) ?? .one
        if let radius = read(d, "radius", "r", as: length) { part.radius = radius }
        if let height = read(d, "height", "h", as: length) { part.height = height }
        if let pipe = read(d, "pipe_radius", "tube_radius", as: length) { part.pipeRadius = pipe }
        part.from = vector(d["from"])
        part.to = vector(d["to"])
        part.color = choice(d["color"]) ?? .accent
        part.opacity = unit(d["opacity"]) ?? 1
        if let metallic = unit(d["metallic"]) { part.metallic = metallic }
        if let roughness = unit(d["roughness"]) { part.roughness = roughness }
        part.glow = flag(d["glow"]) ?? false
        part.texture = choice(d["texture"]) ?? Stage3DTexture.none
        part.spin = aroundY(d["spin"])
        if let o = d["orbit"] as? [String: Any] {
            var orbit = Stage3DOrbit()
            if let center = vector(o["center"]) { orbit.center = center }
            if let radius = length(o["radius"]) { orbit.radius = radius }
            if let speed = number(o["speed"]) { orbit.speed = speed }
            if let tilt = number(o["tilt"]) { orbit.tilt = tilt }
            part.orbit = orbit
        }
        return part
    }

    private static func sceneID(_ entry: [String: Any]) -> String? {
        read(entry, "scene_id", "sceneID", "scene", as: identifier)
    }

    /// A part can sit under `part` or be written straight into the entry, next to its scene_id.
    private static func partFields(_ entry: [String: Any], _ place: String) throws -> [String: Any] {
        guard let nested = entry["part"], !(nested is NSNull) else { return entry }
        guard let part = nested as? [String: Any] else { throw Screen.Problem(message: "\(place): part must be an object.") }
        return entry.merging(part) { $1 }
    }

    private static func parseAnimation(_ d: [String: Any], _ place: String) throws -> StageAnimation {
        guard let target = identifier(d["target"]) else {
            throw Screen.Problem(message: "\(place): every entry in animate needs a target.")
        }
        let isPart = target.contains(".")
        var a = StageAnimation(target: target)
        if let duration = number(d["duration"]) { a.duration = min(max(duration, 0.1), 5) }
        let at = isPart ? nil : read(d, "at", "position", "pos", as: point)
        a.x = number(d["x"]) ?? at.map { Double($0.x) }
        a.y = number(d["y"]) ?? at.map { Double($0.y) }
        a.dx = number(d["dx"])
        a.dy = number(d["dy"])
        let across = read(d, "radius", "r", as: length).map { $0 * 2 }
        a.width = read(d, "width", "w", as: length) ?? across
        a.height = read(d, "height", "h", as: length) ?? across
        a.opacity = unit(d["opacity"])
        a.color = choice(d["color"])
        a.text = read(d, "text", "label", as: { text($0, 300) })
        a.subtitle = read(d, "subtitle", "sub", as: { text($0, 300) })
        a.points = points(d["points"])
        a.motion = try parseMotion(d["motion"], place)
        a.glow = flag(d["glow"])

        // On a 3D part, plain rotation and scale can only mean the 3D ones.
        a.position3D = read(d, "position3d", "position", "pos", as: { vector($0) })
        a.rotation3D = aroundY(d["rotation3d"])
        a.scale3D = uniform(d["scale3d"])
        if isPart {
            a.rotation3D = a.rotation3D ?? read(d, "rotation", "rot", as: aroundY)
            a.scale3D = a.scale3D ?? uniform(d["scale"])
        } else {
            a.rotation = read(d, "rotation", "rot", as: number)
            a.rotation3D = a.rotation3D ?? read(d, "rotation", "rot", as: { vector($0) })
            a.scale = number(d["scale"])
        }
        a.spin3D = read(d, "spin3d", "spin", as: aroundY)
        a.cameraAngles = cameraAngles(d["camera_angles"])
        a.cameraDistance = distance(d["camera_distance"])
        a.autoSpin = autoSpin(d["auto_spin"])
        return a
    }

    // MARK: - Reading values

    /// The first of `keys` that holds something usable.
    private static func read<T>(_ d: [String: Any], _ keys: String..., as parse: (Any?) -> T?) -> T? {
        for key in keys { if let value = parse(d[key]) { return value } }
        return nil
    }

    private static func freeName(_ base: String, _ taken: inout Set<String>) -> String {
        var name = base, suffix = 2
        while taken.contains(name) {
            name = "\(base)_\(suffix)"
            suffix += 1
        }
        taken.insert(name)
        return name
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

    private static func identifier(_ value: Any?) -> String? { text(value, .max) }

    /// A word from a fixed vocabulary, so “Scene_3D” and “scene3d” read the same.
    private static func keyword(_ value: Any?) -> String? {
        (value as? String).flatMap { text($0, 40) }?.lowercased().filter { !"_- ".contains($0) }
    }

    private static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap(identifier) }
        return identifier(value).map { [$0] } ?? []
    }

    /// An unknown color, size or texture is only a matter of looks, so it falls back instead of failing the call.
    private static func choice<T: RawRepresentable>(_ value: Any?) -> T? where T.RawValue == String {
        text(value, 40).flatMap { T(rawValue: $0.lowercased()) }
    }

    /// NaN and infinity never get past here, and everything else is kept to a size that can't overflow later.
    private static func number(_ value: Any?) -> Double? {
        var result: Double?
        if let s = value as? String {
            result = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            result = n.doubleValue
        }
        guard let result, result.isFinite else { return nil }
        return min(max(result, -maxMagnitude), maxMagnitude)
    }

    private static func unit(_ value: Any?) -> Double? { number(value).map { min(max($0, 0), 1) } }
    private static func length(_ value: Any?) -> Double? { number(value).map { max($0, 0) } }
    private static func distance(_ value: Any?) -> Double? { number(value).flatMap { $0 > 0 ? $0 : nil } }

    private static func flag(_ value: Any?) -> Bool? {
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        guard let n = value as? NSNumber, n == 0 || n == 1 else { return nil }
        return n.boolValue
    }

    /// Either `[x, y]` or `{x, y}`.
    private static func point(_ value: Any?) -> CGPoint? {
        if let d = value as? [String: Any] {
            guard let x = number(d["x"]), let y = number(d["y"]) else { return nil }
            return CGPoint(x: x, y: y)
        }
        guard let list = value as? [Any], list.count >= 2, let x = number(list[0]), let y = number(list[1]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func points(_ value: Any?) -> [CGPoint]? {
        (value as? [Any])?.compactMap(point)
    }

    private static func boundingCenter(_ points: [CGPoint]) -> CGPoint? {
        guard let first = points.first else { return nil }
        var low = first, high = first
        for p in points {
            low = CGPoint(x: min(low.x, p.x), y: min(low.y, p.y))
            high = CGPoint(x: max(high.x, p.x), y: max(high.y, p.y))
        }
        return CGPoint(x: (low.x + high.x) / 2, y: (low.y + high.y) / 2)
    }

    /// Either `[x, y, z]` or `{x, y, z}`. A missing axis takes `fill`; one that isn't a real number spoils the whole vector.
    private static func vector(_ value: Any?, fill: Double = 0) -> StageVec3? {
        let axes: [Any?]
        if let d = value as? [String: Any] {
            axes = [d["x"], d["y"], d["z"]]
            guard axes.contains(where: { $0 != nil }) else { return nil }
        } else if let list = value as? [Any], list.count >= 2 {
            axes = [list[0], list[1], list.count > 2 ? list[2] : nil]
        } else {
            return nil
        }
        let numbers = axes.compactMap { $0 == nil ? fill : number($0) }
        return numbers.count == 3 ? StageVec3(x: numbers[0], y: numbers[1], z: numbers[2]) : nil
    }

    /// A single number applies to every axis.
    private static func uniform(_ value: Any?) -> StageVec3? {
        number(value).map { StageVec3(x: $0, y: $0, z: $0) } ?? vector(value, fill: 1)
    }

    /// A single number turns around the upright axis.
    private static func aroundY(_ value: Any?) -> StageVec3? {
        number(value).map { StageVec3(x: 0, y: $0, z: 0) } ?? vector(value)
    }

    private static func cameraAngles(_ value: Any?) -> [Double]? {
        point(value).map { [Double($0.x), Double($0.y)] }
    }

    private static func autoSpin(_ value: Any?) -> Double? {
        number(value) ?? flag(value).map { $0 ? 14 : 0 }
    }

    // MARK: - Replay

    static func snapshot(steps: [StageStep], upTo index: Int) -> StageSnapshot {
        guard !steps.isEmpty else { return .empty }
        let current = min(max(index, 0), steps.count - 1)
        var items: [StageItem] = []
        var new = Set<String>(), animated = Set<String>(), newParts: [String: Set<String>] = [:]

        for step in steps[0...current] {
            let before = Set(items.map(\.id))
            new = []
            animated = []
            newParts = [:]

            for item in step.add {
                if let at = items.firstIndex(where: { $0.id == item.id }) { items[at] = item } else { items.append(item) }
                if !before.contains(item.id) { new.insert(item.id) }
            }
            for addition in step.addParts {
                guard let at = sceneIndex(addition.sceneID, in: items), place(addition.part, in: &items[at].scene3D!) else { continue }
                newParts[addition.sceneID, default: []].insert(addition.part.id)
            }
            for animation in step.animate {
                if let (at, part) = partIndex(animation.target, in: items) {
                    apply(animation, to: &items[at].scene3D!.parts[part])
                    animated.insert(items[at].id)
                } else if let at = items.firstIndex(where: { $0.id == animation.target }) {
                    apply(animation, to: &items[at])
                    animated.insert(animation.target)
                }
            }

            var gone = Set<String>()
            for ref in step.remove {
                if let (at, part) = partIndex(ref, in: items) {
                    let removed = items[at].scene3D!.parts.remove(at: part).id, scene = items[at].id
                    newParts[scene]?.remove(removed)
                    if newParts[scene]?.isEmpty == true { newParts[scene] = nil }
                } else if items.contains(where: { $0.id == ref }) {
                    gone.insert(ref)
                }
            }
            guard !gone.isEmpty else { continue }
            // An arrow or label has nothing to hold on to once its anchor goes, and neither does a label on that arrow.
            var count = 0
            while count != gone.count {
                count = gone.count
                for item in items where item.kind == .arrow || item.kind == .label {
                    let anchors = [item.fromID, item.toID, item.anchorID].compactMap { $0 }
                    if anchors.contains(where: { gone.contains($0) || gone.contains(split($0)?.scene ?? $0) }) { gone.insert(item.id) }
                }
            }
            items.removeAll { gone.contains($0.id) }
            new.subtract(gone)
            animated.subtract(gone)
            for id in gone { newParts[id] = nil }
        }

        var lit = Set<String>(), litParts: [String: Set<String>] = [:]
        for ref in steps[current].highlight {
            if let (at, part) = partIndex(ref, in: items) {
                litParts[items[at].id, default: []].insert(items[at].scene3D!.parts[part].id)
            } else if items.contains(where: { $0.id == ref }) {
                lit.insert(ref)
            }
        }
        return StageSnapshot(
            items: items, newItemIDs: new, animatedItemIDs: animated, highlightedItemIDs: lit,
            highlighted3DParts: litParts, new3DPartIDs: newParts,
            animationDuration: steps[current].animate.map(\.duration).max() ?? 0.75)
    }

    /// Splits “scene.part” at its first dot.
    private static func split(_ ref: String) -> (scene: String, part: String)? {
        guard let dot = ref.firstIndex(of: ".") else { return nil }
        return (String(ref[..<dot]), String(ref[ref.index(after: dot)...]))
    }

    private static func sceneIndex(_ id: String, in items: [StageItem]) -> Int? {
        items.firstIndex { $0.id == id && $0.kind == .scene3d && $0.scene3D != nil }
    }

    /// Where a “scene.part” reference leads, if both ends of it exist.
    private static func partIndex(_ ref: String, in items: [StageItem]) -> (item: Int, part: Int)? {
        guard let (scene, part) = split(ref), let at = sceneIndex(scene, in: items),
              let found = items[at].scene3D?.parts.firstIndex(where: { $0.id == part }) else { return nil }
        return (at, found)
    }

    /// Adds a part, or swaps out the one with its name. Returns false when the scene is full.
    @discardableResult
    private static func place(_ part: Stage3DPart, in scene: inout Stage3DSceneConfig) -> Bool {
        if let at = scene.parts.firstIndex(where: { $0.id == part.id }) {
            scene.parts[at] = part
        } else if scene.parts.count < maxParts {
            scene.parts.append(part)
        } else {
            return false
        }
        return true
    }

    private static func apply(_ a: StageAnimation, to item: inout StageItem) {
        if item.kind == .scene3d {
            if let v = a.cameraAngles { item.scene3D?.cameraAngles = v }
            if let v = a.cameraDistance { item.scene3D?.cameraDistance = v }
            if let v = a.autoSpin { item.scene3D?.autoSpin = v }
        }
        if let v = a.x { item.x = v }
        if let v = a.y { item.y = v }
        if let v = a.dx { item.x += v }
        if let v = a.dy { item.y += v }
        if let v = a.width { item.width = v }
        if let v = a.height { item.height = v }
        if let v = a.rotation { item.rotation = v }
        if let v = a.scale { item.scale = v }
        if let v = a.opacity { item.opacity = v }
        if let v = a.color { item.color = v }
        if let v = a.text { item.text = v }
        if let v = a.subtitle { item.subtitle = v }
        if let v = a.points {
            item.points = v
            if a.x == nil && a.y == nil && a.dx == nil && a.dy == nil, let middle = boundingCenter(v) {
                item.x = Double(middle.x)
                item.y = Double(middle.y)
            }
        }
        if let v = a.motion { item.motion = v }
        if let v = a.glow { item.glow = v }
    }

    private static func apply(_ a: StageAnimation, to part: inout Stage3DPart) {
        if let v = a.position3D { part.position = v }
        if let v = a.rotation3D { part.rotation = v }
        if let v = a.scale3D { part.scale = v }
        if let v = a.opacity { part.opacity = v }
        if let v = a.color { part.color = v }
        if let v = a.glow { part.glow = v }
        if let v = a.spin3D { part.spin = v }
    }

    // MARK: - 3D attachment

    /// Whether an arrow or label hangs on something inside a 3D scene, so it has to follow that scene's projection.
    static func is3DAttached(_ item: StageItem, in items: [StageItem]) -> Bool {
        let scenes = Set(items.filter { $0.kind == .scene3d }.map(\.id))
        func refs3D(_ ref: String?) -> Bool {
            guard let ref, !ref.isEmpty else { return false }
            return scenes.contains(ref) || split(ref).map { scenes.contains($0.scene) } == true
        }
        switch item.kind {
        case .arrow:
            return refs3D(item.fromID) || refs3D(item.toID)
        case .label:
            if refs3D(item.anchorID) { return true }
            guard let anchorID = item.anchorID,
                  let arrow = items.first(where: { $0.id == anchorID && $0.kind == .arrow }) else { return false }
            return refs3D(arrow.fromID) || refs3D(arrow.toID)
        default:
            return false
        }
    }
}

// MARK: - Checks

extension StageEngine {
    static func check() {
        checkCommands()
        checkItems()
        checkMotion()
        checkScenes()
        checkAnimations()
        checkBadNumbers()
        checkLimits()
        checkReplay()
        checkRemoval()
        checkAttachment()
        checkTransform()
    }

    private static func json(_ source: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(source.utf8))) as? [String: Any] ?? ["action": "unreadable JSON in a check"]
    }

    private static func deck(_ args: [String: Any], _ what: String) -> StageDeck {
        do {
            if case .open(let deck) = try parse(args) { return deck }
            Guard.must(false, "stage: \(what) should open a deck")
        } catch {
            Guard.must(false, "stage: \(what) should parse, got \(error)")
        }
        return StageDeck(title: "", steps: [])
    }

    private static func steps(_ source: String, _ what: String) -> [StageStep] {
        deck(json("{\"steps\": \(source)}"), what).steps
    }

    private static func item(_ fields: [String: Any], _ what: String) -> StageItem {
        let added = deck(["steps": [["add": [fields]]]], what).steps.first?.add ?? []
        Guard.must(added.count == 1, "stage: \(what) should add one item")
        return added[0]
    }

    private static func fails(_ args: [String: Any], _ what: String) {
        do {
            _ = try parse(args)
            Guard.must(false, "stage: \(what) should be refused")
        } catch {
            Guard.must((error as? Screen.Problem)?.message.isEmpty == false, "stage: \(what) should explain itself")
        }
    }

    private static func checkCommands() {
        let one: [[String: Any]] = [["say": "Hi"]]
        let plain = deck(["steps": one], "a call without an action")
        Guard.must(plain == StageDeck(title: "Explanation", dimBackdrop: true, steps: [StageStep(say: "Hi")]), "stage: open defaults, got \(plain)")
        let named = deck(["action": " OPEN ", "title": "  Orbits ", "dim_backdrop": false, "steps": one], "open")
        Guard.must(named.title == "Orbits" && !named.dimBackdrop, "stage: open should read title and dim_backdrop")
        Guard.must((try? parse(["action": "append", "steps": one])) == .append(title: nil, steps: [StageStep(say: "Hi")]), "stage: append without a title")
        Guard.must((try? parse(["action": "append", "title": "More", "steps": one])) == .append(title: "More", steps: [StageStep(say: "Hi")]), "stage: append with a title")
        Guard.must((try? parse(["action": "clear"])) == .clear, "stage: clear")
        Guard.must((try? parse(["action": "Close"])) == .close, "stage: close")

        fails(["action": "explode", "steps": one], "an unknown action")
        for action in ["open", "append"] {
            fails(["action": action], "\(action) without steps")
            fails(["action": action, "steps": [[String: Any]]()], "\(action) with no steps in the list")
            fails(["action": action, "steps": "one"], "\(action) with steps that aren't a list")
        }
        fails(["steps": [["add": "circle"]]], "add that isn't a list")
        fails(["steps": [["add": [["kind": "blob"]]]]], "an unknown kind")
        fails(["steps": [["add": [["id": "a"]]]]], "an item without a kind")
        fails(["steps": [["add_parts": [["shape": "box"]]]]], "a part without a scene")
        fails(["steps": [["add_parts": [["scene_id": "s", "part": 3]]]]], "a part that isn't an object")
        fails(["steps": [["animate": [["x": 3]]]]], "an animation without a target")
    }

    private static func checkItems() {
        let kinds: [(StageItemKind, [String])] = [
            (.circle, ["circle", "ellipse"]), (.rect, ["rect", "rectangle", "box"]), (.polygon, ["polygon", "poly"]),
            (.path, ["path", "curve", "line", "wave"]), (.axes, ["axes", "grid", "chart"]),
            (.arrow, ["arrow", "pointer", "connector"]), (.label, ["label", "text", "title"]),
            (.symbol, ["symbol", "icon"]), (.scene3d, ["scene3d", "3d", "model3d", "scene"]),
        ]
        Guard.must(Set(kinds.map(\.0)) == Set(StageItemKind.allCases), "stage: every kind should be checked")
        for (kind, names) in kinds {
            for name in names {
                Guard.must(item(["kind": name], name).kind == kind, "stage: \(name) should be \(kind)")
                Guard.must(item(["type": name.uppercased()], name).kind == kind, "stage: type \(name) should be \(kind)")
            }
        }

        Guard.must(item(["kind": "circle"], "a bare circle") == StageItem(id: "item_s0_0", kind: .circle), "stage: a bare item should keep every default")
        let ball = item(["id": " Ball ", "kind": "circle", "at": [200, 150], "radius": 40, "rot": 15, "scale": 2, "opacity": 3, "z": 4], "a circle")
        Guard.must(ball.id == "Ball" && ball.x == 200 && ball.y == 150, "stage: id and at")
        Guard.must(ball.width == 80 && ball.height == 80, "stage: radius should set both sides")
        Guard.must(ball.rotation == 15 && ball.scale == 2 && ball.opacity == 1 && ball.zIndex == 4, "stage: rotation, scale, opacity and z")
        let box = item([
            "kind": "rect", "x": 10, "y": 20, "w": 300, "h": 90, "radius": 12, "color": "Teal", "fill_opacity": -1, "stroke_width": 3,
            "corner_radius": 8, "dashed": true, "glow": true, "z_index": -2, "label": "Cache", "sub": "Fast",
        ], "a box")
        Guard.must(box.x == 10 && box.y == 20 && box.width == 300 && box.height == 90, "stage: an explicit size should beat radius")
        Guard.must(box.color == .teal && box.fillOpacity == 0 && box.strokeWidth == 3 && box.cornerRadius == 8, "stage: styling")
        Guard.must(box.dashed && box.glow && box.zIndex == -2 && box.text == "Cache" && box.subtitle == "Fast", "stage: flags and text")
        Guard.must(item(["kind": "rect", "color": "mauve"], "an odd color").color == nil, "stage: an unknown color should be left out")

        let label = item(["kind": "text", "text": "E = mc²", "label_size": "title", "pill": false, "anchor_id": "ball", "offset": [0, -30]], "a label")
        Guard.must(label.text == "E = mc²" && label.labelSize == .title && !label.pill, "stage: label content")
        Guard.must(label.anchorID == "ball" && label.offset == CGPoint(x: 0, y: -30), "stage: label anchor")
        Guard.must(item(["kind": "icon", "icon": "bolt.fill"], "an icon").symbol == "bolt.fill", "stage: icon should name a symbol")

        let curve = item(["kind": "curve", "points": [[100, 100], [200, 300], ["x": 300, "y": 200]]], "a curve")
        Guard.must(curve.points == [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 300), CGPoint(x: 300, y: 200)], "stage: both ways to write a point")
        Guard.must(curve.x == 200 && curve.y == 200 && curve.smooth && !curve.closed, "stage: a path should sit in the middle of its points")
        let poly = item(["kind": "poly", "x": 999, "smooth": false, "points": [[0, 0], [10, 0], [10, 40]]], "a polygon")
        Guard.must(poly.closed && !poly.smooth && poly.x == 5 && poly.y == 20, "stage: polygon points center wins over explicit x")
        let line = item(["kind": "line", "from": [0, 0], "to": [100, 50]], "a line")
        Guard.must(line.points == [.zero, CGPoint(x: 100, y: 50)] && line.x == 50 && line.y == 25, "stage: a line can be given by its ends")

        let free = item(["kind": "arrow", "from": [1, 2], "to": ["x": 3, "y": 4], "curve": 0.3, "bidirectional": true, "flow": true], "an arrow")
        Guard.must(free.from == CGPoint(x: 1, y: 2) && free.to == CGPoint(x: 3, y: 4) && free.fromID == nil && free.toID == nil, "stage: arrow points")
        Guard.must(free.curve == 0.3 && free.bidirectional && free.flow, "stage: arrow options")
        let tied = item(["kind": "arrow", "from": "sun", "to": "earth.core"], "a tied arrow")
        Guard.must(tied.fromID == "sun" && tied.toID == "earth.core" && tied.from == nil && tied.to == nil, "stage: a name in from or to means an item")
        let ids = item(["kind": "arrow", "from_id": "a", "toID": "b"], "an arrow by id")
        Guard.must(ids.fromID == "a" && ids.toID == "b", "stage: from_id and toID")

        let axes = item(["kind": "axes", "x_label": "Time", "y_label": "Speed", "show_grid": false, "axes_origin": "center"], "axes")
        Guard.must(axes.xLabel == "Time" && axes.yLabel == "Speed" && !axes.showGrid && axes.axesOrigin == .center, "stage: axes")

        let auto = steps("""
        [{"add": [{"kind": "circle"}, {"kind": "rect", "id": "  "}]},
         {"add": [{"kind": "circle"}, {"kind": "circle", "id": "item_s0_1"}]}]
        """, "made-up names")
        Guard.must(auto.map { $0.add.map(\.id) } == [["item_s0_0", "item_s0_1_2"], ["item_s1_0", "item_s0_1"]], "stage: made-up names should avoid given ones")
    }

    private static func checkMotion() {
        func motion(_ value: Any) -> StageMotion { item(["kind": "circle", "motion": value], "motion \(value)").motion }
        Guard.must(motion(["type": "spin"]) == .spin(speed: 45), "stage: spin")
        Guard.must(motion(["type": "orbit"]) == .orbit(center: nil, aroundID: nil, radius: 80, speed: 40, phase: 0), "stage: orbit defaults")
        Guard.must(
            motion(["kind": "orbit", "center": [5, 6], "around": "sun", "radius": 120, "speed": -20, "phase": 90])
                == .orbit(center: CGPoint(x: 5, y: 6), aroundID: "sun", radius: 120, speed: -20, phase: 90), "stage: orbit")
        Guard.must(motion(["type": "pulse"]) == .pulse(amount: 0.12, speed: 1.5), "stage: pulse")
        Guard.must(motion(["type": "bob"]) == .bob(amplitude: 10, speed: 0.8), "stage: bob")
        Guard.must(motion(["type": "along", "path_id": "p"]) == .along(pathID: "p", speed: 0.25, loop: true), "stage: along defaults")
        Guard.must(motion(["type": "along", "path": "p", "speed": 1, "loop": false]) == .along(pathID: "p", speed: 1, loop: false), "stage: along")
        Guard.must(motion(["type": "none"]) == StageMotion.none && motion(["type": "wiggle"]) == StageMotion.none, "stage: no motion")
        fails(["steps": [["add": [["kind": "circle", "motion": ["type": "along"]]]]]], "along without a path")
    }

    private static func checkScenes() {
        let bare = item(["kind": "3d"], "a bare scene")
        Guard.must(bare.scene3D == Stage3DSceneConfig(), "stage: scene defaults")
        Guard.must(item(["kind": "circle"], "a circle").scene3D == nil, "stage: only scenes should hold a scene")

        let parsed = steps("""
        [{"add": [{"id": "earth", "kind": "scene3d", "camera_angles": [10, 45], "camera_distance": 6, "auto_spin": 0, "parts": [
            {"id": "core", "shape": "sphere", "radius": 1, "color": "blue", "texture": "globe", "spin": 30, "metallic": 4, "roughness": 0.5,
             "orbit": {"center": [1, 0, 0], "radius": 3, "tilt": 12}},
            {"shape": "arrow", "from": [0, 0, 0], "to": [0, 2, 0], "glow": true},
            {"shape": "axes"},
            {"shape": "cube", "size": 2, "scale": [1, 2, 3], "pos": {"x": 1, "y": 2, "z": 3}, "rot": [0, 90, 0], "spin": [1, 2, 3]},
            {"shape": "donut", "r": 2, "tube_radius": 0.3, "h": 4, "opacity": 0.5},
            {"shape": "teapot"}
        ]}],
          "add_parts": [
            {"scene_id": "earth", "part": {"id": "moon", "shape": "sphere", "radius": 0.2}},
            {"scene_id": "earth", "id": "ring", "shape": "ring"},
            {"scene_id": "earth", "shape": "cone"}
        ]}]
        """, "a scene")
        let scene = parsed[0].add[0].scene3D!, parts = scene.parts
        Guard.must(scene.cameraAngles == [10, 45] && scene.cameraDistance == 6 && scene.autoSpin == 0, "stage: camera")
        Guard.must(parts.map(\.id) == ["core", "part_1", "part_2", "part_3", "part_4", "part_5"], "stage: part names, got \(parts.map(\.id))")
        Guard.must(parts.map(\.shape) == [.sphere, .arrow3d, .axes3d, .box, .torus, .sphere], "stage: part shapes")
        Guard.must(parts[0].orbit == Stage3DOrbit(center: StageVec3(x: 1, y: 0, z: 0), radius: 3, speed: 36, tilt: 12), "stage: part orbit")
        Guard.must(parts[0].spin == StageVec3(x: 0, y: 30, z: 0) && parts[0].texture == .globe && parts[0].color == .blue, "stage: part look")
        Guard.must(parts[0].metallic == 1 && parts[0].roughness == 0.5 && parts[0].radius == 1, "stage: part material")
        Guard.must(parts[1].from == .zero && parts[1].to == StageVec3(x: 0, y: 2, z: 0) && parts[1].glow, "stage: arrow part")
        Guard.must(parts[3].size == StageVec3(x: 2, y: 2, z: 2) && parts[3].scale == StageVec3(x: 1, y: 2, z: 3), "stage: part size")
        Guard.must(parts[3].position == StageVec3(x: 1, y: 2, z: 3) && parts[3].rotation == StageVec3(x: 0, y: 90, z: 0), "stage: part place")
        Guard.must(parts[3].spin == StageVec3(x: 1, y: 2, z: 3), "stage: part spin on every axis")
        Guard.must(parts[4].radius == 2 && parts[4].pipeRadius == 0.3 && parts[4].height == 4 && parts[4].opacity == 0.5, "stage: torus")
        Guard.must(parts[5] == Stage3DPart(id: "part_5"), "stage: an unknown shape should be a plain sphere")
        for shape in Stage3DShape.allCases {
            let made = item(["kind": "scene", "parts": [["shape": shape.rawValue]]], shape.rawValue)
            Guard.must(made.scene3D?.parts.first?.shape == shape, "stage: \(shape) should parse")
        }

        let added = parsed[0].addParts
        Guard.must(added.allSatisfy { $0.sceneID == "earth" } && added.map(\.part.shape) == [.sphere, .ring, .cone], "stage: add_parts")
        Guard.must(added.map(\.part.id) == ["moon", "ring", "part_6"], "stage: an added part shouldn't take a name in use, got \(added.map(\.part.id))")
    }

    private static func checkAnimations() {
        let all = steps("""
        [{"title": " Go ", "remove": ["a", "earth.core"], "highlight": "b", "animate": [
            {"target": "a", "duration": 9, "x": 1, "y": 2, "dx": 3, "dy": 4, "width": 5, "height": 6, "rotation": 7, "scale": 8, "opacity": 9,
             "color": "red", "text": "T", "subtitle": "S", "points": [[1, 1], [2, 2]], "motion": {"type": "none"}, "glow": true},
            {"target": "earth.core", "duration": 0, "position": [1, 2, 3], "rotation": [0, 90, 0], "scale": 2, "spin": 60, "color": "nope"},
            {"target": "earth", "camera_angles": [5, 6], "camera_distance": 7, "auto_spin": 8, "rotation3d": [1, 1, 1], "scale3d": 3},
            {"target": "b", "rot": 30, "at": [9, 8]},
            {"target": "c", "radius": 45}
        ]}]
        """, "animations")
        let step = all[0], a = step.animate
        Guard.must(step.title == "Go" && step.say.isEmpty && step.remove == ["a", "earth.core"] && step.highlight == ["b"], "stage: step fields")
        Guard.must(a[0] == StageAnimation(
            target: "a", duration: 5, x: 1, y: 2, dx: 3, dy: 4, width: 5, height: 6, rotation: 7, scale: 8, opacity: 1, color: .red,
            text: "T", subtitle: "S", points: [CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2)], motion: StageMotion.none, glow: true), "stage: 2D animation, got \(a[0])")
        Guard.must(a[0].motion != nil, "stage: asking for no motion should still say so")
        Guard.must(a[1] == StageAnimation(
            target: "earth.core", duration: 0.1, position3D: StageVec3(x: 1, y: 2, z: 3), rotation3D: StageVec3(x: 0, y: 90, z: 0),
            scale3D: StageVec3(x: 2, y: 2, z: 2), spin3D: StageVec3(x: 0, y: 60, z: 0)), "stage: 3D part animation, got \(a[1])")
        Guard.must(a[2] == StageAnimation(
            target: "earth", rotation3D: .one, scale3D: StageVec3(x: 3, y: 3, z: 3),
            cameraAngles: [5, 6], cameraDistance: 7, autoSpin: 8), "stage: camera animation, got \(a[2])")
        Guard.must(a[3] == StageAnimation(target: "b", x: 9, y: 8, rotation: 30), "stage: short names in an animation, got \(a[3])")
        Guard.must(a[4].width == 90 && a[4].height == 90, "stage: animate radius sets width and height")

        let repoint = steps("""
        [{"add": [{"id": "p", "kind": "path", "points": [[0, 0], [100, 0]]},
                  {"id": "earth", "kind": "scene3d", "parts": [{"id": "core"}]},
                  {"id": "ar3", "kind": "arrow", "from": [0, 0], "to": "earth.core"},
                  {"id": "lb3", "kind": "label", "text": "Core", "anchor_id": "ar3"}]},
         {"animate": [{"target": "p", "points": [[200, 100], [400, 300]]}]}]
        """, "repoint and transitive 3D label")
        let snapPts = snapshot(steps: repoint, upTo: 1)
        let movedPath = snapPts.items.first { $0.id == "p" }!
        let arrowLabel = snapPts.items.first { $0.id == "lb3" }!
        Guard.must(movedPath.x == 300 && movedPath.y == 200, "stage: animate.points updates bounds center")
        Guard.must(is3DAttached(arrowLabel, in: snapPts.items), "stage: label anchored to 3D arrow is 3D attached")
    }

    private static func checkBadNumbers() {
        for bad in [Double.nan, .infinity, -.infinity] {
            let circle = item([
                "id": "c", "kind": "circle", "x": bad, "y": bad, "radius": bad, "rotation": bad, "scale": bad, "opacity": bad, "z": bad,
                "at": [bad, 4], "offset": [1, bad], "fill_opacity": bad, "stroke_width": bad, "corner_radius": bad, "curve": bad,
            ], "bad numbers")
            Guard.must(circle == StageItem(id: "c", kind: .circle), "stage: \(bad) should be ignored, got \(circle)")
            let path = item(["kind": "path", "points": [[0, 0], [bad, 5], [10, 10]]], "a bad point")
            Guard.must(path.points == [.zero, CGPoint(x: 10, y: 10)], "stage: a bad point should be left out")
            Guard.must(item(["kind": "circle", "motion": ["type": "spin", "speed": bad]], "bad motion").motion == .spin(speed: 45), "stage: bad motion speed")
            let scene = item([
                "kind": "scene3d", "camera_angles": [bad, 1], "camera_distance": bad, "auto_spin": bad,
                "parts": [["id": "p", "position": [0, bad, 0], "scale": bad, "size": [1, 1, bad], "radius": bad, "spin": bad]],
            ], "a bad scene")
            Guard.must(scene.scene3D == Stage3DSceneConfig(parts: [Stage3DPart(id: "p")]), "stage: \(bad) in a scene should be ignored")
            let move = deck(["steps": [["animate": [["target": "c", "duration": bad, "dx": bad, "scale3d": bad]]]]], "a bad animation")
            Guard.must(move.steps[0].animate == [StageAnimation(target: "c")], "stage: \(bad) in an animation should be ignored")
        }
        Guard.must(item(["kind": "circle", "x": "120", "y": "nan"], "written numbers").x == 120, "stage: a written number should count")
        Guard.must(item(["kind": "circle", "x": true], "a flag as a number").x == 500, "stage: true isn't a number")
        Guard.must(item(["kind": "circle", "radius": Double.greatestFiniteMagnitude], "a huge circle").width.isFinite, "stage: a huge radius should stay finite")
    }

    private static func checkLimits() {
        let long = String(repeating: "x", count: 900)
        let wordy = deck(["title": long, "steps": [["title": long, "say": long]]], "long text")
        Guard.must(wordy.title.count == 120 && wordy.steps[0].title?.count == 120 && wordy.steps[0].say.count == 600, "stage: text limits")
        Guard.must(deck(["steps": Array(repeating: ["say": "x"], count: 30)], "many steps").steps.count == 20, "stage: step limit")

        let fifty = Array(repeating: ["kind": "circle"], count: 50)
        let again: [String: Any] = ["id": "first", "kind": "rect"]
        let crowd = deck(["steps": [["add": [["id": "first", "kind": "circle"]] + fifty], ["add": fifty + [again]]]], "many items").steps
        Guard.must(Set(crowd.flatMap { $0.add.map(\.id) }).count == 80, "stage: item limit")
        Guard.must(crowd[1].add.last?.id == "first", "stage: a full stage should still accept changes to what it has")

        let parts = Array(repeating: ["shape": "box"], count: 60)
        let full = deck(["steps": [["add": [["id": "s", "kind": "3d", "parts": parts]], "add_parts": [
            ["scene_id": "s", "id": "extra"], ["scene_id": "s", "id": "part_0", "shape": "cone"],
        ]]]], "many parts").steps
        // part_0 is named in add_parts, so the scene's own parts start at the next free name.
        Guard.must(full[0].add[0].scene3D?.parts.count == 40, "stage: part limit")
        let shown = snapshot(steps: full, upTo: 0)
        Guard.must(shown.items[0].scene3D?.parts.count == 40 && shown.new3DPartIDs.isEmpty, "stage: a full scene should take no more parts")
    }

    private static func checkReplay() {
        Guard.must(snapshot(steps: [], upTo: 3) == .empty, "stage: no steps, nothing shown")
        let all = steps("""
        [{"add": [{"id": "a", "kind": "circle", "x": 100, "y": 100}, {"id": "earth", "kind": "3d", "parts": [{"id": "core"}]}, {"id": "b", "kind": "rect"}]},
         {"add": [{"id": "a", "kind": "circle", "x": 200, "y": 100, "color": "red"}, {"id": "c", "kind": "label", "text": "C"}],
          "add_parts": [{"scene_id": "earth", "id": "moon"}, {"scene_id": "b", "id": "x"}, {"scene_id": "ghost", "id": "x"}],
          "animate": [{"target": "a", "dx": 50, "dy": -20, "duration": 1.5}, {"target": "a", "x": 300, "dx": 5, "text": "Hi", "motion": {"type": "bob"}},
                      {"target": "ghost", "x": 1}, {"target": "earth.ghost", "opacity": 0}],
          "highlight": ["a", "earth", "earth.moon", "earth.ghost", "ghost", "ghost.core"]},
         {"animate": [{"target": "earth.core", "position": [1, 2, 3], "rotation": [0, 45, 0], "scale": 2, "opacity": 0.4, "color": "green", "glow": true, "spin": 10, "duration": 0.3}]},
         {"animate": [{"target": "earth", "camera_angles": [1, 2], "camera_distance": 9, "auto_spin": 3, "x": 640, "opacity": 0.5}, {"target": "a", "motion": {"type": "none"}}]},
         {"say": "Rest"}]
        """, "a replay")

        let first = snapshot(steps: all, upTo: 0)
        Guard.must(first.items == all[0].add && first.newItemIDs == ["a", "earth", "b"], "stage: first step")
        Guard.must(first.animatedItemIDs.isEmpty && first.new3DPartIDs.isEmpty && first.animationDuration == 0.75, "stage: first step has no changes")
        Guard.must(snapshot(steps: all, upTo: -5) == first, "stage: an early index should stop at the first step")

        let second = snapshot(steps: all, upTo: 1)
        Guard.must(second.items.map(\.id) == ["a", "earth", "b", "c"], "stage: items should keep their order")
        Guard.must(second.newItemIDs == ["c"] && second.animatedItemIDs == ["a"], "stage: only this step's changes should count")
        Guard.must(second.items[0].x == 305 && second.items[0].y == 80 && second.items[0].color == .red && second.items[0].text == "Hi", "stage: 2D animation")
        Guard.must(second.items[0].motion == .bob(amplitude: 10, speed: 0.8), "stage: animated motion")
        Guard.must(second.items[1].scene3D?.parts.map(\.id) == ["core", "moon"] && second.new3DPartIDs == ["earth": ["moon"]], "stage: added part")
        Guard.must(second.items[2] == all[0].add[2], "stage: a part can't join something flat")
        Guard.must(second.highlightedItemIDs == ["a", "earth"] && second.highlighted3DParts == ["earth": ["moon"]], "stage: highlights")
        Guard.must(second.animationDuration == 1.5, "stage: the longest animation should set the pace")

        let third = snapshot(steps: all, upTo: 2), core = third.items[1].scene3D!.parts[0]
        var wanted = Stage3DPart(id: "core")
        wanted.position = StageVec3(x: 1, y: 2, z: 3)
        wanted.rotation = StageVec3(x: 0, y: 45, z: 0)
        wanted.scale = StageVec3(x: 2, y: 2, z: 2)
        wanted.opacity = 0.4
        wanted.color = .green
        wanted.glow = true
        wanted.spin = StageVec3(x: 0, y: 10, z: 0)
        Guard.must(core == wanted, "stage: 3D part animation, got \(core)")
        Guard.must(third.items[1].opacity == 1 && third.animatedItemIDs == ["earth"] && third.animationDuration == 0.3, "stage: a part's animation should leave its scene alone")
        Guard.must(third.newItemIDs.isEmpty && third.new3DPartIDs.isEmpty && third.highlightedItemIDs.isEmpty, "stage: old changes should be forgotten")

        let fourth = snapshot(steps: all, upTo: 3), camera = fourth.items[1].scene3D!
        Guard.must(camera.cameraAngles == [1, 2] && camera.cameraDistance == 9 && camera.autoSpin == 3, "stage: camera animation")
        Guard.must(fourth.items[1].x == 640 && fourth.items[1].opacity == 0.5 && camera.parts[0] == wanted, "stage: a scene is an item too")
        Guard.must(fourth.items[0].motion == StageMotion.none, "stage: motion should stop when asked")

        let last = snapshot(steps: all, upTo: 99)
        Guard.must(last.items == fourth.items && last.animatedItemIDs.isEmpty, "stage: a late index should stop at the last step")
        Guard.must((0..<all.count).allSatisfy { snapshot(steps: all, upTo: $0) == snapshot(steps: all, upTo: $0) }, "stage: replay should always agree with itself")
    }

    private static func checkRemoval() {
        let all = steps("""
        [{"add": [{"id": "sun", "kind": "circle"}, {"id": "sunny", "kind": "circle"},
                  {"id": "earth", "kind": "3d", "parts": [{"id": "core"}, {"id": "moon"}]},
                  {"id": "ray", "kind": "arrow", "from": "sun", "to": "sunny"}, {"id": "ray_note", "kind": "label", "anchor_id": "ray"},
                  {"id": "pull", "kind": "arrow", "from": "sunny", "to": "earth.core"}, {"id": "name", "kind": "label", "anchor_id": "earth"},
                  {"id": "sunny_note", "kind": "label", "anchor_id": "sunny"}]},
         {"add_parts": [{"scene_id": "earth", "id": "ring"}], "remove": ["earth.moon", "earth.ring", "earth.ghost", "ghost"], "highlight": ["earth.moon", "earth.core"]},
         {"add": [{"id": "brief", "kind": "circle"}], "animate": [{"target": "sun", "x": 5}, {"target": "sunny", "x": 6}], "remove": ["sun", "brief"], "highlight": ["sun"]},
         {"add_parts": [{"scene_id": "earth", "id": "belt"}], "remove": ["earth"]}]
        """, "removals")
        let parts = snapshot(steps: all, upTo: 1)
        Guard.must(parts.items.count == 8 && parts.items[2].scene3D?.parts.map(\.id) == ["core"], "stage: removing a part")
        Guard.must(parts.new3DPartIDs.isEmpty && parts.highlighted3DParts == ["earth": ["core"]], "stage: a removed part should leave no trace")
        let flat = snapshot(steps: all, upTo: 2)
        Guard.must(flat.items.map(\.id) == ["sunny", "earth", "pull", "name", "sunny_note"], "stage: arrows and labels should go with their anchor, got \(flat.items.map(\.id))")
        Guard.must(flat.newItemIDs.isEmpty && flat.animatedItemIDs == ["sunny"] && flat.highlightedItemIDs.isEmpty, "stage: removed items should leave no trace")
        let deep = snapshot(steps: all, upTo: 3)
        Guard.must(deep.items.map(\.id) == ["sunny", "sunny_note"] && deep.new3DPartIDs.isEmpty, "stage: a scene should take what hangs on its parts along")
    }

    private static func checkAttachment() {
        func attached(_ fields: [String: Any]) -> Bool {
            let extra = item(fields, "an attachment")
            return is3DAttached(extra, in: [StageItem(id: "earth", kind: .scene3d), StageItem(id: "sun", kind: .circle), extra])
        }
        for ref in ["earth", "earth.core"] {
            Guard.must(attached(["kind": "arrow", "from": "sun", "to": ref]), "stage: an arrow to \(ref) is in 3D")
            Guard.must(attached(["kind": "arrow", "from": ref, "to": [1, 2]]), "stage: an arrow from \(ref) is in 3D")
            Guard.must(attached(["kind": "label", "anchor_id": ref]), "stage: a label on \(ref) is in 3D")
            Guard.must(!attached(["kind": "circle", "anchor_id": ref, "from": ref]), "stage: only arrows and labels attach")
        }
        Guard.must(!attached(["kind": "arrow", "from": "sun", "to": [1, 2]]), "stage: a flat arrow is flat")
        Guard.must(!attached(["kind": "arrow", "from": "sun", "to": "earthling"]), "stage: a similar name isn't a scene")
        Guard.must(!attached(["kind": "label", "anchor_id": "sun"]) && !attached(["kind": "label", "anchor_id": "sun.core"]), "stage: a flat label is flat")
        Guard.must(!attached(["kind": "label"]), "stage: a loose label is flat")
    }

    private static func checkTransform() {
        // A second display, off to the left and lower, with a menu bar on top and a Dock below.
        let screen = CGRect(x: -1600, y: -200, width: 1600, height: 1000), visible = CGRect(x: -1600, y: -120, width: 1600, height: 890)
        let fit = StageTransform.fit(screenFrame: screen, visibleFrame: visible)
        Guard.must(fit.scale.isFinite && fit.scale > 0 && fit.screenSize == screen.size, "stage: fit should give a usable scale")
        let stage = CGRect(origin: fit.toScreen(.zero), size: fit.toScreenSize(StageTransform.logicalSize))
        let usable = CGRect(x: 0, y: 30, width: 1600, height: 890) // the visible frame, measured from the top left
        Guard.must(usable.insetBy(dx: -0.001, dy: -0.001).contains(stage), "stage: the stage should fit the visible screen, got \(stage)")
        Guard.must(stage.maxY <= usable.maxY - 112 + 0.001, "stage: the controls should have room below")

        let middle = fit.toScreenRect(center: CGPoint(x: 500, y: 310), size: CGSize(width: 100, height: 50))
        Guard.must(abs(middle.midX - stage.midX) < 0.001 && abs(middle.midY - stage.midY) < 0.001, "stage: the middle should stay in the middle")
        Guard.must(abs(middle.width - 100 * fit.scale) < 0.001 && abs(middle.height - 50 * fit.scale) < 0.001, "stage: sizes should scale")

        let top = fit.appKitRect(forScreenLocal: CGRect(x: 10, y: 0, width: 200, height: 40), on: screen)
        Guard.must(top == NSRect(x: -1590, y: 760, width: 200, height: 40), "stage: the top of the screen is AppKit's highest y, got \(top)")
        let bottom = fit.appKitRect(forScreenLocal: CGRect(x: 0, y: 960, width: 200, height: 40), on: screen)
        Guard.must(bottom == NSRect(x: -1600, y: -200, width: 200, height: 40), "stage: the bottom of the screen is AppKit's lowest y, got \(bottom)")

        Guard.must(StageTransform.fit(screenFrame: .zero, visibleFrame: .zero) == .identity, "stage: no screen, no scaling")
        Guard.must(StageTransform.fit(screenFrame: screen, visibleFrame: .zero) == .identity, "stage: no visible screen, no scaling")
        let tiny = StageTransform.fit(screenFrame: CGRect(x: 0, y: 0, width: 5, height: 5), visibleFrame: CGRect(x: 0, y: 0, width: 5, height: 5))
        Guard.must(tiny.scale.isFinite && tiny.scale > 0, "stage: a tiny screen should still give a usable scale")
    }
}
