import SwiftUI
import AppKit
import CircleCore

// Circle as a notes app: a sidebar (vault, folders, Tasks), a list of notes, and a page.
// A note is a "page" row; its body is markdown in the row's notes field, so it rides the same
// encrypted sync as everything else. On the page, markdown never shows: checklists are big
// circles, headings are just bigger text, sketches are drawings.

// MARK: markdown <-> page

extension NSAttributedString.Key {
    static let noteBlock = NSAttributedString.Key("circleNoteBlock")   // String: title h1 h2 body check checked bullet sketch
}

enum NoteBlock: String {
    case title, h1, h2, body, check, checked, bullet, sketch
    var isList: Bool { self == .check || self == .checked || self == .bullet }
}

@MainActor
enum NoteDoc {
    static var k: CGFloat { CGFloat(Settings.shared.fontSize) / 13.5 }   // ⌘+ / ⌘- zoom notes too

    static func font(_ b: NoteBlock) -> NSFont {
        switch b {
        case .title: return Theme.serif(round(30 * k), .semibold)
        case .h1: return Theme.serif(round(22 * k), .semibold)
        case .h2: return .systemFont(ofSize: round(17.5 * k), weight: .semibold)
        default: return .systemFont(ofSize: round(16 * k))
        }
    }

    static var checkIndent: CGFloat { round(34 * k) }
    static var bulletIndent: CGFloat { round(24 * k) }

    static func paragraph(_ b: NoteBlock) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4 * k
        switch b {
        case .title: p.paragraphSpacing = 12 * k
        case .h1: p.paragraphSpacingBefore = 10 * k; p.paragraphSpacing = 6 * k
        case .h2: p.paragraphSpacingBefore = 8 * k; p.paragraphSpacing = 5 * k
        case .check, .checked: p.firstLineHeadIndent = checkIndent; p.headIndent = checkIndent; p.paragraphSpacing = 10 * k
        case .bullet: p.firstLineHeadIndent = bulletIndent; p.headIndent = bulletIndent; p.paragraphSpacing = 6 * k
        case .sketch: p.paragraphSpacing = 12 * k; p.paragraphSpacingBefore = 4 * k
        case .body: p.paragraphSpacing = 8 * k
        }
        return p
    }

    static func attributes(_ b: NoteBlock) -> [NSAttributedString.Key: Any] {
        [.font: font(b), .paragraphStyle: paragraph(b), .noteBlock: b.rawValue,
         .foregroundColor: b == .checked ? NSColor.secondaryLabelColor : NSColor.labelColor]
    }

    static let sketchLine = try! NSRegularExpression(pattern: #"^!\[sketch\]\(sketch:([A-Za-z0-9_-]+)\)\s*$"#)

    static func parse(_ body: String, titled: Bool = true) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let lines = body.isEmpty ? [""] : body.components(separatedBy: "\n")
        for (i, raw) in lines.enumerated() {
            var line = raw, block = NoteBlock.body
            if i == 0 && titled {
                block = .title
                if line.hasPrefix("# ") { line.removeFirst(2) }
            } else if line.hasPrefix("- [ ] ") { block = .check; line.removeFirst(6) }
            else if line.hasPrefix("[ ] ") { block = .check; line.removeFirst(4) }
            else if line.hasPrefix("[] ") { block = .check; line.removeFirst(3) }
            else if line.lowercased().hasPrefix("- [x] ") { block = .checked; line.removeFirst(6) }
            else if line.hasPrefix("## ") { block = .h2; line.removeFirst(3) }
            else if line.hasPrefix("# ") { block = .h1; line.removeFirst(2) }
            else if line.hasPrefix("- ") || line.hasPrefix("* ") { block = .bullet; line.removeFirst(2) }
            else if let m = sketchLine.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                let id = (line as NSString).substring(with: m.range(at: 1))
                let a = NSTextAttachment()
                a.attachmentCell = SketchCell(sketchID: id)
                let s = NSMutableAttributedString(attributedString: NSAttributedString(attachment: a))
                s.addAttributes(attributes(.sketch), range: NSRange(location: 0, length: s.length))
                out.append(s)
                if i < lines.count - 1 { out.append(NSAttributedString(string: "\n", attributes: attributes(.sketch))) }
                continue
            }
            out.append(NSAttributedString(string: line, attributes: attributes(block)))
            if i < lines.count - 1 { out.append(NSAttributedString(string: "\n", attributes: attributes(block))) }
        }
        return out
    }

    static func serialize(_ ts: NSAttributedString, titled: Bool = true) -> String {
        let s = ts.string as NSString
        var lines: [String] = []
        var loc = 0
        repeat {
            let pr = s.paragraphRange(for: NSRange(location: loc, length: 0))
            var text = s.substring(with: pr)
            if text.hasSuffix("\n") { text.removeLast() }
            let block = pr.length > 0 ? NoteBlock(rawValue: ts.attribute(.noteBlock, at: pr.location, effectiveRange: nil) as? String ?? "") ?? .body : .body
            if text.contains("\u{FFFC}"), pr.length > 0,
               let att = ts.attribute(.attachment, at: pr.location, effectiveRange: nil) as? NSTextAttachment,
               let cell = att.attachmentCell as? SketchCell {
                lines.append("![sketch](sketch:\(cell.sketchID))")
            } else {
                let t = text.replacingOccurrences(of: "\u{FFFC}", with: "")
                if pr.location == 0 && titled { lines.append(t) }
                else {
                    switch block {
                    case .check: lines.append("- [ ] " + t)
                    case .checked: lines.append("- [x] " + t)
                    case .h1: lines.append("# " + t)
                    case .h2: lines.append("## " + t)
                    case .bullet: lines.append("- " + t)
                    default: lines.append(t)
                    }
                }
            }
            loc = NSMaxRange(pr)
        } while loc < s.length
        if s.length > 0 && s.hasSuffix("\n") { lines.append("") }
        // A note that is just an empty title is empty.
        let body = lines.joined(separator: "\n")
        return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : body
    }
}

/// A sketch inside a page: its live preview; click to open the canvas.
final class SketchCell: NSTextAttachmentCell {
    let sketchID: String
    init(sketchID: String) { self.sketchID = sketchID; super.init(textCell: "") }
    required init(coder: NSCoder) { fatalError() }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let w = max(160, min(lineFrag.width - 6, 700))
        return NSRect(x: 0, y: 0, width: w, height: 200)
    }

    override func cellBaselineOffset() -> NSPoint { .zero }

    override func draw(withFrame f: NSRect, in controlView: NSView?) {
        MainActor.assumeIsolated {
            let box = NSBezierPath(roundedRect: f.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
            NSColor.ink(0.035).setFill(); box.fill()
            NSColor.ink(0.1).setStroke(); box.lineWidth = 1; box.stroke()
            let k = Sketch.decode(AppModel.shared.store.todo(sketchID)?.notes ?? "")
            if k.items.isEmpty {
                let p = NSMutableParagraphStyle(); p.alignment = .center
                NSAttributedString(string: "Empty sketch · click to draw",
                                   attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p])
                    .draw(in: NSRect(x: f.minX, y: f.midY - 9, width: f.width, height: 20))
            } else {
                SketchDraw.preview(k, in: f.insetBy(dx: 14, dy: 12), ink: .labelColor)
            }
        }
    }

    override func wantsToTrackMouse() -> Bool { true }
    override func trackMouse(with e: NSEvent, in cellFrame: NSRect, of controlView: NSView?, untilMouseUp flag: Bool) -> Bool {
        let id = sketchID
        MainActor.assumeIsolated { AppModel.shared.noteEditor?.flush(); AppModel.shared.openCanvas(id) }
        return true
    }
}

// MARK: the page editor

final class NoteTextView: NSTextView {
    weak var controller: NoteEditorController?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        controller?.drawMarkers(in: rect)
    }

    override func mouseDown(with e: NSEvent) {
        if controller?.clickMarker(at: convert(e.locationInWindow, from: nil)) == true { return }
        super.mouseDown(with: e)
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        controller?.updateInsets()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        controller?.markerRects().forEach { addCursorRect($0, cursor: .pointingHand) }
    }
}

@MainActor
final class NoteEditorController: NSObject, NSTextViewDelegate {
    let app: AppModel
    weak var textView: NoteTextView?
    private(set) var noteID: String?
    private var lastSaved = ""
    private var saveTimer: Timer?
    private var lastEdit = Date.distantPast
    private var applying = false
    private var editRange: NSRange?
    private var newParagraphBlock: NoteBlock?
    private var zoomKey: CGFloat = 0
    var lastFocusToken = 0
    /// Regular notes have a title line; a day's page doesn't (its date is shown above it).
    private(set) var titled = true
    /// The little ring that spreads out when a checkbox fills.
    private var pulse: (center: NSPoint, start: Date)?
    private var pulseTimer: Timer?

    init(app: AppModel) { self.app = app }

    private var ts: NSTextStorage? { textView?.textStorage }

    // MARK: load / save

    func load(_ id: String?) {
        flush()
        noteID = id
        titled = id.map { Store.dayKey(fromID: $0) == nil } ?? true
        zoomKey = NoteDoc.k
        let t = app.store.todo(id)
        let body = t?.deleted == false ? t?.notes ?? "" : ""
        lastSaved = body
        guard let tv = textView, let ts else { return }
        applying = true
        ts.setAttributedString(NoteDoc.parse(body, titled: titled))
        tv.typingAttributes = NoteDoc.attributes(body.isEmpty && titled ? .title : .body)
        tv.setSelectedRange(NSRange(location: body.isEmpty ? 0 : 0, length: 0))
        tv.undoManager?.removeAllActions()
        applying = false
        tv.scroll(.zero)
        tv.needsDisplay = true
        tv.window?.invalidateCursorRects(for: tv)
    }

    func flush() {
        saveTimer?.invalidate(); saveTimer = nil
        saveNow()
    }

    private func saveNow() {
        guard let id = noteID, let ts else { return }
        let body = NoteDoc.serialize(ts, titled: titled)
        guard body != lastSaved else { return }
        lastSaved = body
        app.store.savePage(id, body: body)
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    /// The store changed: pick up the note if it was edited elsewhere (synced) and we're not typing.
    func storeChanged() {
        guard let id = noteID, let tv = textView else { return }
        if NoteDoc.k != zoomKey { restyleAll(); zoomKey = NoteDoc.k }
        tv.needsDisplay = true   // sketch previews may have changed
        let row = app.store.todo(id)
        let remote = row?.deleted == false ? row?.notes ?? "" : ""
        guard remote != lastSaved, Date().timeIntervalSince(lastEdit) > 2, !tv.hasMarkedText() else { return }
        let sel = tv.selectedRange()
        lastSaved = remote
        applying = true
        ts?.setAttributedString(NoteDoc.parse(remote, titled: titled))
        tv.setSelectedRange(NSRange(location: min(sel.location, ts?.length ?? 0), length: 0))
        applying = false
    }

    /// Pick up a change made outside the editor right now (e.g. items brought over from earlier days).
    func forceReload() {
        flush()
        lastEdit = .distantPast
        lastSaved = "\u{0}"
        storeChanged()
    }

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }

    // MARK: paragraphs

    private func paragraphs(in r: NSRange) -> [NSRange] {
        guard let ts else { return [] }
        let s = ts.string as NSString
        var out: [NSRange] = []
        var loc = min(r.location, s.length)
        let end = min(NSMaxRange(r), s.length)
        repeat {
            let pr = s.paragraphRange(for: NSRange(location: loc, length: 0))
            out.append(pr)
            loc = NSMaxRange(pr)
        } while loc < end
        return out
    }

    private func block(at pr: NSRange) -> NoteBlock {
        if pr.location == 0 && titled { return .title }
        guard let ts, pr.location < ts.length else {
            return NoteBlock(rawValue: textView?.typingAttributes[.noteBlock] as? String ?? "") ?? .body
        }
        let b = NoteBlock(rawValue: ts.attribute(.noteBlock, at: pr.location, effectiveRange: nil) as? String ?? "") ?? .body
        return b == .title ? .body : b
    }

    private func text(of pr: NSRange) -> String {
        guard let ts else { return "" }
        var t = (ts.string as NSString).substring(with: pr)
        if t.hasSuffix("\n") { t.removeLast() }
        return t
    }

    private func setBlock(_ b: NoteBlock, for pr: NSRange) {
        guard let ts, let tv = textView else { return }
        let r = NSRange(location: pr.location, length: min(pr.length, ts.length - pr.location))
        applying = true
        if r.length > 0 {
            ts.beginEditing()
            ts.addAttributes(NoteDoc.attributes(b), range: r)
            ts.endEditing()
        }
        let caret = tv.selectedRange().location
        if caret >= pr.location && caret <= NSMaxRange(pr) { tv.typingAttributes = NoteDoc.attributes(b) }
        applying = false
        tv.needsDisplay = true
        tv.window?.invalidateCursorRects(for: tv)
    }

    private func restyle(_ r: NSRange) {
        for pr in paragraphs(in: r) { setBlock(block(at: pr), for: pr) }
    }

    func restyleAll() {
        guard let ts else { return }
        restyle(NSRange(location: 0, length: ts.length))
    }

    private var caretParagraph: NSRange? {
        guard let tv = textView, let ts else { return nil }
        return (ts.string as NSString).paragraphRange(for: NSRange(location: min(tv.selectedRange().location, ts.length), length: 0))
    }

    // MARK: editing rules

    func textView(_ tv: NSTextView, shouldChangeTextIn r: NSRange, replacementString s: String?) -> Bool {
        guard !applying, let s, let ts else { return true }
        let str = ts.string as NSString
        if s == "\n" {
            let pr = str.paragraphRange(for: NSRange(location: r.location, length: 0))
            let b = block(at: pr)
            // ↩ on an empty list line ends the list.
            if b.isList && text(of: pr).trimmingCharacters(in: .whitespaces).isEmpty {
                setBlock(.body, for: pr); return false
            }
            newParagraphBlock = b == .checked ? .check : b.isList ? b : .body
        }
        // ⌫ at the start of a list line or heading turns it back into plain text first.
        if s.isEmpty, r.length == 1, r.location < str.length, str.character(at: r.location) == 10,
           tv.selectedRange().length == 0, tv.selectedRange().location == r.location + 1 {
            let pr = str.paragraphRange(for: NSRange(location: r.location + 1, length: 0))
            let b = block(at: pr)
            if b != .body && b != .title && b != .sketch { setBlock(.body, for: pr); return false }
        }
        editRange = NSRange(location: r.location, length: (s as NSString).length)
        return true
    }

    func textDidChange(_ n: Notification) {
        guard !applying, let tv = textView else { return }
        lastEdit = Date()
        if let nb = newParagraphBlock, let pr = caretParagraph {
            newParagraphBlock = nil
            setBlock(nb, for: pr)
            // The line that was split keeps its own look.
            if pr.location > 0, let prev = paragraphs(in: NSRange(location: pr.location - 1, length: 0)).first { restyle(prev) }
        } else if let r = editRange {
            restyle(NSRange(location: max(0, r.location - 1), length: r.length + 1))
        }
        let touched = editRange
        editRange = nil
        markdownShortcuts(in: touched ?? caretParagraph ?? NSRange(location: 0, length: 0))
        scheduleSave()
        tv.needsDisplay = true
    }

    /// "[] ", "- ", "# " or "## " at the start of a line turns it into that and the marker goes away:
    /// as you type it, and on every line of something pasted.
    private func markdownShortcuts(in range: NSRange) {
        guard let tv = textView, let ts else { return }
        let rules: [(String, NoteBlock)] = [("- [ ] ", .check), ("[ ] ", .check), ("[] ", .check), ("- [x] ", .checked), ("- [X] ", .checked),
                                            ("## ", .h2), ("# ", .h1), ("- ", .bullet), ("* ", .bullet)]
        var caret = tv.selectedRange().location
        // Last paragraph first, so earlier ranges stay valid as markers are removed.
        for pr in paragraphs(in: range).reversed() where (pr.location > 0 || !titled) && block(at: pr) == .body {
            let t = text(of: pr)
            guard let (prefix, b) = rules.first(where: { t.hasPrefix($0.0) }) else { continue }
            let len = (prefix as NSString).length
            // While typing, only once the marker is complete (the caret is past it).
            if caret >= pr.location && caret < pr.location + len && caret <= NSMaxRange(pr) { continue }
            applying = true
            let r = NSRange(location: pr.location, length: len)
            if tv.shouldChangeText(in: r, replacementString: "") {
                ts.replaceCharacters(in: r, with: "")
                tv.didChangeText()
            }
            applying = false
            if caret > pr.location { caret -= min(len, caret - pr.location) }
            let npr = (ts.string as NSString).paragraphRange(for: NSRange(location: pr.location, length: 0))
            setBlock(b, for: npr)
        }
        tv.setSelectedRange(NSRange(location: min(caret, ts.length), length: 0))
    }

    func textViewDidChangeSelection(_ n: Notification) {
        guard !applying, let tv = textView, let pr = caretParagraph else { return }
        tv.typingAttributes = NoteDoc.attributes(block(at: pr))
    }

    // MARK: commands (toolbar, Format menu)

    private func selectedParagraphs() -> [NSRange] {
        guard let tv = textView else { return [] }
        return paragraphs(in: tv.selectedRange()).filter { $0.location > 0 || !titled }
    }

    func toggle(_ b: NoteBlock) {
        let prs = selectedParagraphs()
        guard !prs.isEmpty else { return }
        let all = prs.allSatisfy { block(at: $0) == b || (b == .check && block(at: $0) == .checked) }
        for pr in prs { setBlock(all ? .body : b, for: pr) }
        lastEdit = Date(); scheduleSave()
    }

    func toggleChecked() {
        for pr in selectedParagraphs() {
            let b = block(at: pr)
            if b == .check { setBlock(.checked, for: pr) } else if b == .checked { setBlock(.check, for: pr) }
        }
        lastEdit = Date(); scheduleSave()
    }

    /// A new sketch below the current line, opened right away.
    func insertSketch() {
        guard let id = noteID, let tv = textView, let ts, let pr = caretParagraph else { return }
        let sk = app.store.newSketch(in: id)
        let a = NSTextAttachment()
        a.attachmentCell = SketchCell(sketchID: sk.id)
        let piece = NSMutableAttributedString(string: "\n", attributes: NoteDoc.attributes(block(at: pr)))
        let att = NSMutableAttributedString(attributedString: NSAttributedString(attachment: a))
        att.addAttributes(NoteDoc.attributes(.sketch), range: NSRange(location: 0, length: att.length))
        piece.append(att)
        let end = NSMaxRange(pr) - ((ts.string as NSString).substring(with: pr).hasSuffix("\n") ? 1 : 0)
        let insertAt = NSRange(location: end, length: 0)
        if tv.shouldChangeText(in: insertAt, replacementString: piece.string) {
            applying = true
            ts.replaceCharacters(in: insertAt, with: piece)
            // A line to keep typing on after the drawing.
            if NSMaxRange(insertAt) + piece.length >= ts.length {
                ts.append(NSAttributedString(string: "\n", attributes: NoteDoc.attributes(.body)))
            }
            applying = false
            tv.didChangeText()
        }
        flush()
        app.openCanvas(sk.id)
    }

    // MARK: checkboxes and bullets

    private func visibleParagraphs(_ rect: NSRect) -> [NSRange] {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let ts, ts.length > 0 else { return [] }
        let o = tv.textContainerOrigin
        let g = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let c = lm.characterRange(forGlyphRange: g, actualGlyphRange: nil)
        return paragraphs(in: c)
    }

    /// Center of a list marker: on the first line of the paragraph, left of its text.
    private func markerCenter(_ pr: NSRange, _ b: NoteBlock) -> NSPoint? {
        guard let tv = textView, let lm = tv.layoutManager, let ts else { return nil }
        let o = tv.textContainerOrigin
        let f = NoteDoc.font(b)
        let rect: NSRect, baseline: CGFloat
        if pr.location < ts.length {
            let gi = lm.glyphIndexForCharacter(at: pr.location)
            rect = lm.lineFragmentRect(forGlyphAt: gi, effectiveRange: nil)
            baseline = rect.minY + lm.location(forGlyphAt: gi).y
        } else {
            rect = lm.extraLineFragmentRect
            guard !rect.isEmpty else { return nil }
            baseline = rect.minY + lm.defaultBaselineOffset(for: f)
        }
        let indent = b == .bullet ? NoteDoc.bulletIndent : NoteDoc.checkIndent
        return NSPoint(x: o.x + indent * 0.42, y: o.y + baseline - f.xHeight / 2)
    }

    private var checkSize: CGFloat { round(19 * NoteDoc.k) }

    func markerRects() -> [NSRect] {
        guard let tv = textView else { return [] }
        return visibleParagraphs(tv.visibleRect).compactMap { pr in
            let b = block(at: pr)
            guard b == .check || b == .checked, let c = markerCenter(pr, b) else { return nil }
            let s = checkSize + 14
            return NSRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s)
        }
    }

    func drawMarkers(in rect: NSRect) {
        var prs = visibleParagraphs(rect)
        // The empty last line (no characters yet) still shows its circle while you type there.
        if let ts, let tv = textView, tv.selectedRange().location == ts.length, ts.length == 0 || (ts.string as NSString).hasSuffix("\n") {
            prs.append(NSRange(location: ts.length, length: 0))
        }
        for pr in prs {
            let b = block(at: pr)
            guard b.isList, let c = markerCenter(pr, b) else { continue }
            if b == .bullet {
                NSColor.labelColor.withAlphaComponent(0.7).setFill()
                let r: CGFloat = 2.6 * NoteDoc.k
                NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
                continue
            }
            let s = checkSize
            let box = NSRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s)
            if b == .checked {
                var box = box
                if let pl = pulse, hypot(pl.center.x - c.x, pl.center.y - c.y) < 1 {
                    // ○ fills to ●: a small pop and a ring spreading out.
                    let t = CGFloat(min(1, Date().timeIntervalSince(pl.start) / 0.32))
                    let grow = s * 0.14 * sin(.pi * t)
                    box = box.insetBy(dx: -grow / 2, dy: -grow / 2)
                    let ring = box.insetBy(dx: -s * 0.5 * t, dy: -s * 0.5 * t)
                    Theme.nsAccent.withAlphaComponent(0.45 * (1 - t)).setStroke()
                    let rp = NSBezierPath(ovalIn: ring); rp.lineWidth = 1.5; rp.stroke()
                }
                Theme.nsAccent.setFill()
                NSBezierPath(ovalIn: box).fill()
                let p = NSBezierPath()
                p.lineWidth = 1.8 * NoteDoc.k; p.lineCapStyle = .round; p.lineJoinStyle = .round
                p.move(to: NSPoint(x: box.minX + s * 0.28, y: box.midY + s * 0.02))
                p.line(to: NSPoint(x: box.minX + s * 0.44, y: box.minY + s * 0.68))
                p.line(to: NSPoint(x: box.minX + s * 0.74, y: box.minY + s * 0.32))
                NSColor.white.setStroke(); p.stroke()
            } else {
                let p = NSBezierPath(ovalIn: box.insetBy(dx: 0.75, dy: 0.75))
                p.lineWidth = 1.5
                NSColor.tertiaryLabelColor.setStroke(); p.stroke()
            }
        }
    }

    func clickMarker(at p: NSPoint) -> Bool {
        guard let tv = textView else { return false }
        for pr in visibleParagraphs(tv.visibleRect) {
            let b = block(at: pr)
            guard b == .check || b == .checked, let c = markerCenter(pr, b) else { continue }
            if hypot(p.x - c.x, p.y - c.y) <= checkSize / 2 + 8 {
                setBlock(b == .check ? .checked : .check, for: pr)
                if b == .check { startPulse(at: c) }
                lastEdit = Date(); scheduleSave()
                return true
            }
        }
        return false
    }

    private func startPulse(at c: NSPoint) {
        pulse = (c, Date())
        pulseTimer?.invalidate()
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let p = self.pulse, let tv = self.textView else { t.invalidate(); return }
                let r = self.checkSize * 1.6
                tv.setNeedsDisplay(NSRect(x: p.center.x - r, y: p.center.y - r, width: 2 * r, height: 2 * r))
                if Date().timeIntervalSince(p.start) > 0.32 { self.pulse = nil; t.invalidate() }
            }
        }
    }

    func updateInsets() {
        guard let tv = textView else { return }
        let side = max(23, (tv.bounds.width - 740) / 2 + 23)   // + the text container's 5pt padding = 28
        let want = NSSize(width: side, height: 18)
        if tv.textContainerInset != want { tv.textContainerInset = want }
    }
}

struct NoteEditor: NSViewRepresentable {
    let id: String
    let revision: Int
    let focusToken: Int
    let app: AppModel

    func makeCoordinator() -> NoteEditorController { NoteEditorController(app: app) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        let tv = NoteTextView(frame: .zero, textContainer: tc)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.drawsBackground = false
        tv.allowsUndo = true
        tv.isRichText = true
        tv.importsGraphics = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = true
        tv.smartInsertDeleteEnabled = false
        tv.insertionPointColor = .labelColor
        let c = context.coordinator
        tv.delegate = c
        tv.controller = c
        c.textView = tv
        scroll.documentView = tv
        c.load(id)
        app.noteEditor = c
        if (app.store.todo(id)?.notes ?? "").isEmpty { DispatchQueue.main.async { c.focus() } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        app.noteEditor = c
        if c.noteID != id {
            c.load(id)
            if (app.store.todo(id)?.notes ?? "").isEmpty { DispatchQueue.main.async { c.focus() } }
        } else {
            c.storeChanged()
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { c.focus() }
        }
        c.updateInsets()
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: NoteEditorController) {
        coordinator.flush()
    }
}


// MARK: SwiftUI chrome

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material; v.blendingMode = .behindWindow; v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct NotesSidebar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let s = app.store
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 40)
            Menu {
                ForEach(app.vaults.vaults) { v in
                    Button((s.vault == v.id ? "✓ " : "") + v.name + (v.unlocked ? "" : " (locked)")) { app.openVault(v.id) }
                }
                Divider()
                Button("New Vault…") { app.newVault() }
                Button("Unlock Vault with Code…") { app.unlockVault(nil) }
            } label: {
                Text(app.vaultName).font(.system(size: 13, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                Button { app.sidebarShown = false } label: { Image(systemName: "sidebar.left").font(.system(size: 14)).frame(width: 28, height: 24) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Hide library (⌥⌘S)").padding(.trailing, 8)
            }
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SidebarRow(icon: "circle.dashed", title: "Today", count: 0, selected: app.place == .today) { app.go(.today) }
                    SidebarRow(icon: "note.text", title: "All Notes", count: s.pages.filter { !$0.notes.isEmpty }.count, selected: app.place == .all) { app.go(.all) }
                    Text("Folders").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.top, 16).padding(.bottom, 4).padding(.leading, 12)
                    ForEach(s.folders) { f in
                        SidebarRow(icon: "folder", title: f.title, count: s.pages.filter { $0.parent == f.id && !$0.notes.isEmpty }.count,
                                   selected: app.place == .folder(f.id)) { app.go(.folder(f.id)) }
                            .contextMenu {
                                Button("Rename Folder…") { app.renameFolderPrompt(f.id) }
                                Button("Delete Folder…") { app.deleteFolderPrompt(f.id) }
                            }
                    }
                    Button { app.newFolderPrompt() } label: {
                        Label("New Folder", systemImage: "plus").font(.system(size: 13))
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).padding(.leading, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 10).padding(.horizontal, 10)
                    SidebarRow(icon: "checklist", title: "Tasks", count: s.openCounts.values.reduce(0, +), selected: app.place == .tasks) { app.go(.tasks) }
                }
                .padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Circle().fill(s.syncState == .synced ? Color.green.opacity(0.7) : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
                Text(s.syncState.label).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .background(Theme.shelf)
    }
}

struct SidebarRow: View {
    let icon: String, title: String, count: Int, selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 18).foregroundStyle(selected ? Theme.accent : Color.secondary)
                Text(title.isEmpty ? "Untitled" : title).font(.system(size: 13.5)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.accent.opacity(0.18) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct NoteListPane: View {
    @Environment(AppModel.self) private var app
    let leftmost: Bool

    var body: some View {
        @Bindable var app = app
        let groups = app.noteGroups
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !app.sidebarVisible { LibraryButton() }
                Text(app.placeTitle).font(Theme.serifUI(18)).lineLimit(1)
                Spacer()
                Button { app.newNote() } label: { Image(systemName: "square.and.pencil").font(.system(size: 17)) }
                    .buttonStyle(.borderless).help("New note (⌘N)")
            }
            .padding(.leading, leftmost && !app.sidebarVisible ? 78 : 16).padding(.trailing, 14)
            .frame(height: 46)
            .padding(.top, 4)

            TextField("Search", text: $app.noteQuery)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12).padding(.bottom, 8)

            if groups.isEmpty {
                VStack(spacing: 12) {
                    Text(app.noteQuery.isEmpty ? "No notes yet" : "No matches").foregroundStyle(.secondary)
                    if app.noteQuery.isEmpty {
                        Button("New Note") { app.newNote() }.controlSize(.large)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(groups, id: \.0) { g in
                            Text(g.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.leading, 12).padding(.top, 12).padding(.bottom, 4)
                            ForEach(g.1) { p in
                                NoteRow(page: p, selected: app.noteID == p.id)
                                    .onTapGesture { app.openNote(p.id) }
                                    .contextMenu {
                                        Menu("Move to") {
                                            Button("No Folder") { app.store.movePage(p.id, to: "") }
                                            ForEach(app.store.folders) { f in Button(f.title) { app.store.movePage(p.id, to: f.id) } }
                                        }
                                        Divider()
                                        Button("Delete Note") { app.deleteNote(p.id) }
                                    }
                            }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 12)
                }
            }
        }
        .background(Theme.bg)
    }
}

struct NoteRow: View {
    let page: Todo
    let selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(page.title.isEmpty ? "New Note" : page.title).font(Theme.serifUI(15)).lineLimit(1)
            HStack(spacing: 6) {
                Text(NoteFormat.shortDate(page.updatedAt)).foregroundStyle(.primary.opacity(0.7))
                Text(NoteFormat.snippet(page.notes)).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.accent.opacity(0.22) : Color.clear))
        .contentShape(Rectangle())
    }
}

enum NoteFormat {
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    static func shortDate(_ ms: Int64) -> String {
        let d = date(ms), cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(date: .numeric, time: .omitted)
    }

    static func longDate(_ ms: Int64) -> String {
        date(ms).formatted(.dateTime.month(.wide).day().year().hour().minute())
    }

    static func snippet(_ body: String) -> String {
        let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count > 1 else { return "No additional text" }
        var s = lines[1]
        for p in ["- [ ] ", "- [x] ", "## ", "# ", "- "] where s.hasPrefix(p) { s.removeFirst(p.count); break }
        if s.hasPrefix("![sketch]") { return "Sketch" }
        return s
    }

    static func group(_ ms: Int64) -> String {
        let d = date(ms), cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let days = cal.dateComponents([.day], from: d, to: Date()).day ?? 999
        if days < 7 { return "Previous 7 Days" }
        if days < 30 { return "Previous 30 Days" }
        return d.formatted(.dateTime.month(.wide).year())
    }
}

struct NoteEditorPane: View {
    @Environment(AppModel.self) private var app
    let back: Bool
    let leftmost: Bool
    @State private var hover = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                if back {
                    Button { app.openNote(nil) } label: { Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold)) }
                        .buttonStyle(.borderless)
                }
                Spacer()
                FormatTools(trash: true).opacity(hover ? 1 : 0.35)
            }
            .disabled(app.noteID == nil)
            .onHover { hover = $0 }
            .padding(.leading, leftmost ? 78 : 16).padding(.trailing, 16)
            .frame(height: 46)
            .padding(.top, 4)

            if let id = app.noteID, let p = app.store.todo(id) {
                Text(NoteFormat.longDate(p.updatedAt)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).frame(maxWidth: .infinity).padding(.bottom, 2)
                NoteEditor(id: id, revision: app.store.revision, focusToken: app.noteFocusToken, app: app)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "square.and.pencil").font(.system(size: 34)).foregroundStyle(.tertiary)
                    Button("New Note") { app.newNote() }.controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg)
    }
}

/// Checklist, heading, list, sketch (and delete): quiet until the pointer is near.
struct FormatTools: View {
    @Environment(AppModel.self) private var app
    let trash: Bool
    var body: some View {
        HStack(spacing: 6) {
            ToolButton(icon: "checklist", help: "Checklist (⇧⌘L)") { app.noteEditor?.toggle(.check) }
            ToolButton(icon: "textformat.size", help: "Heading (⇧⌘H)") { app.noteEditor?.toggle(.h1) }
            ToolButton(icon: "list.bullet", help: "Bulleted list (⇧⌘7)") { app.noteEditor?.toggle(.bullet) }
            ToolButton(icon: "scribble.variable", help: "Sketch (⌘E)") { app.noteEditor?.insertSketch() }
            if trash { ToolButton(icon: "trash", help: "Delete note") { if let id = app.noteID { app.deleteNote(id) } } }
        }
    }
}

/// Shows or hides the library (Today, notes, folders, Tasks).
struct LibraryButton: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Button { app.sidebarShown.toggle() } label: { Image(systemName: "sidebar.left").font(.system(size: 15)).frame(width: 30, height: 28) }
            .buttonStyle(.borderless).help("Library (⌥⌘S)")
    }
}

/// Home: today's page. Write anything; yesterday's unchecked items are one click away.
struct TodayPane: View {
    @Environment(AppModel.self) private var app
    let leftmost: Bool
    @State private var hover = false

    var body: some View {
        let id = Store.dayID(app.day)
        let isToday = Calendar.current.isDateInToday(app.day)
        let open = isToday ? app.store.openFromEarlier(before: Store.dayKey(app.day)) : []
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if !app.sidebarVisible { LibraryButton() }
                Spacer()
                FormatTools(trash: false).opacity(hover ? 1 : 0.35)
                ToolButton(icon: "square.and.pencil", help: "New note (⌘N)") { app.newNote() }
            }
            .onHover { hover = $0 }
            .padding(.leading, leftmost && !app.sidebarVisible ? 78 : 16).padding(.trailing, 16)
            .frame(height: 46).padding(.top, 4)

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isToday ? "Today" : app.day.formatted(.dateTime.weekday(.wide))).font(Theme.serifUI(32))
                    Text(app.day.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    ToolButton(icon: "chevron.left", help: "Previous day") { app.shiftDay(-1) }
                    if !isToday { Button("Today") { app.goToday() }.buttonStyle(.borderless) }
                    ToolButton(icon: "chevron.right", help: "Next day") { app.shiftDay(1) }.disabled(isToday)
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28).frame(maxWidth: 740).padding(.top, 6).padding(.bottom, 4)

            if !open.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "circle").foregroundStyle(Theme.accent)
                    Text("\(open.count) open from earlier days").font(.system(size: 14))
                    Spacer()
                    Button("Bring them here") { app.store.bringOver(to: id); app.noteEditor?.forceReload() }
                        .buttonStyle(.borderless).foregroundStyle(Theme.accent).font(.system(size: 14, weight: .semibold))
                }
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.12)))
                .padding(.horizontal, 28).frame(maxWidth: 740).padding(.top, 8)
            }

            NoteEditor(id: id, revision: app.store.revision, focusToken: app.noteFocusToken, app: app)
        }
        .background(Theme.bg)
    }
}

struct ToolButton: View {
    let icon: String, help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16)).frame(width: 32, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
