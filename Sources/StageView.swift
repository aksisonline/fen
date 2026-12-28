import AppKit
import SwiftUI

// MARK: - Numeric & Geometry Guards

private func stageFinite(_ value: Double, fallback: Double = 0) -> Double {
    value.isFinite ? value : fallback
}

private func stageFiniteCG(_ value: Double, fallback: CGFloat = 0) -> CGFloat {
    value.isFinite ? CGFloat(value) : fallback
}

private func stageFiniteCG(_ value: CGFloat, fallback: CGFloat = 0) -> CGFloat {
    value.isFinite ? value : fallback
}

private func stagePositiveCG(_ value: Double, fallback: CGFloat = 1, min minValue: CGFloat = 0.001) -> CGFloat {
    max(minValue, stageFiniteCG(value, fallback: fallback))
}

private func stageClampedOpacity(_ value: Double, fallback: Double = 1) -> Double {
    min(max(stageFinite(value, fallback: fallback), 0), 1)
}

private func stageIsFinitePoint(_ pt: CGPoint) -> Bool {
    pt.x.isFinite && pt.y.isFinite
}

private func stageSafePoint(_ pt: CGPoint, fallback: CGPoint = .zero) -> CGPoint {
    CGPoint(
        x: pt.x.isFinite ? pt.x : fallback.x,
        y: pt.y.isFinite ? pt.y : fallback.y
    )
}

private func stageSafeScale(_ transform: StageTransform) -> CGFloat {
    (transform.scale.isFinite && transform.scale > 0) ? transform.scale : 1
}

private func stageToScreen(_ pt: CGPoint, transform: StageTransform) -> CGPoint {
    let safe = stageSafePoint(pt)
    let raw = transform.toScreen(safe)
    return stageSafePoint(raw)
}

private func stageToScreenSize(_ size: CGSize, transform: StageTransform) -> CGSize {
    let safeW = (size.width.isFinite && size.width >= 0) ? size.width : 0
    let safeH = (size.height.isFinite && size.height >= 0) ? size.height : 0
    let raw = transform.toScreenSize(CGSize(width: safeW, height: safeH))
    return CGSize(
        width: (raw.width.isFinite && raw.width >= 0) ? raw.width : 0,
        height: (raw.height.isFinite && raw.height >= 0) ? raw.height : 0
    )
}

private func stageSafeDuration(_ value: Double, fallback: Double = 0.75) -> Double {
    min(max(stageFinite(value, fallback: fallback), 0.05), 4.0)
}

private func stageTextScale(_ transform: StageTransform) -> CGFloat {
    min(max(stageSafeScale(transform), 0.80), 1.45)
}

// MARK: - 3D Attachment & Highlight Helpers

private func stageScene3DIDs(in items: [StageItem]) -> Set<String> {
    Set(items.lazy.filter { $0.kind == .scene3d }.map(\.id))
}

private func stageIs3DReference(_ ref: String?, sceneIDs: Set<String>) -> Bool {
    guard let ref, !ref.isEmpty, !sceneIDs.isEmpty else { return false }
    if sceneIDs.contains(ref) { return true }
    for sid in sceneIDs where ref.hasPrefix("\(sid).") {
        return true
    }
    return false
}

private func stagePointsBoundsCenter(_ points: [CGPoint]) -> CGPoint {
    guard let first = points.first else { return .zero }
    var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
    for pt in points.dropFirst() {
        if pt.x < minX { minX = pt.x }
        if pt.x > maxX { maxX = pt.x }
        if pt.y < minY { minY = pt.y }
        if pt.y > maxY { maxY = pt.y }
    }
    return CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
}

private func stageEaseInOut(_ t: Double) -> Double {
    let x = min(max(t, 0), 1)
    return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
}

private func stageLerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
private func stageLerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * CGFloat(t) }
private func stageLerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    CGPoint(x: stageLerp(a.x, b.x, t), y: stageLerp(a.y, b.y, t))
}

private func stageInterpolateItems(_ current: [StageItem], from previous: [String: StageItem], progress t: Double) -> [StageItem] {
    guard t < 0.9999 else { return current }
    return current.map { item in
        guard let prev = previous[item.id], prev.kind == item.kind else { return item }
        var out = item
        out.x = stageLerp(prev.x, item.x, t)
        out.y = stageLerp(prev.y, item.y, t)
        out.width = stageLerp(prev.width, item.width, t)
        out.height = stageLerp(prev.height, item.height, t)
        out.rotation = stageLerp(prev.rotation, item.rotation, t)
        out.scale = stageLerp(prev.scale, item.scale, t)
        out.opacity = stageLerp(prev.opacity, item.opacity, t)
        out.curve = stageLerp(prev.curve, item.curve, t)
        out.offset = stageLerp(prev.offset, item.offset, t)
        if let pf = prev.from, let cf = item.from { out.from = stageLerp(pf, cf, t) }
        if let pt = prev.to, let ct = item.to { out.to = stageLerp(pt, ct, t) }
        if prev.points.count == item.points.count, !item.points.isEmpty {
            out.points = zip(prev.points, item.points).map { stageLerp($0, $1, t) }
        }
        return out
    }
}

private func stageIs3DAttached(_ item: StageItem, sceneIDs: Set<String>, itemsByID: [String: StageItem]) -> Bool {
    guard !sceneIDs.isEmpty else { return false }
    guard item.kind == .arrow || item.kind == .label else { return false }
    if stageIs3DReference(item.fromID, sceneIDs: sceneIDs)
        || stageIs3DReference(item.toID, sceneIDs: sceneIDs)
        || stageIs3DReference(item.anchorID, sceneIDs: sceneIDs) {
        return true
    }
    if item.kind == .label,
       let anchorID = item.anchorID,
       let arrow = itemsByID[anchorID],
       arrow.kind == .arrow {
        return stageIs3DReference(arrow.fromID, sceneIDs: sceneIDs)
            || stageIs3DReference(arrow.toID, sceneIDs: sceneIDs)
    }
    return false
}

private func stageSortedItems(_ items: [StageItem]) -> [StageItem] {
    items.enumerated()
        .sorted { lhs, rhs in
            let lz = stageFinite(lhs.element.zIndex)
            let rz = stageFinite(rhs.element.zIndex)
            if lz != rz { return lz < rz }
            return lhs.offset < rhs.offset
        }
        .map(\.element)
}

private func stageHasSpotlight(_ snapshot: StageSnapshot) -> Bool {
    !snapshot.highlightedItemIDs.isEmpty || !snapshot.highlighted3DParts.isEmpty
}

private func stageIs3DAnnotationHighlighted(_ item: StageItem, snapshot: StageSnapshot) -> Bool {
    if snapshot.highlightedItemIDs.contains(item.id) { return true }
    for ref in [item.fromID, item.toID, item.anchorID].compactMap({ $0 }) {
        if snapshot.highlightedItemIDs.contains(ref) { return true }
        if let dot = ref.firstIndex(of: ".") {
            let sceneID = String(ref[..<dot])
            let partID = String(ref[ref.index(after: dot)...])
            if snapshot.highlighted3DParts[sceneID]?.contains(partID) == true {
                return true
            }
        }
    }
    return false
}

// MARK: - Continuous Motion & Curve Sampling

private struct ResolvedStageTransform {
    var logicalCenter: CGPoint
    var center: CGPoint
    var rotationDeg: Double
    var scaleMul: CGFloat
    var opacityMul: Double

    func scaled(by factor: CGFloat) -> ResolvedStageTransform {
        var copy = self
        copy.scaleMul = max(0.05, scaleMul * stageFiniteCG(factor, fallback: 1))
        return copy
    }
}

private func resolveTransform(
    for item: StageItem,
    in itemsByID: [String: StageItem],
    at now: Date,
    motionStarts: [String: Date],
    transform: StageTransform,
    depth: Int = 0
) -> ResolvedStageTransform {
    let start = motionStarts[item.id] ?? now
    let t = max(0, stageFinite(now.timeIntervalSince(start)))

    var baseLogical: CGPoint
    if let anchorID = item.anchorID,
       !anchorID.isEmpty,
       depth < 4,
       let anchorItem = itemsByID[anchorID],
       anchorItem.id != item.id {
        let anchorPoint: CGPoint
        if anchorItem.kind == .arrow,
           let geom = resolve2DArrowLogical(
               anchorItem,
               in: itemsByID,
               at: now,
               motionStarts: motionStarts,
               transform: transform,
               depth: depth + 1
           ) {
            anchorPoint = geom.midpoint
        } else {
            anchorPoint = resolveTransform(
                for: anchorItem,
                in: itemsByID,
                at: now,
                motionStarts: motionStarts,
                transform: transform,
                depth: depth + 1
            ).logicalCenter
        }
        let off = stageSafePoint(item.offset)
        baseLogical = CGPoint(
            x: anchorPoint.x + off.x,
            y: anchorPoint.y + off.y
        )
    } else {
        baseLogical = CGPoint(
            x: stageFiniteCG(item.x, fallback: 500),
            y: stageFiniteCG(item.y, fallback: 310)
        )
    }

    var logicalCenter = baseLogical
    var rotationDeg = stageFinite(item.rotation)
    var scaleMul = stagePositiveCG(item.scale, fallback: 1, min: 0.05)
    let opacityMul = 1.0

    switch item.motion {
    case .none:
        break

    case .spin(let speed):
        rotationDeg += t * stageFinite(speed)

    case .orbit(let center, let aroundID, let radius, let speed, let phase):
        let orbitOrigin: CGPoint
        if let aroundID,
           !aroundID.isEmpty,
           depth < 4,
           let aroundItem = itemsByID[aroundID],
           aroundItem.id != item.id {
            orbitOrigin = resolveTransform(
                for: aroundItem,
                in: itemsByID,
                at: now,
                motionStarts: motionStarts,
                transform: transform,
                depth: depth + 1
            ).logicalCenter
        } else if let center, stageIsFinitePoint(center) {
            orbitOrigin = center
        } else {
            orbitOrigin = baseLogical
        }
        let r = max(0, stageFiniteCG(radius))
        let angleRad = (stageFinite(phase) + t * stageFinite(speed)) * .pi / 180.0
        logicalCenter = CGPoint(
            x: orbitOrigin.x + r * CGFloat(cos(angleRad)),
            y: orbitOrigin.y + r * CGFloat(sin(angleRad))
        )

    case .pulse(let amount, let speed):
        let clampedAmount = min(max(stageFinite(amount), -0.8), 2.0)
        let factor = max(0.1, 1.0 + clampedAmount * sin(t * stageFinite(speed) * 2.0 * .pi))
        scaleMul *= CGFloat(factor)

    case .bob(let amplitude, let speed):
        let amp = stageFiniteCG(amplitude)
        logicalCenter.y += amp * CGFloat(sin(t * stageFinite(speed) * 2.0 * .pi))

    case .along(let pathID, let speed, let loop):
        if !pathID.isEmpty,
           depth < 4,
           let target = itemsByID[pathID],
           target.id != item.id {
            let raw = t * stageFinite(speed, fallback: 0.25)
            let progress: Double
            if loop {
                let mod = raw.truncatingRemainder(dividingBy: 1.0)
                progress = mod < 0 ? mod + 1.0 : mod
            } else {
                progress = min(max(raw, 0), 1)
            }
            if let sampled = sampleItemCurveLogical(
                target,
                at: progress,
                in: itemsByID,
                now: now,
                motionStarts: motionStarts,
                transform: transform,
                depth: depth + 1
            ) {
                logicalCenter = sampled
            }
        }
    }

    let safeLogical = stageSafePoint(logicalCenter, fallback: CGPoint(x: 500, y: 310))
    let safeScreen = stageToScreen(safeLogical, transform: transform)
    return ResolvedStageTransform(
        logicalCenter: safeLogical,
        center: safeScreen,
        rotationDeg: stageFinite(rotationDeg),
        scaleMul: max(0.05, stageFiniteCG(scaleMul, fallback: 1)),
        opacityMul: stageClampedOpacity(opacityMul)
    )
}

private func stageQuadControlPoint(from start: CGPoint, to end: CGPoint, curve: Double, scale: CGFloat) -> CGPoint {
    let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
    let c = stageFinite(curve)
    guard abs(c) > 1e-5 else { return mid }
    let dx = end.x - start.x
    let dy = end.y - start.y
    let dist = hypot(dx, dy)
    guard dist > 1e-3, dist.isFinite else { return mid }
    let nx = -dy / dist
    let ny = dx / dist
    // Normalized bend in [-2, 2] scales with chord length; larger values are logical-unit offsets.
    let bend: CGFloat = abs(c) <= 2.0 ? CGFloat(c) * dist : CGFloat(c) * scale
    let ctrl = CGPoint(x: mid.x + nx * bend, y: mid.y + ny * bend)
    return stageSafePoint(ctrl, fallback: mid)
}

private func stageQuadPoint(start: CGPoint, control: CGPoint, end: CGPoint, t: CGFloat) -> CGPoint {
    let u = min(max(t, 0), 1)
    let inv = 1 - u
    return CGPoint(
        x: inv * inv * start.x + 2 * inv * u * control.x + u * u * end.x,
        y: inv * inv * start.y + 2 * inv * u * control.y + u * u * end.y
    )
}

private func stageCubicPoint(p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint, t: CGFloat) -> CGPoint {
    let u = min(max(t, 0), 1)
    let inv = 1 - u
    let inv2 = inv * inv
    let u2 = u * u
    return CGPoint(
        x: inv2 * inv * p0.x + 3 * inv2 * u * c1.x + 3 * inv * u2 * c2.x + u2 * u * p3.x,
        y: inv2 * inv * p0.y + 3 * inv2 * u * c1.y + 3 * inv * u2 * c2.y + u2 * u * p3.y
    )
}

private func stageCatmullRomSegments(points: [CGPoint], closed: Bool) -> [(CGPoint, CGPoint, CGPoint, CGPoint)] {
    let n = points.count
    guard n >= 3 else { return [] }
    let segmentCount = closed ? n : (n - 1)
    var segments: [(CGPoint, CGPoint, CGPoint, CGPoint)] = []
    segments.reserveCapacity(segmentCount)

    for i in 0..<segmentCount {
        let p0: CGPoint
        let p1: CGPoint
        let p2: CGPoint
        let p3: CGPoint
        if closed {
            p0 = points[(i - 1 + n) % n]
            p1 = points[i % n]
            p2 = points[(i + 1) % n]
            p3 = points[(i + 2) % n]
        } else {
            p0 = i > 0 ? points[i - 1] : points[i]
            p1 = points[i]
            p2 = points[i + 1]
            p3 = (i + 2 < n) ? points[i + 2] : points[i + 1]
        }

        let c1 = CGPoint(
            x: p1.x + (p2.x - p0.x) / 6.0,
            y: p1.y + (p2.y - p0.y) / 6.0
        )
        let c2 = CGPoint(
            x: p2.x - (p3.x - p1.x) / 6.0,
            y: p2.y - (p3.y - p1.y) / 6.0
        )
        segments.append((p1, c1, c2, p2))
    }
    return segments
}

private func stageBuildCurvePath(points: [CGPoint], smooth: Bool, closed: Bool) -> Path {
    let valid = points.filter(stageIsFinitePoint)
    guard valid.count >= 2 else { return Path() }

    return Path { path in
        path.move(to: valid[0])
        if smooth && valid.count >= 3 {
            let segments = stageCatmullRomSegments(points: valid, closed: closed)
            for (_, c1, c2, p2) in segments {
                path.addCurve(to: p2, control1: c1, control2: c2)
            }
            if closed {
                path.closeSubpath()
            }
        } else {
            for pt in valid.dropFirst() {
                path.addLine(to: pt)
            }
            if closed {
                path.closeSubpath()
            }
        }
    }
}

private func stageSamplePolyline(_ pts: [CGPoint], at progress: Double) -> CGPoint {
    guard let first = pts.first else { return .zero }
    guard pts.count >= 2 else { return first }
    let t = min(max(stageFinite(progress), 0), 1)

    var totalLength: CGFloat = 0
    for i in 0..<(pts.count - 1) {
        totalLength += hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
    }
    guard totalLength > 1e-4, totalLength.isFinite else { return first }

    var remaining = totalLength * CGFloat(t)
    for i in 0..<(pts.count - 1) {
        let a = pts[i]
        let b = pts[i + 1]
        let segLen = hypot(b.x - a.x, b.y - a.y)
        if segLen > 1e-5, remaining <= segLen {
            let f = remaining / segLen
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
        remaining -= segLen
    }
    return pts.last ?? first
}

private func sampleItemCurveLogical(
    _ target: StageItem,
    at progress: Double,
    in itemsByID: [String: StageItem],
    now: Date,
    motionStarts: [String: Date],
    transform: StageTransform,
    depth: Int
) -> CGPoint? {
    if target.kind == .path || target.kind == .polygon {
        let valid = target.points.filter(stageIsFinitePoint)
        guard valid.count >= 2 else { return nil }
        let resolved = resolveTransform(
            for: target,
            in: itemsByID,
            at: now,
            motionStarts: motionStarts,
            transform: transform,
            depth: depth + 1
        )
        let natural = stagePointsBoundsCenter(valid)
        let dx = resolved.logicalCenter.x - natural.x
        let dy = resolved.logicalCenter.y - natural.y
        let shifted = valid.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        let centroid = stageCentroid(of: shifted)
        let finalPts = stageTransformPoints(
            shifted,
            around: centroid,
            scale: resolved.scaleMul,
            rotationDeg: resolved.rotationDeg
        )
        let closed = target.closed || target.kind == .polygon
        let smooth = target.kind == .path && target.smooth && finalPts.count >= 3

        var samples: [CGPoint] = []
        if smooth {
            let segments = stageCatmullRomSegments(points: finalPts, closed: closed)
            let stepsPerSeg = 12
            samples.reserveCapacity(segments.count * stepsPerSeg + 1)
            if let first = finalPts.first { samples.append(first) }
            for (p0, c1, c2, p3) in segments {
                for step in 1...stepsPerSeg {
                    let u = CGFloat(step) / CGFloat(stepsPerSeg)
                    samples.append(stageCubicPoint(p0: p0, c1: c1, c2: c2, p3: p3, t: u))
                }
            }
        } else {
            samples = finalPts
            if closed, let first = finalPts.first {
                samples.append(first)
            }
        }
        return stageSamplePolyline(samples, at: progress)
    }

    if target.kind == .arrow {
        guard let geom = resolve2DArrowLogical(
            target,
            in: itemsByID,
            at: now,
            motionStarts: motionStarts,
            transform: transform,
            depth: depth
        ) else {
            return nil
        }
        let steps = 24
        var samples: [CGPoint] = []
        samples.reserveCapacity(steps + 1)
        for i in 0...steps {
            let u = CGFloat(i) / CGFloat(steps)
            samples.append(stageQuadPoint(start: geom.start, control: geom.control, end: geom.end, t: u))
        }
        return stageSamplePolyline(samples, at: progress)
    }

    return nil
}

// MARK: - Arrow Geometry & Perimeter Clipping

private struct StageArrowGeometry {
    var start: CGPoint
    var control: CGPoint
    var end: CGPoint
    var midpoint: CGPoint
}

private func stagePerimeterClipDistance(
    for item: StageItem,
    resolved: ResolvedStageTransform,
    direction: CGPoint
) -> CGFloat {
    let len = hypot(direction.x, direction.y)
    guard len > 1e-4, len.isFinite else { return 0 }
    let ux = direction.x / len
    let uy = direction.y / len

    let scale = resolved.scaleMul
    let hw = max(6, stagePositiveCG(item.width, fallback: 120, min: 8) * 0.5 * scale)
    let hh = max(6, stagePositiveCG(item.height, fallback: 80, min: 8) * 0.5 * scale)
    let gap: CGFloat = 6

    switch item.kind {
    case .circle:
        let denom = hypot(ux / hw, uy / hh)
        guard denom > 1e-5, denom.isFinite else { return max(hw, hh) + gap }
        return (1.0 / denom) + gap

    case .rect, .axes, .scene3d:
        let tx = abs(ux) > 1e-4 ? hw / abs(ux) : CGFloat.greatestFiniteMagnitude
        let ty = abs(uy) > 1e-4 ? hh / abs(uy) : CGFloat.greatestFiniteMagnitude
        let edge = min(tx, ty)
        return (edge.isFinite ? edge : min(hw, hh)) + gap

    case .symbol:
        return min(hw, hh) * 0.65 + gap

    case .label:
        let lw = min(hw, 58)
        let lh = min(hh, 20)
        let tx = abs(ux) > 1e-4 ? lw / abs(ux) : CGFloat.greatestFiniteMagnitude
        let ty = abs(uy) > 1e-4 ? lh / abs(uy) : CGFloat.greatestFiniteMagnitude
        let edge = min(tx, ty)
        return (edge.isFinite ? edge : min(lw, lh)) + gap

    case .polygon:
        let valid = item.points.filter(stageIsFinitePoint)
        if valid.count >= 3 {
            let xs = valid.map(\.x)
            let ys = valid.map(\.y)
            let phw = max(8, ((xs.max() ?? 0) - (xs.min() ?? 0)) * 0.5 * scale)
            let phh = max(8, ((ys.max() ?? 0) - (ys.min() ?? 0)) * 0.5 * scale)
            let denom = hypot(ux / phw, uy / phh)
            guard denom > 1e-5, denom.isFinite else { return min(phw, phh) + gap }
            return (1.0 / denom) + gap
        }
        let denom = hypot(ux / hw, uy / hh)
        guard denom > 1e-5, denom.isFinite else { return max(hw, hh) + gap }
        return (1.0 / denom) + gap

    case .path, .arrow:
        return 0
    }
}

private func resolve2DArrowLogical(
    _ item: StageItem,
    in itemsByID: [String: StageItem],
    at now: Date,
    motionStarts: [String: Date],
    transform: StageTransform,
    depth: Int = 0
) -> StageArrowGeometry? {
    var rawStart: CGPoint?
    var startTarget: (StageItem, ResolvedStageTransform)?
    if let fromID = item.fromID, !fromID.isEmpty {
        if depth < 4, let target = itemsByID[fromID], target.id != item.id {
            let res = resolveTransform(for: target, in: itemsByID, at: now, motionStarts: motionStarts, transform: transform, depth: depth + 1)
            rawStart = res.logicalCenter
            startTarget = (target, res)
        } else if let fallbackFrom = item.from, stageIsFinitePoint(fallbackFrom) {
            rawStart = fallbackFrom
        } else {
            return nil
        }
    } else if let fromPt = item.from, stageIsFinitePoint(fromPt) {
        rawStart = fromPt
    } else if item.points.count >= 2, stageIsFinitePoint(item.points[0]) {
        rawStart = item.points[0]
    }

    var rawEnd: CGPoint?
    var endTarget: (StageItem, ResolvedStageTransform)?
    if let toID = item.toID, !toID.isEmpty {
        if depth < 4, let target = itemsByID[toID], target.id != item.id {
            let res = resolveTransform(for: target, in: itemsByID, at: now, motionStarts: motionStarts, transform: transform, depth: depth + 1)
            rawEnd = res.logicalCenter
            endTarget = (target, res)
        } else if let fallbackTo = item.to, stageIsFinitePoint(fallbackTo) {
            rawEnd = fallbackTo
        } else {
            return nil
        }
    } else if let toPt = item.to, stageIsFinitePoint(toPt) {
        rawEnd = toPt
    } else if item.points.count >= 2, let last = item.points.last, stageIsFinitePoint(last) {
        rawEnd = last
    }

    guard let s0 = rawStart, let e0 = rawEnd else { return nil }
    let chord = hypot(e0.x - s0.x, e0.y - s0.y)
    guard chord.isFinite, chord > 2 else { return nil }

    let initialControl = stageQuadControlPoint(from: s0, to: e0, curve: item.curve, scale: 1)
    let outVec = CGPoint(x: initialControl.x - s0.x, y: initialControl.y - s0.y)
    let inVec = CGPoint(x: initialControl.x - e0.x, y: initialControl.y - e0.y)

    var startClip: CGFloat = 0
    if let (target, res) = startTarget {
        let dir = hypot(outVec.x, outVec.y) > 1e-3 ? outVec : CGPoint(x: e0.x - s0.x, y: e0.y - s0.y)
        startClip = stagePerimeterClipDistance(for: target, resolved: res, direction: dir)
    }

    var endClip: CGFloat = 0
    if let (target, res) = endTarget {
        let dir = hypot(inVec.x, inVec.y) > 1e-3 ? inVec : CGPoint(x: s0.x - e0.x, y: s0.y - e0.y)
        endClip = stagePerimeterClipDistance(for: target, resolved: res, direction: dir)
    }

    // Prevent clipped endpoints from ever crossing or flipping vector direction.
    let maxTotalClip = max(0, chord - 10)
    if startClip + endClip > maxTotalClip, (startClip + endClip) > 1e-4 {
        let ratio = maxTotalClip / (startClip + endClip)
        startClip *= ratio
        endClip *= ratio
    }

    let startDir = hypot(outVec.x, outVec.y) > 1e-3 ? outVec : CGPoint(x: e0.x - s0.x, y: e0.y - s0.y)
    let startDirLen = max(1e-4, hypot(startDir.x, startDir.y))
    let start = CGPoint(
        x: s0.x + (startDir.x / startDirLen) * startClip,
        y: s0.y + (startDir.y / startDirLen) * startClip
    )

    let endDir = hypot(inVec.x, inVec.y) > 1e-3 ? inVec : CGPoint(x: s0.x - e0.x, y: s0.y - e0.y)
    let endDirLen = max(1e-4, hypot(endDir.x, endDir.y))
    let end = CGPoint(
        x: e0.x + (endDir.x / endDirLen) * endClip,
        y: e0.y + (endDir.y / endDirLen) * endClip
    )

    guard stageIsFinitePoint(start), stageIsFinitePoint(end) else { return nil }
    let clippedChord = hypot(end.x - start.x, end.y - start.y)
    guard clippedChord.isFinite, clippedChord > 2 else { return nil }

    let control = stageQuadControlPoint(from: start, to: end, curve: item.curve, scale: 1)
    let midpoint = stageQuadPoint(start: start, control: control, end: end, t: 0.5)
    return StageArrowGeometry(start: start, control: control, end: end, midpoint: midpoint)
}

private func stageArrowheadPath(tip: CGPoint, from source: CGPoint, length: CGFloat, halfAngle: CGFloat = 0.44) -> Path {
    let dx = tip.x - source.x
    let dy = tip.y - source.y
    let dist = hypot(dx, dy)
    guard dist > 1e-4, dist.isFinite, length > 1, length.isFinite else { return Path() }

    let angle = atan2(dy, dx)
    let left = CGPoint(
        x: tip.x - length * cos(angle - halfAngle),
        y: tip.y - length * sin(angle - halfAngle)
    )
    let right = CGPoint(
        x: tip.x - length * cos(angle + halfAngle),
        y: tip.y - length * sin(angle + halfAngle)
    )
    let notch = CGPoint(
        x: tip.x - length * 0.72 * cos(angle),
        y: tip.y - length * 0.72 * sin(angle)
    )
    return Path { path in
        path.move(to: tip)
        path.addLine(to: left)
        path.addLine(to: notch)
        path.addLine(to: right)
        path.closeSubpath()
    }
}

// MARK: - 1. StageBackdropPanel & StageBackdropView

@MainActor
final class StageBackdropPanel: NSPanel {
    init(store: StageStore) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        contentView = NSHostingView(rootView: StageBackdropView(store: store))
    }
}

struct StageBackdropView: View {
    let store: StageStore

    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var transitionActive = false

    var body: some View {
        let state = store.state
        let sceneIDs = stageScene3DIDs(in: state.snapshot.items)
        let rawItemsByID = Dictionary(uniqueKeysWithValues: state.snapshot.items.map { ($0.id, $0) })
        let hasMotions = state.snapshot.items.contains {
            $0.kind != .scene3d && !stageIs3DAttached($0, sceneIDs: sceneIDs, itemsByID: rawItemsByID) && ($0.motion != .none || $0.flow)
        }
        let hasSpotlight = stageHasSpotlight(state.snapshot)

        GeometryReader { proxy in
            let viewSize = proxy.size

            ZStack(alignment: .topLeading) {
                // Automatic soft scrim with subtle radial vignette
                ZStack {
                    Color(0x090A0E).opacity(0.46)
                    RadialGradient(
                        colors: [.clear, Color(0x040508).opacity(0.32)],
                        center: .center,
                        startRadius: max(1, min(viewSize.width, viewSize.height) * 0.28),
                        endRadius: max(2, max(viewSize.width, viewSize.height) * 0.72)
                    )
                }
                .opacity(state.dimBackdrop ? 1 : 0)
                .animation(calm ? nil : .easeInOut(duration: 0.35), value: state.dimBackdrop)
                .allowsHitTesting(false)

                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: calm || (!hasMotions && !transitionActive))) { timeline in
                    let now = timeline.date
                    let rawProgress: Double = (!calm && state.transitionDuration > 0)
                        ? min(1, max(0, now.timeIntervalSince(state.transitionStart) / state.transitionDuration))
                        : 1
                    let liveItems = rawProgress < 1
                        ? stageInterpolateItems(state.snapshot.items, from: state.previousItems, progress: stageEaseInOut(rawProgress))
                        : state.snapshot.items
                    let itemsByID = Dictionary(uniqueKeysWithValues: liveItems.map { ($0.id, $0) })
                    let items2D = stageSortedItems(
                        liveItems.filter { $0.kind != .scene3d && !stageIs3DAttached($0, sceneIDs: sceneIDs, itemsByID: itemsByID) }
                    )

                    ZStack(alignment: .topLeading) {
                        ForEach(items2D) { item in
                            let resolved = resolveTransform(
                                for: item,
                                in: itemsByID,
                                at: now,
                                motionStarts: state.motionStarts,
                                transform: state.transform
                            )
                            let isNew = state.snapshot.newItemIDs.contains(item.id)
                            let isHighlighted = state.snapshot.highlightedItemIDs.contains(item.id)
                            let isDimmed = hasSpotlight && !isHighlighted

                            Stage2DItemView(
                                item: item,
                                resolved: resolved,
                                itemsByID: itemsByID,
                                now: now,
                                motionStarts: state.motionStarts,
                                transform: state.transform,
                                accent: state.accent,
                                isNew: isNew,
                                isHighlighted: isHighlighted,
                                isDimmed: isDimmed,
                                calm: calm
                            )
                            .id("\(state.deckVersion)::\(item.id)")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: store.state.stepGeneration) {
            let dur = store.state.transitionDuration
            guard !calm, dur > 0 else {
                transitionActive = false
                return
            }
            transitionActive = true
            try? await Task.sleep(for: .seconds(dur + 0.08))
            guard !Task.isCancelled else { return }
            transitionActive = false
        }
    }
}

// MARK: - 2D Item Rendering

private struct Stage2DItemView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let itemsByID: [String: StageItem]
    let now: Date
    let motionStarts: [String: Date]
    let transform: StageTransform
    let accent: Color
    let isNew: Bool
    let isHighlighted: Bool
    let isDimmed: Bool
    let calm: Bool

    var body: some View {
        let itemColor = (item.color ?? .accent).color(accent: accent)
        let baseOpacity = stageClampedOpacity(item.opacity, fallback: 1.0) * resolved.opacityMul
        let effectiveOpacity = isDimmed ? baseOpacity * 0.28 : baseOpacity

        Group {
            switch item.kind {
            case .circle:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StageCircleShapeView(
                        item: item,
                        resolved: resolved.scaled(by: entranceScale),
                        transform: transform,
                        itemColor: itemColor,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .rect:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StageRectShapeView(
                        item: item,
                        resolved: resolved.scaled(by: entranceScale),
                        transform: transform,
                        itemColor: itemColor,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .polygon:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StagePolygonShapeView(
                        item: item,
                        resolved: resolved.scaled(by: entranceScale),
                        transform: transform,
                        itemColor: itemColor,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .path:
                let flowElapsed = calm ? 0.0 : max(0.0, now.timeIntervalSince(motionStarts[item.id] ?? now))
                StagePathItemView(
                    item: item,
                    resolved: resolved,
                    transform: transform,
                    itemColor: itemColor,
                    elapsed: flowElapsed,
                    isNew: isNew,
                    isHighlighted: isHighlighted,
                    calm: calm
                )

            case .axes:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StageAxesItemView(
                        item: item,
                        resolved: resolved.scaled(by: entranceScale),
                        transform: transform,
                        accent: accent,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .arrow:
                if let logicalGeom = resolve2DArrowLogical(
                    item,
                    in: itemsByID,
                    at: now,
                    motionStarts: motionStarts,
                    transform: transform
                ) {
                    let screenGeom = StageArrowGeometry(
                        start: stageToScreen(logicalGeom.start, transform: transform),
                        control: stageToScreen(logicalGeom.control, transform: transform),
                        end: stageToScreen(logicalGeom.end, transform: transform),
                        midpoint: stageToScreen(logicalGeom.midpoint, transform: transform)
                    )
                    let flowElapsed = calm ? 0.0 : max(0.0, now.timeIntervalSince(motionStarts[item.id] ?? now))
                    StageArrowGraphicView(
                        item: item,
                        geometry: screenGeom,
                        transform: transform,
                        itemColor: itemColor,
                        elapsed: flowElapsed,
                        isNew: isNew,
                        isHighlighted: isHighlighted,
                        calm: calm
                    )
                }

            case .label:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StageLabelItemView(
                        item: item,
                        position: resolved.center,
                        rotationDeg: resolved.rotationDeg,
                        scaleMul: resolved.scaleMul * entranceScale,
                        transform: transform,
                        accent: accent,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .symbol:
                StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                    StageSymbolItemView(
                        item: item,
                        resolved: resolved.scaled(by: entranceScale),
                        transform: transform,
                        itemColor: itemColor,
                        isHighlighted: isHighlighted
                    )
                    .opacity(entranceOpacity)
                }

            case .scene3d:
                EmptyView()
            }
        }
        .opacity(effectiveOpacity)
    }
}

private struct StageEntrance<Content: View>: View {
    let isNew: Bool
    let calm: Bool
    @ViewBuilder let content: (_ scale: CGFloat, _ opacity: Double) -> Content

    @State private var appeared: Bool

    init(isNew: Bool, calm: Bool, @ViewBuilder content: @escaping (_ scale: CGFloat, _ opacity: Double) -> Content) {
        self.isNew = isNew
        self.calm = calm
        self.content = content
        _appeared = State(initialValue: !(isNew && !calm))
    }

    var body: some View {
        content(appeared ? 1.0 : 0.85, appeared ? 1.0 : 0.0)
            .onAppear {
                if !appeared {
                    withAnimation(calm ? nil : .spring(duration: 0.42, bounce: 0.22)) {
                        appeared = true
                    }
                }
            }
            .onChange(of: calm) {
                if calm { appeared = true }
            }
    }
}

// MARK: 1. Circle

private struct StageCircleShapeView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let itemColor: Color
    let isHighlighted: Bool

    var body: some View {
        let s = stageSafeScale(transform)
        let size = stageToScreenSize(
            CGSize(
                width: stagePositiveCG(item.width, fallback: 120, min: 4),
                height: stagePositiveCG(item.height, fallback: 120, min: 4)
            ),
            transform: transform
        )
        let fillOp = stageClampedOpacity(item.fillOpacity ?? 0.18, fallback: 0.18)
        let strokeW = max(1.0, stagePositiveCG(item.strokeWidth ?? 2.5, fallback: 2.5, min: 0.5) * s)
        let dash: [CGFloat] = item.dashed ? [7 * s, 5 * s] : []
        let glowActive = item.glow || isHighlighted

        ZStack {
            if fillOp > 0 {
                Ellipse()
                    .fill(Color(0x141416).opacity(min(0.42, fillOp * 1.35)))
                Ellipse()
                    .fill(itemColor.opacity(fillOp))
            }

            if isHighlighted {
                Ellipse()
                    .stroke(itemColor.opacity(0.45), lineWidth: strokeW + 5)
                    .blur(radius: 4)
            }

            Ellipse()
                .stroke(
                    itemColor,
                    style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round, dash: dash)
                )

            StageCenteredShapeText(
                text: item.text,
                subtitle: item.subtitle,
                transform: transform,
                maxWidth: max(20, size.width - 14)
            )
        }
        .frame(width: max(4, size.width), height: max(4, size.height))
        .shadow(
            color: glowActive ? itemColor.opacity(isHighlighted ? 0.65 : 0.48) : .black.opacity(0.24),
            radius: glowActive ? (isHighlighted ? 14 : 10) : 5,
            y: glowActive ? 0 : 2
        )
        .scaleEffect(resolved.scaleMul)
        .rotationEffect(.degrees(resolved.rotationDeg))
        .position(resolved.center)
    }
}

// MARK: 2. Rect

private struct StageRectShapeView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let itemColor: Color
    let isHighlighted: Bool

    var body: some View {
        let s = stageSafeScale(transform)
        let size = stageToScreenSize(
            CGSize(
                width: stagePositiveCG(item.width, fallback: 140, min: 4),
                height: stagePositiveCG(item.height, fallback: 84, min: 4)
            ),
            transform: transform
        )
        let rawRadius = stagePositiveCG(item.cornerRadius ?? 12, fallback: 12, min: 0) * s
        let radius = min(rawRadius, min(size.width, size.height) * 0.5)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fillOp = stageClampedOpacity(item.fillOpacity ?? 0.18, fallback: 0.18)
        let strokeW = max(1.0, stagePositiveCG(item.strokeWidth ?? 2.5, fallback: 2.5, min: 0.5) * s)
        let dash: [CGFloat] = item.dashed ? [7 * s, 5 * s] : []
        let glowActive = item.glow || isHighlighted

        ZStack {
            if fillOp > 0 {
                shape.fill(Color(0x141416).opacity(min(0.48, fillOp * 1.5)))
                shape.fill(itemColor.opacity(fillOp))
            }

            if isHighlighted {
                shape
                    .stroke(itemColor.opacity(0.45), lineWidth: strokeW + 5)
                    .blur(radius: 4)
            }

            shape.stroke(
                itemColor,
                style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round, dash: dash)
            )

            StageCenteredShapeText(
                text: item.text,
                subtitle: item.subtitle,
                transform: transform,
                maxWidth: max(20, size.width - 16)
            )
        }
        .frame(width: max(4, size.width), height: max(4, size.height))
        .shadow(
            color: glowActive ? itemColor.opacity(isHighlighted ? 0.65 : 0.48) : .black.opacity(0.24),
            radius: glowActive ? (isHighlighted ? 14 : 10) : 5,
            y: glowActive ? 0 : 2
        )
        .scaleEffect(resolved.scaleMul)
        .rotationEffect(.degrees(resolved.rotationDeg))
        .position(resolved.center)
    }
}

private struct StageCenteredShapeText: View {
    let text: String?
    let subtitle: String?
    let transform: StageTransform
    let maxWidth: CGFloat

    var body: some View {
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedSub = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ts = stageTextScale(transform)

        if !trimmedText.isEmpty || !trimmedSub.isEmpty {
            VStack(spacing: 2) {
                if !trimmedText.isEmpty {
                    Text(trimmedText)
                        .font(.system(size: 13.5 * ts, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                }
                if !trimmedSub.isEmpty {
                    Text(trimmedSub)
                        .font(.system(size: 11 * ts, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                }
            }
            .frame(maxWidth: maxWidth)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }
}

// MARK: 3. Polygon

private struct StagePolygonShapeView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let itemColor: Color
    let isHighlighted: Bool

    var body: some View {
        let s = stageSafeScale(transform)
        let fillOp = stageClampedOpacity(item.fillOpacity ?? 0.18, fallback: 0.18)
        let strokeW = max(1.0, stagePositiveCG(item.strokeWidth ?? 2.5, fallback: 2.5, min: 0.5) * s)
        let dash: [CGFloat] = item.dashed ? [7 * s, 5 * s] : []
        let glowActive = item.glow || isHighlighted

        let logicalPoints: [CGPoint]
        let validInput = item.points.filter(stageIsFinitePoint)
        if validInput.count >= 3 {
            let natural = stagePointsBoundsCenter(validInput)
            let deltaX = resolved.logicalCenter.x - natural.x
            let deltaY = resolved.logicalCenter.y - natural.y
            logicalPoints = validInput.map { CGPoint(x: $0.x + deltaX, y: $0.y + deltaY) }
        } else {
            // Regular hexagon fallback when fewer than 3 points are supplied.
            let rx = stagePositiveCG(item.width, fallback: 120, min: 8) * 0.5
            let ry = stagePositiveCG(item.height, fallback: 120, min: 8) * 0.5
            let sides = 6
            logicalPoints = (0..<sides).map { i in
                let angle = (Double(i) / Double(sides)) * 2.0 * .pi - .pi / 2.0
                return CGPoint(
                    x: resolved.logicalCenter.x + rx * CGFloat(cos(angle)),
                    y: resolved.logicalCenter.y + ry * CGFloat(sin(angle))
                )
            }
        }

        let screenPoints = logicalPoints.map { stageToScreen($0, transform: transform) }
        let centroid = stageCentroid(of: screenPoints)
        let transformedPoints = stageTransformPoints(
            screenPoints,
            around: centroid,
            scale: resolved.scaleMul,
            rotationDeg: resolved.rotationDeg
        )
        let polyPath = stageBuildCurvePath(points: transformedPoints, smooth: false, closed: true)

        return ZStack(alignment: .topLeading) {
            if fillOp > 0 {
                polyPath.fill(Color(0x141416).opacity(min(0.42, fillOp * 1.35)))
                polyPath.fill(itemColor.opacity(fillOp))
            }

            if isHighlighted {
                polyPath
                    .stroke(itemColor.opacity(0.45), style: StrokeStyle(lineWidth: strokeW + 5, lineCap: .round, lineJoin: .round))
                    .blur(radius: 4)
            }

            polyPath
                .stroke(
                    itemColor,
                    style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round, dash: dash)
                )
                .shadow(
                    color: glowActive ? itemColor.opacity(isHighlighted ? 0.65 : 0.48) : .black.opacity(0.24),
                    radius: glowActive ? (isHighlighted ? 14 : 10) : 4,
                    y: glowActive ? 0 : 2
                )

            StageCenteredShapeText(
                text: item.text,
                subtitle: item.subtitle,
                transform: transform,
                maxWidth: max(60, stageBoundingWidth(of: transformedPoints) - 14)
            )
            .position(centroid)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private func stageCentroid(of points: [CGPoint]) -> CGPoint {
    guard !points.isEmpty else { return .zero }
    let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
    let inv = 1.0 / CGFloat(points.count)
    return stageSafePoint(CGPoint(x: sum.x * inv, y: sum.y * inv))
}

private func stageBoundingWidth(of points: [CGPoint]) -> CGFloat {
    guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max() else { return 80 }
    return max(20, maxX - minX)
}

private func stageTransformPoints(
    _ points: [CGPoint],
    around pivot: CGPoint,
    scale: CGFloat,
    rotationDeg: Double
) -> [CGPoint] {
    let sc = max(0.05, stageFiniteCG(scale, fallback: 1))
    let rad = stageFinite(rotationDeg) * .pi / 180.0
    if abs(sc - 1) < 1e-4 && abs(rad) < 1e-4 {
        return points
    }
    let cosA = CGFloat(cos(rad))
    let sinA = CGFloat(sin(rad))
    return points.map { pt in
        let dx = (pt.x - pivot.x) * sc
        let dy = (pt.y - pivot.y) * sc
        return CGPoint(
            x: pivot.x + dx * cosA - dy * sinA,
            y: pivot.y + dx * sinA + dy * cosA
        )
    }
}

// MARK: 4. Path (Catmull-Rom Spline / Polyline + Flow)

private struct StagePathItemView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let itemColor: Color
    let elapsed: Double
    let isNew: Bool
    let isHighlighted: Bool
    let calm: Bool

    @State private var drawProgress: CGFloat

    init(
        item: StageItem,
        resolved: ResolvedStageTransform,
        transform: StageTransform,
        itemColor: Color,
        elapsed: Double,
        isNew: Bool,
        isHighlighted: Bool,
        calm: Bool
    ) {
        self.item = item
        self.resolved = resolved
        self.transform = transform
        self.itemColor = itemColor
        self.elapsed = elapsed
        self.isNew = isNew
        self.isHighlighted = isHighlighted
        self.calm = calm
        _drawProgress = State(initialValue: (isNew && !calm) ? 0 : 1)
    }

    var body: some View {
        let validInput = item.points.filter(stageIsFinitePoint)
        if validInput.count >= 2 {
            let s = stageSafeScale(transform)
            let strokeW = max(1.2, stagePositiveCG(item.strokeWidth ?? 2.8, fallback: 2.8, min: 0.5) * s)
            let dash: [CGFloat] = item.dashed ? [8 * s, 6 * s] : []
            let glowActive = item.glow || isHighlighted

            let natural = stagePointsBoundsCenter(validInput)
            let deltaX = resolved.logicalCenter.x - natural.x
            let deltaY = resolved.logicalCenter.y - natural.y
            let screenPoints = validInput.map {
                stageToScreen(CGPoint(x: $0.x + deltaX, y: $0.y + deltaY), transform: transform)
            }
            let centroid = stageCentroid(of: screenPoints)
            let transformedPoints = stageTransformPoints(
                screenPoints,
                around: centroid,
                scale: resolved.scaleMul,
                rotationDeg: resolved.rotationDeg
            )
            let curvePath = stageBuildCurvePath(
                points: transformedPoints,
                smooth: item.smooth && transformedPoints.count >= 3,
                closed: item.closed
            )
            let strokeStyle = StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round, dash: dash)
            let clampedProgress = min(max(drawProgress, 0), 1)

            ZStack(alignment: .topLeading) {
                if let fillOpRaw = item.fillOpacity {
                    let fillOp = stageClampedOpacity(fillOpRaw, fallback: 0)
                    if fillOp > 0 {
                        curvePath
                            .fill(itemColor.opacity(fillOp * Double(clampedProgress)))
                    }
                }

                // Subtle contrast halo so curves read cleanly over bright windows.
                curvePath
                    .trim(from: 0, to: clampedProgress)
                    .stroke(
                        Color.black.opacity(0.28),
                        style: StrokeStyle(lineWidth: strokeW + 2.5, lineCap: .round, lineJoin: .round, dash: dash)
                    )

                if isHighlighted {
                    curvePath
                        .trim(from: 0, to: clampedProgress)
                        .stroke(
                            itemColor.opacity(0.45),
                            style: StrokeStyle(lineWidth: strokeW + 6, lineCap: .round, lineJoin: .round)
                        )
                        .blur(radius: 5)
                }

                curvePath
                    .trim(from: 0, to: clampedProgress)
                    .stroke(itemColor, style: strokeStyle)
                    .shadow(
                        color: glowActive ? itemColor.opacity(isHighlighted ? 0.70 : 0.50) : .clear,
                        radius: glowActive ? 10 : 0
                    )

                if item.flow {
                    let phase = calm ? 0 : -CGFloat(elapsed * 64.0) * s
                    curvePath
                        .trim(from: 0, to: clampedProgress)
                        .stroke(
                            Color.white.opacity(0.85),
                            style: StrokeStyle(
                                lineWidth: max(1.5, strokeW * 0.85),
                                lineCap: .round,
                                dash: [14 * s, 26 * s],
                                dashPhase: phase
                            )
                        )
                        .shadow(color: itemColor.opacity(0.90), radius: 6)
                }

                if let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    let midPt = stageSamplePolyline(transformedPoints, at: 0.5)
                    StagePillBadge(text: text, color: itemColor, transform: transform)
                        .position(midPt)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                if drawProgress < 1 {
                    withAnimation(calm ? nil : .easeOut(duration: 0.65)) {
                        drawProgress = 1
                    }
                }
            }
            .onChange(of: calm) {
                if calm { drawProgress = 1 }
            }
        }
    }
}

// MARK: 5. Axes

private struct StageAxesItemView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let accent: Color
    let isHighlighted: Bool

    var body: some View {
        let s = stageSafeScale(transform)
        let ts = stageTextScale(transform)
        let size = stageToScreenSize(
            CGSize(
                width: stagePositiveCG(item.width, fallback: 360, min: 40),
                height: stagePositiveCG(item.height, fallback: 240, min: 40)
            ),
            transform: transform
        )
        let axisColor = item.color?.color(accent: accent) ?? Color.white.opacity(0.86)
        let strokeW = max(1.2, stagePositiveCG(item.strokeWidth ?? 2.0, fallback: 2.0, min: 0.5) * s)
        let margin: CGFloat = 14 * s
        let headLen: CGFloat = max(7, 9 * s)

        let originX: CGFloat
        let originY: CGFloat
        let xStart: CGFloat
        let xEnd = max(margin + 12, size.width - margin)
        let yBottom: CGFloat
        let yTop = margin

        switch item.axesOrigin {
        case .bottomLeft:
            originX = margin
            originY = max(margin + 12, size.height - margin)
            xStart = originX
            yBottom = originY
        case .center:
            originX = size.width * 0.5
            originY = size.height * 0.5
            xStart = margin
            yBottom = max(margin + 12, size.height - margin)
        }

        let gridPath = Path { path in
            guard item.showGrid else { return }
            let xSpan = max(1, xEnd - xStart)
            let ySpan = max(1, yBottom - yTop)
            let divisions = item.axesOrigin == .center ? 6 : 5

            for i in 0...divisions {
                let f = CGFloat(i) / CGFloat(divisions)
                let gx = xStart + xSpan * f
                if abs(gx - originX) > 2 {
                    path.move(to: CGPoint(x: gx, y: yTop))
                    path.addLine(to: CGPoint(x: gx, y: yBottom))
                }
                let gy = yTop + ySpan * f
                if abs(gy - originY) > 2 {
                    path.move(to: CGPoint(x: xStart, y: gy))
                    path.addLine(to: CGPoint(x: xEnd, y: gy))
                }
            }
        }

        let axesPath = Path { path in
            // X-axis
            path.move(to: CGPoint(x: xStart, y: originY))
            path.addLine(to: CGPoint(x: xEnd, y: originY))
            // Y-axis
            path.move(to: CGPoint(x: originX, y: yBottom))
            path.addLine(to: CGPoint(x: originX, y: yTop))

            // Subtle tick marks
            let tickLen: CGFloat = max(3, 3.5 * s)
            let divisions = item.axesOrigin == .center ? 6 : 5
            for i in 1..<divisions {
                let f = CGFloat(i) / CGFloat(divisions)
                let tx = xStart + (xEnd - xStart) * f
                if abs(tx - originX) > 4 && abs(tx - xEnd) > headLen {
                    path.move(to: CGPoint(x: tx, y: originY - tickLen))
                    path.addLine(to: CGPoint(x: tx, y: originY + tickLen))
                }
                let ty = yTop + (yBottom - yTop) * f
                if abs(ty - originY) > 4 && abs(ty - yTop) > headLen {
                    path.move(to: CGPoint(x: originX - tickLen, y: ty))
                    path.addLine(to: CGPoint(x: originX + tickLen, y: ty))
                }
            }
        }

        let xArrow = stageArrowheadPath(
            tip: CGPoint(x: xEnd + 2, y: originY),
            from: CGPoint(x: xStart, y: originY),
            length: headLen
        )
        let yArrow = stageArrowheadPath(
            tip: CGPoint(x: originX, y: yTop - 2),
            from: CGPoint(x: originX, y: yBottom),
            length: headLen
        )

        let xLabelText = item.xLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let yLabelText = item.yLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleText = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return ZStack(alignment: .topLeading) {
            if item.showGrid {
                gridPath.stroke(
                    axisColor.opacity(0.14),
                    style: StrokeStyle(lineWidth: max(0.75, 0.9 * s), dash: [3 * s, 4 * s])
                )
            }

            // Contrast halo
            axesPath.stroke(
                Color.black.opacity(0.32),
                style: StrokeStyle(lineWidth: strokeW + 2.5, lineCap: .round)
            )

            if isHighlighted {
                axesPath
                    .stroke(axisColor.opacity(0.45), style: StrokeStyle(lineWidth: strokeW + 5, lineCap: .round))
                    .blur(radius: 4)
            }

            axesPath.stroke(
                axisColor,
                style: StrokeStyle(lineWidth: strokeW, lineCap: .round)
            )

            xArrow.fill(axisColor)
            yArrow.fill(axisColor)

            if !xLabelText.isEmpty {
                Text(xLabelText)
                    .font(.system(size: 12 * ts, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(0x141416).opacity(0.76), in: Capsule())
                    .fixedSize()
                    .frame(width: max(20, xEnd - xStart), alignment: .trailing)
                    .position(x: xStart + max(20, xEnd - xStart) * 0.5, y: min(size.height - 6, originY + 18 * ts))
            }

            if !yLabelText.isEmpty {
                Text(yLabelText)
                    .font(.system(size: 12 * ts, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(0x141416).opacity(0.76), in: Capsule())
                    .fixedSize()
                    .frame(width: max(20, xEnd - originX - 10), alignment: .leading)
                    .position(x: originX + 10 + max(20, xEnd - originX - 10) * 0.5, y: max(12, yTop + 10 * ts))
            }

            if !titleText.isEmpty {
                Text(titleText)
                    .font(.system(size: 13 * ts, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                    .position(x: size.width * 0.5, y: max(8, yTop - 12 * ts))
            }
        }
        .frame(width: max(40, size.width), height: max(40, size.height))
        .scaleEffect(resolved.scaleMul)
        .rotationEffect(.degrees(resolved.rotationDeg))
        .position(resolved.center)
    }
}

// MARK: 6. Arrow Graphic (shared by 2D Backdrop and 3D Annotation layers)

private struct StageArrowGraphicView: View {
    let item: StageItem
    let geometry: StageArrowGeometry
    let transform: StageTransform
    let itemColor: Color
    let elapsed: Double
    let isNew: Bool
    let isHighlighted: Bool
    let calm: Bool

    @State private var drawProgress: CGFloat

    init(
        item: StageItem,
        geometry: StageArrowGeometry,
        transform: StageTransform,
        itemColor: Color,
        elapsed: Double,
        isNew: Bool,
        isHighlighted: Bool,
        calm: Bool
    ) {
        self.item = item
        self.geometry = geometry
        self.transform = transform
        self.itemColor = itemColor
        self.elapsed = elapsed
        self.isNew = isNew
        self.isHighlighted = isHighlighted
        self.calm = calm
        _drawProgress = State(initialValue: (isNew && !calm) ? 0 : 1)
    }

    var body: some View {
        let s = stageSafeScale(transform)
        let strokeW = max(1.4, stagePositiveCG(item.strokeWidth ?? 2.5, fallback: 2.5, min: 0.5) * s)
        let dash: [CGFloat] = item.dashed ? [7 * s, 5 * s] : []
        let headLen = max(9.5, 11.5 * s + strokeW * 1.1)
        let clampedProgress = min(max(drawProgress, 0), 1)
        let glowActive = item.glow || isHighlighted

        let shaftPath = Path { path in
            path.move(to: geometry.start)
            path.addQuadCurve(to: geometry.end, control: geometry.control)
        }

        let endHead = stageArrowheadPath(tip: geometry.end, from: geometry.control, length: headLen)
        let startHead = item.bidirectional
            ? stageArrowheadPath(tip: geometry.start, from: geometry.control, length: headLen)
            : Path()
        let tipOpacity = clampedProgress > 0.78 ? Double((clampedProgress - 0.78) / 0.22) : 0.0
        let startHeadOpacity = clampedProgress > 0.12 ? 1.0 : Double(clampedProgress / 0.12)
        let labelText = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        ZStack(alignment: .topLeading) {
            // Contrast halo
            shaftPath
                .trim(from: 0, to: clampedProgress)
                .stroke(
                    Color.black.opacity(0.32),
                    style: StrokeStyle(lineWidth: strokeW + 2.6, lineCap: .round, lineJoin: .round, dash: dash)
                )

            if isHighlighted {
                shaftPath
                    .trim(from: 0, to: clampedProgress)
                    .stroke(
                        itemColor.opacity(0.45),
                        style: StrokeStyle(lineWidth: strokeW + 6, lineCap: .round)
                    )
                    .blur(radius: 5)
            }

            shaftPath
                .trim(from: 0, to: clampedProgress)
                .stroke(
                    itemColor,
                    style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round, dash: dash)
                )
                .shadow(
                    color: glowActive ? itemColor.opacity(isHighlighted ? 0.70 : 0.52) : .clear,
                    radius: glowActive ? 10 : 0
                )

            if item.flow {
                let phase = calm ? 0 : -CGFloat(elapsed * 60.0) * s
                shaftPath
                    .trim(from: 0, to: clampedProgress)
                    .stroke(
                        Color.white.opacity(0.88),
                        style: StrokeStyle(
                            lineWidth: max(1.4, strokeW * 0.85),
                            lineCap: .round,
                            dash: [12 * s, 22 * s],
                            dashPhase: phase
                        )
                    )
                    .shadow(color: itemColor.opacity(0.90), radius: 5)
            }

            endHead
                .fill(itemColor)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .opacity(tipOpacity)

            if item.bidirectional {
                startHead
                    .fill(itemColor)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .opacity(startHeadOpacity)
            }

            if !labelText.isEmpty {
                StagePillBadge(text: labelText, color: itemColor, transform: transform)
                    .position(geometry.midpoint)
                    .opacity(clampedProgress > 0.35 ? Double(min(1, (clampedProgress - 0.35) / 0.45)) : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if drawProgress < 1 {
                withAnimation(calm ? nil : .easeOut(duration: 0.65)) {
                    drawProgress = 1
                }
            }
        }
        .onChange(of: calm) {
            if calm { drawProgress = 1 }
        }
    }
}

private struct StagePillBadge: View {
    let text: String
    let color: Color
    let transform: StageTransform

    var body: some View {
        let ts = stageTextScale(transform)
        Text(text)
            .font(.system(size: 12 * ts, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(0x141416).opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.42), lineWidth: 1))
            .shadow(color: .black.opacity(0.36), radius: 6, y: 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: 7. Label

private struct StageLabelItemView: View {
    let item: StageItem
    let position: CGPoint
    let rotationDeg: Double
    let scaleMul: CGFloat
    let transform: StageTransform
    let accent: Color
    let isHighlighted: Bool

    var body: some View {
        let trimmedText = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedSub = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !trimmedText.isEmpty || !trimmedSub.isEmpty {
            let ts = stageTextScale(transform)
            let hasExplicitColor = item.color != nil
            let tintColor = (item.color ?? .white).color(accent: accent)
            let fontSpec: (size: CGFloat, weight: Font.Weight) = switch item.labelSize {
            case .small: (12 * ts, .medium)
            case .medium: (14 * ts, .medium)
            case .large: (19 * ts, .semibold)
            case .title: (26 * ts, .bold)
            }
            let subSize: CGFloat = switch item.labelSize {
            case .small: 10.5 * ts
            case .medium: 11.5 * ts
            case .large: 13 * ts
            case .title: 14.5 * ts
            }
            let cornerRadius: CGFloat = item.labelSize == .title ? 14 : 10
            let glowActive = item.glow || isHighlighted

            VStack(spacing: 2.5) {
                if !trimmedText.isEmpty {
                    Text(trimmedText)
                        .font(.system(size: fontSpec.size, weight: fontSpec.weight))
                        .foregroundStyle(item.pill ? (hasExplicitColor && item.color != .white ? tintColor : .white) : tintColor)
                        .multilineTextAlignment(.center)
                }
                if !trimmedSub.isEmpty {
                    Text(trimmedSub)
                        .font(.system(size: subSize, weight: .regular))
                        .foregroundStyle(.white.opacity(0.76))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, item.pill ? (item.labelSize == .title ? 16 : 12) : 4)
            .padding(.vertical, item.pill ? (item.labelSize == .title ? 8 : 6) : 2)
            .background {
                if item.pill {
                    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color(0x141416).opacity(0.88))
                    }
                    .overlay(
                        shape.strokeBorder(
                            isHighlighted
                                ? tintColor.opacity(0.85)
                                : (hasExplicitColor ? tintColor.opacity(0.36) : .white.opacity(0.16)),
                            lineWidth: isHighlighted ? 1.5 : 1
                        )
                    )
                    .environment(\.colorScheme, .dark)
                }
            }
            .shadow(
                color: glowActive
                    ? tintColor.opacity(isHighlighted ? 0.65 : 0.45)
                    : .black.opacity(item.pill ? 0.34 : 0.72),
                radius: glowActive ? 12 : (item.pill ? 8 : 4),
                y: glowActive ? 0 : 2
            )
            .fixedSize(horizontal: true, vertical: true)
            .scaleEffect(max(0.05, stageFiniteCG(scaleMul, fallback: 1)))
            .rotationEffect(.degrees(stageFinite(rotationDeg)))
            .position(stageSafePoint(position))
        }
    }
}

// MARK: 8. Symbol

private struct StageSymbolItemView: View {
    let item: StageItem
    let resolved: ResolvedStageTransform
    let transform: StageTransform
    let itemColor: Color
    let isHighlighted: Bool

    var body: some View {
        let s = stageSafeScale(transform)
        let ts = stageTextScale(transform)
        let rawSize = min(
            stagePositiveCG(item.width, fallback: 64, min: 14),
            stagePositiveCG(item.height, fallback: 64, min: 14)
        )
        let iconSize = min(max(rawSize * s * 0.72, 18), 220)
        let symbolName = stageResolvedSymbolName(item.symbol)
        let caption = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let glowActive = item.glow || isHighlighted

        VStack(spacing: 5) {
            Image(systemName: symbolName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(itemColor)
                .symbolRenderingMode(.hierarchical)
                .shadow(
                    color: glowActive ? itemColor.opacity(isHighlighted ? 0.75 : 0.55) : .black.opacity(0.45),
                    radius: glowActive ? (isHighlighted ? 14 : 10) : 4,
                    y: glowActive ? 0 : 2
                )

            if !caption.isEmpty || !subtitle.isEmpty {
                VStack(spacing: 1.5) {
                    if !caption.isEmpty {
                        Text(caption)
                            .font(.system(size: 12.5 * ts, weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11 * ts, weight: .regular))
                            .foregroundStyle(.white.opacity(0.74))
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(0x141416).opacity(0.84), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
            }
        }
        .scaleEffect(resolved.scaleMul)
        .rotationEffect(.degrees(resolved.rotationDeg))
        .position(resolved.center)
    }
}

private func stageResolvedSymbolName(_ candidate: String?) -> String {
    guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty,
          NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil else {
        return "sparkles"
    }
    return trimmed
}

// MARK: - 2. StageAnnotationPanel & StageAnnotationView

@MainActor
final class StageAnnotationPanel: NSPanel {
    init(store: StageStore) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(NSWindow.Level.floating.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        contentView = NSHostingView(rootView: StageAnnotationView(store: store))
    }
}

struct StageAnnotationView: View {
    let store: StageStore

    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var transitionActive = false
    @State private var showRotateHint = false
    @State private var shownHintDeckVersion = -1
    @State private var hintTask: Task<Void, Never>? = nil

    var body: some View {
        let state = store.state
        let projections = store.projections
        let scene3DItems = stageSortedItems(state.snapshot.items.filter { $0.kind == .scene3d })
        let sceneIDs = Set(scene3DItems.map(\.id))
        let rawItemsByID = Dictionary(uniqueKeysWithValues: state.snapshot.items.map { ($0.id, $0) })
        let items3DAttached = stageSortedItems(
            state.snapshot.items.filter { stageIs3DAttached($0, sceneIDs: sceneIDs, itemsByID: rawItemsByID) }
        )
        let hasFlowOrMotion = items3DAttached.contains { item in
            if item.flow { return true }
            if let fromID = item.fromID, let target = rawItemsByID[fromID], target.motion != .none { return true }
            if let toID = item.toID, let target = rawItemsByID[toID], target.motion != .none { return true }
            return false
        }
        let hasSpotlight = stageHasSpotlight(state.snapshot)

        ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: calm || (!hasFlowOrMotion && !transitionActive))) { timeline in
                let now = timeline.date
                let rawProgress: Double = (!calm && state.transitionDuration > 0)
                    ? min(1, max(0, now.timeIntervalSince(state.transitionStart) / state.transitionDuration))
                    : 1
                let liveItems = rawProgress < 1
                    ? stageInterpolateItems(state.snapshot.items, from: state.previousItems, progress: stageEaseInOut(rawProgress))
                    : state.snapshot.items
                let itemsByID = Dictionary(uniqueKeysWithValues: liveItems.map { ($0.id, $0) })
                let liveAttached = stageSortedItems(
                    liveItems.filter { stageIs3DAttached($0, sceneIDs: sceneIDs, itemsByID: itemsByID) }
                )

                ZStack(alignment: .topLeading) {
                    ForEach(liveAttached) { item in
                        let isNew = state.snapshot.newItemIDs.contains(item.id)
                        let isHighlighted = stageIs3DAnnotationHighlighted(item, snapshot: state.snapshot)
                        let isDimmed = hasSpotlight && !isHighlighted
                        let baseOpacity = stageClampedOpacity(item.opacity, fallback: 1.0)
                        let effectiveOpacity = isDimmed ? baseOpacity * 0.28 : baseOpacity
                        let flowElapsed = calm ? 0.0 : max(0.0, now.timeIntervalSince(state.motionStarts[item.id] ?? now))

                        Group {
                            if item.kind == .arrow {
                                if let geom = resolve3DArrowScreenGeometry(
                                    item: item,
                                    projections: projections,
                                    sceneIDs: sceneIDs,
                                    itemsByID: itemsByID,
                                    now: now,
                                    motionStarts: state.motionStarts,
                                    transform: state.transform
                                ) {
                                    let itemColor = (item.color ?? .accent).color(accent: state.accent)
                                    StageArrowGraphicView(
                                        item: item,
                                        geometry: geom,
                                        transform: state.transform,
                                        itemColor: itemColor,
                                        elapsed: flowElapsed,
                                        isNew: isNew,
                                        isHighlighted: isHighlighted,
                                        calm: calm
                                    )
                                }
                            } else if item.kind == .label {
                                if let pos = resolve3DLabelScreenPosition(
                                    item: item,
                                    projections: projections,
                                    sceneIDs: sceneIDs,
                                    itemsByID: itemsByID,
                                    now: now,
                                    motionStarts: state.motionStarts,
                                    transform: state.transform
                                ) {
                                    StageEntrance(isNew: isNew, calm: calm) { entranceScale, entranceOpacity in
                                        StageLabelItemView(
                                            item: item,
                                            position: pos,
                                            rotationDeg: item.rotation,
                                            scaleMul: stagePositiveCG(item.scale, fallback: 1, min: 0.05) * entranceScale,
                                            transform: state.transform,
                                            accent: state.accent,
                                            isHighlighted: isHighlighted
                                        )
                                        .opacity(entranceOpacity)
                                    }
                                }
                            }
                        }
                        .opacity(effectiveOpacity)
                        .id("\(state.deckVersion)::3d::\(item.id)")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // Subtle "Drag to rotate" hint below each visible 3D scene
            ForEach(scene3DItems) { sceneItem in
                if !state.dismissed3DHints.contains(sceneItem.id) {
                    let rect = state.transform.toScreenRect(
                        center: CGPoint(
                            x: stageFiniteCG(sceneItem.x, fallback: 500),
                            y: stageFiniteCG(sceneItem.y, fallback: 310)
                        ),
                        size: CGSize(
                            width: stagePositiveCG(sceneItem.width, fallback: 360, min: 40),
                            height: stagePositiveCG(sceneItem.height, fallback: 320, min: 40)
                        )
                    )
                    let maxY = max(24, stageFiniteCG(state.transform.screenSize.height, fallback: 800) - 118)
                    let hintY = min(rect.maxY + 16, maxY)
                    let hintX = stageFiniteCG(rect.midX, fallback: 500)

                    HStack(spacing: 5) {
                        Image(systemName: "hand.draw")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Drag to rotate")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.84))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(0x13141A).opacity(0.80), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                    .position(x: hintX, y: hintY)
                    .opacity(showRotateHint ? 1 : 0)
                    .animation(calm ? nil : .easeInOut(duration: 0.45), value: showRotateHint)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: store.state.stepGeneration) {
            let dur = store.state.transitionDuration
            guard !calm, dur > 0 else {
                transitionActive = false
                return
            }
            transitionActive = true
            try? await Task.sleep(for: .seconds(dur + 0.08))
            guard !Task.isCancelled else { return }
            transitionActive = false
        }
        .onAppear {
            triggerRotateHintIfNeeded(deckVersion: store.state.deckVersion, has3D: !scene3DItems.isEmpty)
        }
        .onChange(of: store.state.deckVersion) {
            shownHintDeckVersion = -1
            let has3D = store.state.snapshot.items.contains { $0.kind == .scene3d }
            triggerRotateHintIfNeeded(deckVersion: store.state.deckVersion, has3D: has3D)
        }
        .onChange(of: scene3DItems.count) { _, newCount in
            if newCount > 0 {
                triggerRotateHintIfNeeded(deckVersion: store.state.deckVersion, has3D: true)
            } else {
                hintTask?.cancel()
                showRotateHint = false
            }
        }
        .onDisappear {
            hintTask?.cancel()
            hintTask = nil
        }
    }

    private func triggerRotateHintIfNeeded(deckVersion: Int, has3D: Bool) {
        guard has3D else {
            hintTask?.cancel()
            showRotateHint = false
            return
        }
        guard shownHintDeckVersion != deckVersion else { return }
        shownHintDeckVersion = deckVersion
        hintTask?.cancel()
        showRotateHint = true
        hintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            showRotateHint = false
        }
    }
}

private func resolve3DLabelScreenPosition(
    item: StageItem,
    projections: [String: Stage3DAnchorPoint],
    sceneIDs: Set<String>,
    itemsByID: [String: StageItem],
    now: Date,
    motionStarts: [String: Date],
    transform: StageTransform
) -> CGPoint? {
    guard let anchorID = item.anchorID else { return nil }
    let s = stageSafeScale(transform)
    let off = stageSafePoint(item.offset)
    if let anchor = projections[anchorID],
       stageIsFinitePoint(anchor.point),
       anchor.radius.isFinite {
        if abs(off.x) < 0.001 && abs(off.y) < 0.001 {
            let r = max(12, anchor.radius)
            return CGPoint(
                x: anchor.point.x + r * 0.72 + 20 * s,
                y: anchor.point.y - r * 0.72 - 18 * s
            )
        }
        return CGPoint(
            x: anchor.point.x + off.x * s,
            y: anchor.point.y + off.y * s
        )
    }
    if let arrow = itemsByID[anchorID],
       arrow.kind == .arrow,
       let geom = resolve3DArrowScreenGeometry(
           item: arrow,
           projections: projections,
           sceneIDs: sceneIDs,
           itemsByID: itemsByID,
           now: now,
           motionStarts: motionStarts,
           transform: transform
       ) {
        return CGPoint(x: geom.midpoint.x + off.x * s, y: geom.midpoint.y + off.y * s)
    }
    return nil
}

private func resolve3DArrowScreenGeometry(
    item: StageItem,
    projections: [String: Stage3DAnchorPoint],
    sceneIDs: Set<String>,
    itemsByID: [String: StageItem],
    now: Date,
    motionStarts: [String: Date],
    transform: StageTransform
) -> StageArrowGeometry? {
    let s = stageSafeScale(transform)

    enum Endpoint {
        case anchor3D(Stage3DAnchorPoint)
        case item2D(StageItem, ResolvedStageTransform)
        case fixed(CGPoint)
    }

    func resolveEndpoint(id: String?, explicit: CGPoint?) -> Endpoint? {
        if let id, !id.isEmpty {
            if stageIs3DReference(id, sceneIDs: sceneIDs) {
                guard let anchor = projections[id],
                      stageIsFinitePoint(anchor.point),
                      anchor.radius.isFinite else {
                    return nil
                }
                return .anchor3D(anchor)
            }
            if let item2D = itemsByID[id] {
                let res = resolveTransform(for: item2D, in: itemsByID, at: now, motionStarts: motionStarts, transform: transform)
                return .item2D(item2D, res)
            }
        }
        if let explicit, stageIsFinitePoint(explicit) {
            return .fixed(stageToScreen(explicit, transform: transform))
        }
        return nil
    }

    guard let startEp = resolveEndpoint(id: item.fromID, explicit: item.from),
          let endEp = resolveEndpoint(id: item.toID, explicit: item.to) else {
        return nil
    }

    func rawPoint(of ep: Endpoint) -> CGPoint {
        switch ep {
        case .anchor3D(let a): a.point
        case .item2D(_, let res): res.center
        case .fixed(let pt): pt
        }
    }

    let s0 = rawPoint(of: startEp)
    let e0 = rawPoint(of: endEp)
    let chord = hypot(e0.x - s0.x, e0.y - s0.y)
    guard chord.isFinite, chord > 4 else { return nil }

    let initialControl = stageQuadControlPoint(from: s0, to: e0, curve: item.curve, scale: s)
    let outVec = CGPoint(x: initialControl.x - s0.x, y: initialControl.y - s0.y)
    let inVec = CGPoint(x: initialControl.x - e0.x, y: initialControl.y - e0.y)

    func clipRadius(of ep: Endpoint, direction: CGPoint) -> CGFloat {
        switch ep {
        case .anchor3D(let a):
            return max(0, a.radius) + 8
        case .item2D(let item2D, let res):
            return stagePerimeterClipDistance(for: item2D, resolved: res, direction: direction) * s
        case .fixed:
            return 0
        }
    }

    let startDir = hypot(outVec.x, outVec.y) > 1e-3 ? outVec : CGPoint(x: e0.x - s0.x, y: e0.y - s0.y)
    let endDir = hypot(inVec.x, inVec.y) > 1e-3 ? inVec : CGPoint(x: s0.x - e0.x, y: s0.y - e0.y)

    var startClip = clipRadius(of: startEp, direction: startDir)
    var endClip = clipRadius(of: endEp, direction: endDir)

    let maxTotalClip = max(0, chord - 10)
    if startClip + endClip > maxTotalClip, (startClip + endClip) > 1e-4 {
        let ratio = maxTotalClip / (startClip + endClip)
        startClip *= ratio
        endClip *= ratio
    }

    let startDirLen = max(1e-4, hypot(startDir.x, startDir.y))
    let endDirLen = max(1e-4, hypot(endDir.x, endDir.y))

    let start = CGPoint(
        x: s0.x + (startDir.x / startDirLen) * startClip,
        y: s0.y + (startDir.y / startDirLen) * startClip
    )
    let end = CGPoint(
        x: e0.x + (endDir.x / endDirLen) * endClip,
        y: e0.y + (endDir.y / endDirLen) * endClip
    )

    guard stageIsFinitePoint(start), stageIsFinitePoint(end) else { return nil }
    let clippedChord = hypot(end.x - start.x, end.y - start.y)
    guard clippedChord.isFinite, clippedChord > 2 else { return nil }

    let control = stageQuadControlPoint(from: start, to: end, curve: item.curve, scale: s)
    let midpoint = stageQuadPoint(start: start, control: control, end: end, t: 0.5)
    return StageArrowGeometry(start: start, control: control, end: end, midpoint: midpoint)
}

// MARK: - 3. StageControlPanel & StageControlPill

@MainActor
final class StageControlPanel: NSPanel {
    private let actions: StageActions
    private let isPlayingProvider: @MainActor () -> Bool

    init(store: StageStore, actions: StageActions) {
        self.actions = actions
        self.isPlayingProvider = { store.state.isPlaying }
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(NSWindow.Level.floating.rawValue + 3)
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = StageControlHostView(rootView: StageControlPill(store: store, actions: actions))
    }

    override var canBecomeKey: Bool { true }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 49: // Space
            actions.onTogglePlay()
            return true
        case 123: // Left Arrow
            actions.onPrevious()
            return true
        case 124: // Right Arrow
            actions.onNext()
            return true
        case 53: // Escape
            if isPlayingProvider() {
                actions.onTogglePlay()
            } else {
                actions.onClose()
            }
            return true
        default:
            return false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleShortcut(event) { return }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleShortcut(event) { super.keyDown(with: event) }
    }

    func position(on screen: NSScreen) {
        let visible = screen.visibleFrame
        guard visible.width.isFinite, visible.height.isFinite,
              visible.width > 0, visible.height > 0 else {
            return
        }
        let width = max(1, min(620, visible.width - 48))
        let height: CGFloat = 92
        let x = visible.midX - width * 0.5
        let y = visible.minY + 20
        setFrame(
            NSRect(x: round(x), y: round(y), width: round(width), height: height),
            display: true
        )
    }
}

@MainActor
final class StageControlHostView: NSHostingView<StageControlPill> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct StageControlPill: View {
    let store: StageStore
    let actions: StageActions

    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let state = store.state
        let pillShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let heading = resolvedHeading(state: state)
        let displayStep = state.stepCount > 0 ? min(max(state.stepIndex + 1, 1), state.stepCount) : 0
        let canPrevious = state.stepCount > 0 && state.stepIndex > 0
        let canNext = state.stepCount > 0 && state.stepIndex < state.stepCount - 1

        VStack(alignment: .leading, spacing: 7) {
            // Compact top row
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(state.accent)
                    .frame(width: 22, height: 22)
                    .background(state.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(state.accent.opacity(0.28), lineWidth: 0.75)
                    )

                Text(heading)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if state.stepCount > 0 {
                    Text("\(displayStep) / \(state.stepCount)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.68))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.08), in: Capsule())
                        .fixedSize()
                }

                if state.isSpeaking && !calm {
                    StageSpeakingEqualizer(accent: state.accent)
                        .accessibilityHidden(true)
                }

                Spacer(minLength: 8)

                if state.stepCount > 0 {
                    stepProgressDots(state: state)
                }
            }

            // Compact bottom row
            HStack(alignment: .center, spacing: 12) {
                Group {
                    let trimmedNarration = state.narration.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedNarration.isEmpty {
                        Text(trimmedNarration)
                            .font(.system(size: 12.5))
                            .lineSpacing(1.5)
                            .lineLimit(2)
                            .foregroundStyle(.white.opacity(0.88))
                    } else if state.stepCount > 0 {
                        Text("Step \(displayStep) of \(state.stepCount)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                    } else {
                        Text("Visual explanation stage")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)

                HStack(spacing: 5) {
                    controlIconButton(
                        systemName: "backward.fill",
                        help: "Previous step",
                        disabled: !canPrevious,
                        action: actions.onPrevious
                    )

                    playPauseButton(state: state)

                    controlIconButton(
                        systemName: "forward.fill",
                        help: "Next step",
                        disabled: !canNext,
                        action: actions.onNext
                    )

                    Rectangle()
                        .fill(.white.opacity(0.12))
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 2)

                    controlIconButton(
                        systemName: state.dimBackdrop ? "circle.lefthalf.filled" : "sun.max",
                        help: "Toggle dimmed backdrop",
                        active: state.dimBackdrop,
                        accent: state.accent,
                        action: actions.onToggleDim
                    )

                    controlIconButton(
                        systemName: "xmark",
                        help: "Close",
                        action: actions.onClose
                    )
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(0x13141A).opacity(0.92)
            }
        }
        .clipShape(pillShape)
        .overlay(pillShape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private func resolvedHeading(state: StageRenderState) -> String {
        if let stepTitle = state.stepTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stepTitle.isEmpty {
            return stepTitle
        }
        let deckTitle = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return deckTitle.isEmpty ? "Stage" : deckTitle
    }

    private func stepProgressDots(state: StageRenderState) -> some View {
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
                        .frame(width: isCurrent ? 16 : 6, height: 6)
                        .padding(.vertical, 5)
                        .padding(.horizontal, 1.5)
                        .contentShape(Rectangle())
                        .animation(calm ? nil : .spring(duration: 0.28, bounce: 0.2), value: state.stepIndex)
                }
                .buttonStyle(.plain)
                .help("Go to step \(index + 1)")
                .accessibilityLabel("Step \(index + 1)")
            }
        }
    }

    private func playPauseButton(state: StageRenderState) -> some View {
        let iconName = state.isPlaying
            ? "pause.fill"
            : (state.isFinished ? "arrow.counterclockwise" : "play.fill")
        let helpText = state.isPlaying
            ? "Pause"
            : (state.isFinished ? "Replay" : "Play")
        let disabled = state.stepCount == 0

        return Button {
            if !state.isPlaying && state.isFinished {
                actions.onReplay()
            } else {
                actions.onTogglePlay()
            }
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 28)
                .background(state.accent.opacity(disabled ? 0.35 : 0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private func controlIconButton(
        systemName: String,
        help: String,
        disabled: Bool = false,
        active: Bool = false,
        accent: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(
                    disabled
                        ? .white.opacity(0.26)
                        : (active ? accent : .white.opacity(0.84))
                )
                .frame(width: 28, height: 28)
                .background(
                    active ? accent.opacity(0.16) : .white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(active ? accent.opacity(0.32) : .white.opacity(0.10), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct StageSpeakingEqualizer: View {
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    let phase = Double(index) * 1.15
                    let level = 0.35 + 0.65 * abs(sin(t * 5.2 + phase))
                    Capsule()
                        .fill(accent)
                        .frame(width: 2.5, height: max(4, 12 * level))
                }
            }
            .frame(height: 12, alignment: .center)
        }
    }
}
