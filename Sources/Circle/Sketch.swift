import AppKit
import SwiftUI
import CircleCore

// MARK: model

/// A sketch line's canvas: shapes, not pixels, stored as JSON in the line's notes field (sealed,
/// synced and merged like any other field). Coordinates are canvas points; the canvas is unbounded.
struct Sketch: Equatable {
    var items: [Item] = []

    struct Item: Codable, Equatable, Identifiable {
        var id: String = Sketch.newID()
        var t: String                                 // pen, rect, ellipse, arrow, text
        var x: Double = 0, y: Double = 0              // box origin; arrow start; pen origin
        var w: Double = 0, h: Double = 0              // box size; arrow end = (x+w, y+h)
        var pts: [[Double]]? = nil                    // pen: points relative to (x, y)
        var text: String? = nil                       // text content, or a shape / arrow label
        var from: String? = nil, to: String? = nil    // arrow ends attached to shapes

        enum CodingKeys: String, CodingKey { case id, t, x, y, w, h, pts, text, from, to }
        init(t: String) { self.t = t }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id) ?? Sketch.newID()
            t = try c.decodeIfPresent(String.self, forKey: .t) ?? "pen"
            x = try c.decodeIfPresent(Double.self, forKey: .x) ?? 0
            y = try c.decodeIfPresent(Double.self, forKey: .y) ?? 0
            w = try c.decodeIfPresent(Double.self, forKey: .w) ?? 0
            h = try c.decodeIfPresent(Double.self, forKey: .h) ?? 0
            pts = try c.decodeIfPresent([[Double]].self, forKey: .pts)
            text = try c.decodeIfPresent(String.self, forKey: .text)
            from = try c.decodeIfPresent(String.self, forKey: .from)
            to = try c.decodeIfPresent(String.self, forKey: .to)
        }
        var isBox: Bool { t == "rect" || t == "ellipse" || t == "text" }
    }

    static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased() }

    private struct File: Codable { var v: Int?; var items: [Item]? }

    static func decode(_ s: String) -> Sketch {
        guard !s.isEmpty, let d = s.data(using: .utf8), let f = try? JSONDecoder().decode(File.self, from: d) else { return Sketch() }
        var items = f.items ?? []
        // v1 (the first pen-only version) stored x in thousandths of a 720pt-wide pad.
        if (f.v ?? 1) < 2 {
            for i in items.indices {
                items[i].pts = items[i].pts?.map { [($0.first ?? 0) / 1000 * 720, $0.count > 1 ? $0[1] : 0] }
            }
        }
        return Sketch(items: items)
    }

    var json: String {
        let f = File(v: 2, items: items)
        return (try? JSONEncoder().encode(f)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    func item(_ id: String?) -> Item? { id.flatMap { i in items.first { $0.id == i } } }

    /// Height of the folded block in the list.
    static func blockHeight(_ notes: String) -> CGFloat { decode(notes).items.isEmpty ? 40 : 128 }
}

// MARK: geometry and drawing (shared by the canvas and the list preview)

@MainActor
enum SketchDraw {
    static let textFont = Fonts.ns(size: 15)
    static let labelFont = Fonts.ns(size: 13)

    static func frame(_ it: Sketch.Item, in s: Sketch) -> NSRect {
        switch it.t {
        case "pen":
            let ps = it.pts ?? []
            guard let f = ps.first else { return NSRect(x: it.x, y: it.y, width: 0, height: 0) }
            var minX = f[0], maxX = f[0], minY = f[1], maxY = f[1]
            for p in ps { minX = min(minX, p[0]); maxX = max(maxX, p[0]); minY = min(minY, p[1]); maxY = max(maxY, p[1]) }
            return NSRect(x: it.x + minX, y: it.y + minY, width: maxX - minX, height: maxY - minY)
        case "arrow":
            let (a, b) = arrowEnds(it, in: s)
            return NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        case "text":
            let sz = textSize(it.text ?? "")
            return NSRect(x: it.x, y: it.y, width: max(it.w, sz.width), height: max(it.h, sz.height))
        default:
            return NSRect(x: it.x, y: it.y, width: it.w, height: it.h)
        }
    }

    static func textSize(_ s: String) -> NSSize {
        let a = NSAttributedString(string: s.isEmpty ? " " : s, attributes: [.font: textFont])
        let r = a.boundingRect(with: NSSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin])
        return NSSize(width: ceil(r.width) + 4, height: ceil(r.height) + 2)
    }

    static func bounds(_ s: Sketch) -> NSRect {
        s.items.reduce(NSRect.null) { $0.union(frame($1, in: s).insetBy(dx: -2, dy: -2)) }
    }

    /// Where an arrow's ends are: attached ends sit on their shape's edge, facing the other end.
    static func arrowEnds(_ a: Sketch.Item, in s: Sketch) -> (NSPoint, NSPoint) {
        var p1 = NSPoint(x: a.x, y: a.y), p2 = NSPoint(x: a.x + a.w, y: a.y + a.h)
        let f = s.item(a.from).map { frame($0, in: s) }, g = s.item(a.to).map { frame($0, in: s) }
        let c1 = f.map { NSPoint(x: $0.midX, y: $0.midY) } ?? p1
        let c2 = g.map { NSPoint(x: $0.midX, y: $0.midY) } ?? p2
        if let f, let it = s.item(a.from) { p1 = edge(f, ellipse: it.t == "ellipse", toward: c2) }
        if let g, let it = s.item(a.to) { p2 = edge(g, ellipse: it.t == "ellipse", toward: c1) }
        return (p1, p2)
    }

    static func edge(_ r: NSRect, ellipse: Bool, toward p: NSPoint) -> NSPoint {
        let box = r.insetBy(dx: -6, dy: -6)
        let c = NSPoint(x: box.midX, y: box.midY)
        let dx = p.x - c.x, dy = p.y - c.y
        let hw = max(1, box.width / 2), hh = max(1, box.height / 2)
        guard abs(dx) > 0.5 || abs(dy) > 0.5 else { return c }
        let t: CGFloat = ellipse ? 1 / sqrt((dx / hw) * (dx / hw) + (dy / hh) * (dy / hh))
                                 : min(abs(dx) > 0.01 ? hw / abs(dx) : .infinity, abs(dy) > 0.01 ? hh / abs(dy) : .infinity)
        return t >= 1 ? c : NSPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    /// The topmost shape (box) under a canvas point.
    static func shape(at p: NSPoint, in s: Sketch, except: String? = nil) -> Sketch.Item? {
        s.items.last { $0.isBox && $0.id != except && frame($0, in: s).insetBy(dx: -4, dy: -4).contains(p) }
    }

    /// The topmost item under a point: shapes by their area, strokes and arrows by distance.
    static func hit(_ p: NSPoint, in s: Sketch, tolerance tol: CGFloat) -> Sketch.Item? {
        for it in s.items.reversed() {
            switch it.t {
            case "pen":
                let ps = (it.pts ?? []).map { NSPoint(x: it.x + $0[0], y: it.y + $0[1]) }
                if ps.count == 1, hypot(ps[0].x - p.x, ps[0].y - p.y) < tol { return it }
                for i in ps.indices.dropFirst() where dist(p, ps[i - 1], ps[i]) < tol { return it }
            case "arrow":
                let (a, b) = arrowEnds(it, in: s)
                if dist(p, a, b) < tol { return it }
            default:
                if frame(it, in: s).insetBy(dx: -tol / 2, dy: -tol / 2).contains(p) { return it }
            }
        }
        return nil
    }

    static func dist(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let l2 = dx * dx + dy * dy
        guard l2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Draws the scene in canvas coordinates (the caller sets up the transform). `width` is the
    /// stroke width at 1x; `editing` skips the label of the item being typed into.
    static func draw(_ s: Sketch, ink: NSColor, width: CGFloat = 1.7, editing: String? = nil) {
        ink.setStroke()
        for it in s.items {
            switch it.t {
            case "pen":
                let ps = (it.pts ?? []).map { NSPoint(x: it.x + $0[0], y: it.y + $0[1]) }
                guard let first = ps.first else { continue }
                let path = NSBezierPath()
                path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round
                path.move(to: first)
                if ps.count == 1 { path.line(to: NSPoint(x: first.x + 0.1, y: first.y)) }
                // Smooth: curve through the midpoints, each corner point as the control.
                for i in 1..<max(1, ps.count) {
                    let mid = NSPoint(x: (ps[i - 1].x + ps[i].x) / 2, y: (ps[i - 1].y + ps[i].y) / 2)
                    path.curve(to: mid, controlPoint: ps[i - 1])
                }
                if ps.count > 1 { path.line(to: ps[ps.count - 1]) }
                path.stroke()
            case "rect", "ellipse":
                let r = NSRect(x: it.x, y: it.y, width: it.w, height: it.h)
                let path = it.t == "rect" ? NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6) : NSBezierPath(ovalIn: r)
                path.lineWidth = width; path.stroke()
                if let l = it.text, !l.isEmpty, editing != it.id { label(l, at: NSPoint(x: r.midX, y: r.midY), ink: ink, width: r.width - 8) }
            case "arrow":
                let (a, b) = arrowEnds(it, in: s)
                let path = NSBezierPath(); path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round
                path.move(to: a); path.line(to: b)
                let ang = atan2(b.y - a.y, b.x - a.x), len: CGFloat = 11, spread: CGFloat = .pi / 7
                if hypot(b.x - a.x, b.y - a.y) > 4 {
                    path.move(to: NSPoint(x: b.x - len * cos(ang - spread), y: b.y - len * sin(ang - spread)))
                    path.line(to: b)
                    path.line(to: NSPoint(x: b.x - len * cos(ang + spread), y: b.y - len * sin(ang + spread)))
                }
                path.stroke()
                if let l = it.text, !l.isEmpty, editing != it.id {
                    label(l, at: NSPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 10), ink: ink, width: 220, backed: true)
                }
            case "text":
                guard editing != it.id else { continue }
                NSAttributedString(string: it.text ?? "", attributes: [.font: textFont, .foregroundColor: ink])
                    .draw(with: NSRect(x: it.x + 2, y: it.y + 1, width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin])
            default: break
            }
        }
    }

    private static func label(_ s: String, at c: NSPoint, ink: NSColor, width: CGFloat, backed: Bool = false) {
        let p = NSMutableParagraphStyle(); p.alignment = .center
        let a = NSAttributedString(string: s, attributes: [.font: labelFont, .foregroundColor: ink, .paragraphStyle: p])
        let w = max(20, width)
        let r = a.boundingRect(with: NSSize(width: w, height: 1000), options: [.usesLineFragmentOrigin])
        let box = NSRect(x: c.x - w / 2, y: c.y - r.height / 2, width: w, height: r.height)
        if backed {
            NSColor.textBackgroundColor.setFill()
            NSRect(x: c.x - r.width / 2 - 3, y: box.minY, width: r.width + 6, height: r.height).fill()
        }
        a.draw(with: box, options: [.usesLineFragmentOrigin])
    }

    /// The folded preview in the list: the whole drawing scaled to fit, never enlarged.
    static func preview(_ s: Sketch, in r: NSRect, ink: NSColor) {
        let b = bounds(s).insetBy(dx: -8, dy: -8)
        guard !b.isNull, b.width > 0, b.height > 0 else { return }
        let k = min(1, r.width / b.width, r.height / b.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: r).addClip()
        let t = NSAffineTransform()
        t.translateX(by: r.minX - b.minX * k, yBy: r.minY + (r.height - b.height * k) / 2 - b.minY * k)
        t.scale(by: k)
        t.concat()
        draw(s, ink: ink, width: 1.7)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: canvas

/// The open canvas: fills the list area. Tools on single keys (V select, P pen, R rectangle,
/// O ellipse, A arrow, T text), drag to draw, select to move and resize, two fingers to pan,
/// pinch or ⌘-scroll to zoom, ⌘Z / ⇧⌘Z undo and redo, esc back to the list.
final class CanvasView: NSView, NSTextFieldDelegate, NSUserInterfaceValidations {
    enum Tool: String, CaseIterable { case select, pen, rect, ellipse, arrow, text }

    var scene: Sketch
    var onChange: ((Sketch) -> Void)?
    var onClose: (() -> Void)?

    private(set) var tool: Tool = .select
    private var selection: Set<String> = []
    private var origin = NSPoint(x: -40, y: -70)   // canvas point at the view's top-left
    private var zoom: CGFloat = 1
    private var history: [Sketch] = [], future: [Sketch] = []
    private var before: Sketch?                     // scene when the current drag began

    private enum Drag {
        case none
        case draw(Sketch.Item)
        case move(start: NSPoint, orig: [String: Sketch.Item], moved: Bool)
        case resize(id: String, corner: Int, orig: Sketch.Item)
        case marquee(NSPoint, NSPoint)
    }
    private var drag: Drag = .none
    private var editor: NSTextField?
    private var editingID: String?

    init(scene: Sketch) {
        self.scene = scene
        super.init(frame: .zero)
        // Start with the drawing in view.
        let b = SketchDraw.bounds(scene)
        if !b.isNull { origin = NSPoint(x: b.minX - 60, y: b.minY - 80) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: coordinates

    private func canvas(_ v: NSPoint) -> NSPoint { NSPoint(x: v.x / zoom + origin.x, y: v.y / zoom + origin.y) }
    private func view(_ c: NSPoint) -> NSPoint { NSPoint(x: (c.x - origin.x) * zoom, y: (c.y - origin.y) * zoom) }
    private func viewRect(_ r: NSRect) -> NSRect {
        let a = view(r.origin)
        return NSRect(x: a.x, y: a.y, width: r.width * zoom, height: r.height * zoom)
    }
    private func point(_ e: NSEvent) -> NSPoint { convert(e.locationInWindow, from: nil) }

    // MARK: edits

    private func commit(_ change: () -> Void) {
        let old = scene
        change()
        guard scene != old else { return }
        history.append(old); future = []
        if history.count > 200 { history.removeFirst() }
        onChange?(scene)
        needsDisplay = true
    }

    private func finishDrag() {
        if let b = before, b != scene {
            history.append(b); future = []
            onChange?(scene)
        }
        before = nil
    }

    @objc func undo(_ sender: Any?) {
        endEditing()
        guard let last = history.popLast() else { NSSound.beep(); return }
        future.append(scene); scene = last
        selection = selection.filter { scene.item($0) != nil }
        onChange?(scene); needsDisplay = true
    }

    @objc func redo(_ sender: Any?) {
        guard let next = future.popLast() else { NSSound.beep(); return }
        history.append(scene); scene = next
        onChange?(scene); needsDisplay = true
    }

    override func selectAll(_ sender: Any?) { selection = Set(scene.items.map(\.id)); needsDisplay = true }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) { return !history.isEmpty }
        if item.action == #selector(redo(_:)) { return !future.isEmpty }
        return true
    }

    private func deleteSelection() {
        guard !selection.isEmpty else { return }
        commit {
            // Arrows attached to a deleted shape keep pointing where they were.
            for i in scene.items.indices where scene.items[i].t == "arrow" {
                let a = scene.items[i]
                if selection.contains(a.from ?? "") || selection.contains(a.to ?? "") {
                    let (p, q) = SketchDraw.arrowEnds(a, in: scene)
                    scene.items[i].x = p.x; scene.items[i].y = p.y; scene.items[i].w = q.x - p.x; scene.items[i].h = q.y - p.y
                    if selection.contains(a.from ?? "") { scene.items[i].from = nil }
                    if selection.contains(a.to ?? "") { scene.items[i].to = nil }
                }
            }
            scene.items.removeAll { selection.contains($0.id) }
        }
        selection = []
    }

    private func setTool(_ t: Tool) {
        endEditing()
        tool = t
        if t != .select { selection = [] }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    // MARK: toolbar

    private let tools: [(Tool, String, String)] = [(.select, "↖", "V"), (.pen, "✎", "P"), (.rect, "▭", "R"),
                                                   (.ellipse, "◯", "O"), (.arrow, "→", "A"), (.text, "T", "T")]
    private func toolbarRects() -> [(Tool, NSRect)] {
        let w: CGFloat = 32, h: CGFloat = 28, gap: CGFloat = 2
        let total = CGFloat(tools.count) * w + CGFloat(tools.count - 1) * gap
        let x0 = (bounds.width - total) / 2
        return tools.enumerated().map { (i, t) in (t.0, NSRect(x: x0 + CGFloat(i) * (w + gap), y: 8, width: w, height: h)) }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .select ? .arrow : tool == .text ? .iBeam : .crosshair)
        for (_, r) in toolbarRects() { addCursorRect(r, cursor: .pointingHand) }
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let v = point(e)
        if let hit = toolbarRects().first(where: { $0.1.contains(v) }) { setTool(hit.0); return }
        endEditing()
        let p = canvas(v)
        before = scene
        switch tool {
        case .select:
            if selection.count == 1, let id = selection.first, let it = scene.item(id), it.isBox, it.t != "text",
               let c = handle(at: v, for: it) {
                drag = .resize(id: id, corner: c, orig: it); return
            }
            if let it = SketchDraw.hit(p, in: scene, tolerance: 8 / zoom) {
                if e.clickCount == 2 { beginEditing(it.id); return }
                if e.modifierFlags.contains(.shift) {
                    if selection.contains(it.id) { selection.remove(it.id) } else { selection.insert(it.id) }
                } else if !selection.contains(it.id) { selection = [it.id] }
                var orig: [String: Sketch.Item] = [:]
                for id in selection { orig[id] = scene.item(id) }
                drag = .move(start: p, orig: orig, moved: false)
            } else {
                if e.clickCount == 2 { before = nil; addText(at: p); return }
                if !e.modifierFlags.contains(.shift) { selection = [] }
                drag = .marquee(p, p)
            }
        case .pen:
            var it = Sketch.Item(t: "pen"); it.x = p.x; it.y = p.y; it.pts = [[0, 0]]
            drag = .draw(it)
        case .rect, .ellipse:
            var it = Sketch.Item(t: tool.rawValue); it.x = p.x; it.y = p.y
            drag = .draw(it)
        case .arrow:
            var it = Sketch.Item(t: "arrow"); it.x = p.x; it.y = p.y
            it.from = SketchDraw.shape(at: p, in: scene)?.id
            drag = .draw(it)
        case .text:
            before = nil
            addText(at: p)
            setTool(.select)
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        let p = canvas(point(e))
        switch drag {
        case .draw(var it):
            switch it.t {
            case "pen":
                let q = [p.x - it.x, p.y - it.y]
                if let last = it.pts?.last, hypot(q[0] - last[0], q[1] - last[1]) * zoom < 2 { return }
                it.pts?.append(q)
            default:
                it.w = p.x - it.x; it.h = p.y - it.y
                if e.modifierFlags.contains(.shift), it.t != "arrow" { let s = max(abs(it.w), abs(it.h)); it.w = it.w < 0 ? -s : s; it.h = it.h < 0 ? -s : s }
            }
            drag = .draw(it)
        case .move(let start, let orig, _):
            let dx = p.x - start.x, dy = p.y - start.y
            for (id, o) in orig {
                guard let i = scene.items.firstIndex(where: { $0.id == id }) else { continue }
                scene.items[i].x = o.x + dx; scene.items[i].y = o.y + dy
                // A moved arrow lets go of shapes that aren't moving with it.
                if o.t == "arrow" {
                    if let f = o.from, orig[f] == nil { let (a, _) = SketchDraw.arrowEnds(o, in: scene); scene.items[i].from = nil; scene.items[i].x = a.x + dx; scene.items[i].y = a.y + dy }
                    if let t = o.to, orig[t] == nil {
                        let (_, b) = SketchDraw.arrowEnds(o, in: scene)
                        scene.items[i].to = nil
                        scene.items[i].w = b.x + dx - scene.items[i].x; scene.items[i].h = b.y + dy - scene.items[i].y
                    }
                }
            }
            drag = .move(start: start, orig: orig, moved: true)
        case .resize(let id, let corner, let o):
            guard let i = scene.items.firstIndex(where: { $0.id == id }) else { break }
            var minX = o.x, minY = o.y, maxX = o.x + o.w, maxY = o.y + o.h
            if corner == 0 || corner == 3 { minX = p.x } else { maxX = p.x }
            if corner == 0 || corner == 1 { minY = p.y } else { maxY = p.y }
            scene.items[i].x = min(minX, maxX); scene.items[i].y = min(minY, maxY)
            scene.items[i].w = max(4, abs(maxX - minX)); scene.items[i].h = max(4, abs(maxY - minY))
        case .marquee(let a, _):
            drag = .marquee(a, p)
        case .none: break
        }
        autoscroll(with: e)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        let p = canvas(point(e))
        switch drag {
        case .draw(var it):
            if it.t == "pen" {
                if (it.pts?.count ?? 0) >= 1 { scene.items.append(it) }
            } else if it.t == "arrow" {
                it.to = SketchDraw.shape(at: p, in: scene, except: it.from)?.id
                if hypot(it.w, it.h) > 6 || it.to != nil { scene.items.append(it); selection = [it.id]; tool = .select }
            } else if abs(it.w) > 4 && abs(it.h) > 4 {
                if it.w < 0 { it.x += it.w; it.w = -it.w }
                if it.h < 0 { it.y += it.h; it.h = -it.h }
                scene.items.append(it); selection = [it.id]; tool = .select
            }
            window?.invalidateCursorRects(for: self)
        case .marquee(let a, let b):
            let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            if r.width > 2 || r.height > 2 {
                for it in scene.items where r.intersects(SketchDraw.frame(it, in: scene)) { selection.insert(it.id) }
            }
        default: break
        }
        drag = .none
        finishDrag()
        needsDisplay = true
    }

    /// Corner handles of a selected shape: 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left.
    private func handleRects(_ it: Sketch.Item) -> [NSRect] {
        let r = viewRect(SketchDraw.frame(it, in: scene)).insetBy(dx: -4, dy: -4)
        let s: CGFloat = 8
        return [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX, y: r.maxY)]
            .map { NSRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }
    private func handle(at v: NSPoint, for it: Sketch.Item) -> Int? {
        handleRects(it).firstIndex { $0.insetBy(dx: -4, dy: -4).contains(v) }
    }

    // MARK: pan and zoom

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command) {
            zoomBy(exp(-e.scrollingDeltaY * 0.01), at: point(e))
        } else {
            origin.x -= e.scrollingDeltaX / zoom; origin.y -= e.scrollingDeltaY / zoom
            needsDisplay = true
        }
        positionEditor()
    }

    override func magnify(with e: NSEvent) { zoomBy(1 + e.magnification, at: point(e)); positionEditor() }

    private func zoomBy(_ f: CGFloat, at v: NSPoint) {
        let c = canvas(v)
        zoom = max(0.2, min(4, zoom * f))
        origin = NSPoint(x: c.x - v.x / zoom, y: c.y - v.y / zoom)
        needsDisplay = true
    }

    // MARK: keys

    override func keyDown(with e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command), shift = e.modifierFlags.contains(.shift)
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch e.keyCode {
        case 53:  // esc: drop the selection first, then leave
            if !selection.isEmpty { selection = []; needsDisplay = true } else if tool != .select { setTool(.select) } else { onClose?() }
            return
        case 51, 117: deleteSelection(); return
        case 36, 76:  // ↩ types into the selected shape or arrow
            if selection.count == 1, let id = selection.first { beginEditing(id) }
            return
        case 123, 124, 125, 126:
            guard !selection.isEmpty else { return }
            let d: CGFloat = shift ? 10 : 1
            let (dx, dy): (CGFloat, CGFloat) = e.keyCode == 123 ? (-d, 0) : e.keyCode == 124 ? (d, 0) : e.keyCode == 125 ? (0, d) : (0, -d)
            commit { for i in scene.items.indices where selection.contains(scene.items[i].id) { scene.items[i].x += dx; scene.items[i].y += dy } }
            return
        default: break
        }
        if cmd {
            if ch == "z" { shift ? redo(nil) : undo(nil); return }
            if ch == "a" { selectAll(nil); return }
            return super.keyDown(with: e)
        }
        switch ch {
        case "v", "1": setTool(.select)
        case "p", "2": setTool(.pen)
        case "r", "3": setTool(.rect)
        case "o", "4": setTool(.ellipse)
        case "a", "5": setTool(.arrow)
        case "t", "6": setTool(.text)
        default: super.keyDown(with: e)
        }
    }

    // MARK: text

    private func addText(at p: NSPoint) {
        var it = Sketch.Item(t: "text"); it.x = p.x; it.y = p.y - 10; it.text = ""
        before = scene   // so the new text is one undo step (and an empty one leaves no trace)
        scene.items.append(it)
        beginEditing(it.id, isNew: true)
    }

    private var editingIsNew = false

    private func beginEditing(_ id: String, isNew: Bool = false) {
        endEditing()
        guard let it = scene.item(id), it.t != "pen" else { return }
        editingID = id
        editingIsNew = isNew
        if !isNew { before = scene }   // (a new text item already set it)
        let f = NSTextField(string: it.text ?? "")
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.font = it.t == "text" ? SketchDraw.textFont : SketchDraw.labelFont
        f.alignment = it.t == "text" ? .left : .center
        f.textColor = .labelColor
        f.delegate = self
        f.cell?.wraps = false; f.cell?.isScrollable = true
        editor = f
        addSubview(f)
        positionEditor()
        window?.makeFirstResponder(f)
        selection = [id]
        needsDisplay = true
    }

    private func positionEditor() {
        guard let f = editor, let id = editingID, let it = scene.item(id) else { return }
        let r: NSRect
        switch it.t {
        case "text":
            let sz = SketchDraw.textSize(f.stringValue)
            r = viewRect(NSRect(x: it.x, y: it.y, width: max(160, sz.width + 40), height: sz.height + 4))
        case "arrow":
            let (a, b) = SketchDraw.arrowEnds(it, in: scene)
            r = viewRect(NSRect(x: (a.x + b.x) / 2 - 110, y: (a.y + b.y) / 2 - 20, width: 220, height: 22))
        default:
            let fr = SketchDraw.frame(it, in: scene)
            r = viewRect(NSRect(x: fr.minX + 4, y: fr.midY - 11, width: max(40, fr.width - 8), height: 22))
        }
        f.frame = r
        f.font = (it.t == "text" ? SketchDraw.textFont : SketchDraw.labelFont).withSize((it.t == "text" ? 15 : 13) * zoom)
    }

    func controlTextDidChange(_ n: Notification) { positionEditor() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(cancelOperation(_:)) || sel == #selector(insertNewline(_:)) { endEditing(); window?.makeFirstResponder(self); return true }
        return false
    }

    func controlTextDidEndEditing(_ n: Notification) { endEditing() }

    private func endEditing() {
        guard let f = editor, let id = editingID else { return }
        editor = nil; editingID = nil
        let text = f.stringValue
        f.removeFromSuperview()
        if let i = scene.items.firstIndex(where: { $0.id == id }) {
            if scene.items[i].t == "text" && text.trimmingCharacters(in: .whitespaces).isEmpty {
                scene.items.remove(at: i); selection.remove(id)
            } else {
                scene.items[i].text = text.isEmpty ? nil : text
                if scene.items[i].t == "text" { let sz = SketchDraw.textSize(text); scene.items[i].w = sz.width; scene.items[i].h = sz.height }
            }
        }
        finishDrag()
        editingIsNew = false
        needsDisplay = true
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()

        // Dot grid, every 24 canvas points, when it isn't too dense.
        if zoom >= 0.45 {
            NSColor.ink(0.12).setFill()
            let step: CGFloat = 24
            let c0 = canvas(.zero), c1 = canvas(NSPoint(x: bounds.maxX, y: bounds.maxY))
            var x = floor(c0.x / step) * step
            while x <= c1.x {
                var y = floor(c0.y / step) * step
                while y <= c1.y {
                    let v = view(NSPoint(x: x, y: y))
                    NSRect(x: v.x - 0.75, y: v.y - 0.75, width: 1.5, height: 1.5).fill()
                    y += step
                }
                x += step
            }
        }

        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.scale(by: zoom)
        t.translateX(by: -origin.x, yBy: -origin.y)
        t.concat()
        var shown = scene
        if case .draw(let it) = drag { shown.items.append(normalizedPreview(it)) }
        SketchDraw.draw(shown, ink: .labelColor, editing: editingID)
        NSGraphicsContext.restoreGraphicsState()

        // Selection.
        Theme.nsAccent.setStroke()
        for id in selection {
            guard let it = scene.item(id) else { continue }
            let r = viewRect(SketchDraw.frame(it, in: scene)).insetBy(dx: -4, dy: -4)
            let path = NSBezierPath(rect: r); path.lineWidth = 1
            path.setLineDash([4, 3], count: 2, phase: 0); path.stroke()
        }
        if selection.count == 1, let it = scene.item(selection.first), it.isBox, it.t != "text" {
            for h in handleRects(it) {
                NSColor.textBackgroundColor.setFill(); h.fill()
                let p = NSBezierPath(rect: h); p.lineWidth = 1; p.stroke()
            }
        }
        if case .marquee(let a, let b) = drag {
            let r = viewRect(NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
            Theme.nsAccent.withAlphaComponent(0.08).setFill(); r.fill()
            let p = NSBezierPath(rect: r); p.lineWidth = 1; p.stroke()
        }

        // Toolbar.
        let bar = toolbarRects()
        if let first = bar.first?.1, let last = bar.last?.1 {
            let back = NSRect(x: first.minX - 4, y: first.minY - 3, width: last.maxX - first.minX + 8, height: first.height + 6)
            let bp = NSBezierPath(roundedRect: back, xRadius: 8, yRadius: 8)
            NSColor.ink(0.06).setFill(); bp.fill()
        }
        for (i, (tl, r)) in bar.enumerated() {
            if tl == tool {
                NSColor.ink(0.12).setFill()
                NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            }
            let p = NSMutableParagraphStyle(); p.alignment = .center
            let a = NSAttributedString(string: tools[i].1, attributes: [.font: NSFont.systemFont(ofSize: 15),
                                                                         .foregroundColor: tl == tool ? NSColor.labelColor : NSColor.ink(0.55),
                                                                         .paragraphStyle: p])
            a.draw(in: NSRect(x: r.minX, y: r.minY + 4, width: r.width, height: r.height))
            let k = NSAttributedString(string: tools[i].2, attributes: [.font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor.ink(0.35)])
            k.draw(at: NSPoint(x: r.maxX - 9, y: r.maxY - 11))
        }
        let hint = NSAttributedString(string: "esc back to list", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.ink(0.3)])
        hint.draw(at: NSPoint(x: bounds.maxX - hint.size().width - 14, y: 14))
        if scene.items.isEmpty, case .none = drag {
            let empty = NSAttributedString(string: "P to draw · R O A for shapes and arrows · T or double-click for text",
                                           attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.ink(0.3)])
            empty.draw(at: NSPoint(x: (bounds.width - empty.size().width) / 2, y: bounds.midY - 8))
        }
    }

    private func normalizedPreview(_ it: Sketch.Item) -> Sketch.Item {
        guard it.isBox else { return it }
        var n = it
        if n.w < 0 { n.x += n.w; n.w = -n.w }
        if n.h < 0 { n.y += n.h; n.h = -n.h }
        return n
    }
}

/// SwiftUI host for the open canvas over the list.
struct CanvasHost: NSViewRepresentable {
    let id: String
    let app: AppModel

    func makeNSView(context: Context) -> CanvasView {
        let v = CanvasView(scene: Sketch.decode(app.store.todo(id)?.notes ?? ""))
        let id = id, app = app
        v.onChange = { k in app.store.setNotes(id, k.json) }
        v.onClose = { app.closeCanvas() }
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }

    func updateNSView(_ v: CanvasView, context: Context) {}
}
