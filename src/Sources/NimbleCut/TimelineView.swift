import AppKit
import Combine

/// Maße der Zeitleiste
enum TimelineMetrics {
    static let headerWidth: CGFloat = 168
    static let rulerHeight: CGFloat = 26
    static let trackHeight: CGFloat = 92
    static let trackGap: CGFloat = 4
    /// Abstand der Lautstärke-Linie zum Clip-Rand (oben/unten)
    static let gainInset: CGFloat = 9
    /// So nah (Punkte) muss man an die Linie, um sie zu greifen
    static let gainGrab: CGFloat = 5
    static let minPxPerSec = 0.02
    static let maxPxPerSec = 2_000.0
    /// Einrasten (Magnet) in Bildpunkten
    static let snapDistance: CGFloat = 8
    /// Großes Plus in der leeren Zeitleiste
    static let emptyPlusRadius: CGFloat = 34
}

/// Die Zeitleiste: Lineal, Spurköpfe, Clips mit Wellenform und Lautstärke-Linie, Abspiellinie.
/// Alle Bearbeitungen gehen über das `ProjectModel` (⌘Z), die Ansicht selbst hält nur Zoom und Lage.
@MainActor
final class TimelineView: NSView {
    typealias M = TimelineMetrics
    let model: ProjectModel
    private(set) var pxPerSec: Double = 40
    private(set) var scrollT: Double = 0
    private(set) var scrollY: CGFloat = 0
    private let playheadView = PlayheadView()
    private var observers: [AnyCancellable] = []

    private enum Drag {
        case none
        case scrub
        case gain(clip: UUID)
        case pending(clip: UUID, start: NSPoint)
        case move(clip: UUID, start: NSPoint, origin: Project, ids: Set<UUID>)
    }
    private var drag: Drag = .none
    private var snapTime: Double?
    private var gainLabel: (text: String, at: NSPoint)?
    private var dropHighlight: (track: Int?, time: Double)?
    private var hoverAdd = false
    /// Klick auf das Plus in der leeren Zeitleiste (öffnet die Dateiauswahl)
    var onAddFiles: (() -> Void)?
    /// Zählt `draw`-Aufrufe (Prüfprogramm)
    private(set) var drawCount = 0

    init(model: ProjectModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        wantsLayer = true
        addSubview(playheadView)
        registerForDraggedTypes([.fileURL])
        observers.append(model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.needsDisplay = true; self?.updatePlayhead() } }
        })
        observers.append(model.transport.$time.sink { [weak self] t in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.followPlayhead(t) } }
        })
        NotificationCenter.default.addObserver(forName: .cutZoomToFit, object: model, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoomToFit() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Lage

    var visibleSeconds: Double { Double(max(1, bounds.width - M.headerWidth)) / pxPerSec }
    func x(_ t: Double) -> CGFloat { M.headerWidth + CGFloat((t - scrollT) * pxPerSec) }
    func time(_ x: CGFloat) -> Double { scrollT + Double(x - M.headerWidth) / pxPerSec }
    func trackTop(_ i: Int) -> CGFloat {
        M.rulerHeight + M.trackGap + CGFloat(i) * (M.trackHeight + M.trackGap) - scrollY
    }
    func trackIndex(at y: CGFloat) -> Int? {
        guard y > M.rulerHeight else { return nil }
        let i = Int(floor((y - M.rulerHeight + scrollY) / (M.trackHeight + M.trackGap)))
        return (0..<model.project.tracks.count).contains(i) ? i : nil
    }
    func clipRect(_ c: Clip, track i: Int) -> NSRect {
        NSRect(x: x(c.start), y: trackTop(i) + 2, width: max(1, CGFloat(c.length * pxPerSec)), height: M.trackHeight - 4)
    }
    func gainY(_ gain: Float, in r: NSRect) -> CGFloat {
        let s = CGFloat(AudioGain.slider(forVolume: gain))
        return r.maxY - M.gainInset - s * (r.height - 2 * M.gainInset)
    }
    func gain(atY y: CGFloat, in r: NSRect) -> Float {
        let s = (r.maxY - M.gainInset - y) / (r.height - 2 * M.gainInset)
        let clamped = Double(min(max(s, 0), 1))
        // Bei 100 % sanft einrasten
        if abs(clamped - 0.5) * Double(r.height - 2 * M.gainInset) < 4 { return 1 }
        return AudioGain.volume(forSlider: clamped)
    }
    var contentHeight: CGFloat {
        M.rulerHeight + M.trackGap + CGFloat(model.project.tracks.count) * (M.trackHeight + M.trackGap)
    }

    func hitClip(_ p: NSPoint) -> (track: Int, clip: Clip)? {
        guard p.x > M.headerWidth, let i = trackIndex(at: p.y) else { return nil }
        for c in model.project.tracks[i].clips where clipRect(c, track: i).contains(p) { return (i, c) }
        return nil
    }

    // MARK: Zoom und Rollen

    func setZoom(_ pps: Double, anchorX: CGFloat? = nil) {
        let ax = anchorX ?? (M.headerWidth + (bounds.width - M.headerWidth) / 2)
        let anchorT = time(ax)
        pxPerSec = min(max(pps, M.minPxPerSec), M.maxPxPerSec)
        scrollT = anchorT - Double(ax - M.headerWidth) / pxPerSec
        clampScroll()
        needsDisplay = true
        updatePlayhead()
    }

    func zoom(by factor: Double, anchorX: CGFloat? = nil) { setZoom(pxPerSec * factor, anchorX: anchorX) }

    func zoomToFit() {
        let d = max(model.project.duration, 5)
        pxPerSec = min(max(Double(bounds.width - M.headerWidth - 24) / d, M.minPxPerSec), M.maxPxPerSec)
        scrollT = 0
        needsDisplay = true
        updatePlayhead()
    }

    private func clampScroll() {
        let maxT = max(0, model.project.duration - visibleSeconds * 0.5)
        scrollT = min(max(0, scrollT), maxT)
        let maxY = max(0, contentHeight - bounds.height + 8)
        scrollY = min(max(0, scrollY), maxY)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            zoom(by: exp(Double(d) * 0.01), anchorX: convert(event.locationInWindow, from: nil).x)
            return
        }
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let dx = event.scrollingDeltaX * k, dy = event.scrollingDeltaY * k
        if abs(dx) >= abs(dy) {
            scrollT -= Double(dx) / pxPerSec
        } else if contentHeight > bounds.height {
            scrollY -= dy
        } else {
            scrollT -= Double(dy) / pxPerSec
        }
        clampScroll()
        needsDisplay = true
        updatePlayhead()
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + Double(event.magnification), anchorX: convert(event.locationInWindow, from: nil).x)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updatePlayhead()
    }

    // MARK: Abspiellinie

    private func updatePlayhead() {
        let px = x(model.transport.time)
        playheadView.isHidden = model.project.isEmpty || px < M.headerWidth - 1 || px > bounds.maxX + 1
        playheadView.frame = NSRect(x: px - 6, y: 0, width: 12, height: bounds.height)
    }

    /// Beim Abspielen blättert die Ansicht weiter, wenn die Linie rechts hinausläuft
    private func followPlayhead(_ t: Double) {
        if model.transport.isPlaying, case .none = drag {
            let px = x(t)
            if px > bounds.maxX - 30 || px < M.headerWidth {
                scrollT = t - visibleSeconds * 0.1
                clampScroll()
                needsDisplay = true
            }
        }
        updatePlayhead()
    }

    // MARK: Zeichnen

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        Theme.background.setFill()
        bounds.fill()
        let p = model.project
        for (i, track) in p.tracks.enumerated() {
            let top = trackTop(i)
            guard top < bounds.maxY, top + M.trackHeight > M.rulerHeight else { continue }
            let selected = model.selectedTracks.contains(track.id)
            let lane = NSRect(x: M.headerWidth, y: top, width: bounds.width - M.headerWidth, height: M.trackHeight)
            (selected ? Theme.laneSelected : Theme.lane).setFill()
            lane.fill()
            if let d = dropHighlight, d.track == i {
                Theme.accent.withAlphaComponent(0.08).setFill()
                lane.fill()
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: lane).addClip()
            for c in track.clips {
                let r = clipRect(c, track: i)
                guard r.maxX >= M.headerWidth, r.minX <= bounds.maxX else { continue }
                drawClip(c, rect: r, kind: track.kind)
            }
            NSGraphicsContext.restoreGraphicsState()
            drawHeader(track, index: i, top: top, selected: selected)
        }
        if let d = dropHighlight, d.track == nil {
            let y = trackTop(p.tracks.count)
            let r = NSRect(x: M.headerWidth, y: y, width: bounds.width - M.headerWidth, height: M.trackHeight)
            Theme.accent.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 4, dy: 2), xRadius: 6, yRadius: 6).fill()
            text("Neue Spur", at: NSPoint(x: r.minX + 14, y: r.midY - 8), size: 13, color: Theme.accent)
        }
        drawRuler()
        if let t = snapTime {
            Theme.accent.withAlphaComponent(0.8).setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x(t), y: M.rulerHeight))
            path.line(to: NSPoint(x: x(t), y: bounds.maxY))
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.lineWidth = 1
            path.stroke()
        }
        if let g = gainLabel { drawBadge(g.text, at: g.at) }
        if p.tracks.isEmpty { drawEmptyState() }
    }

    private func drawClip(_ c: Clip, rect r: NSRect, kind: TrackKind) {
        let color = Theme.color(for: kind)
        let missing = model.library.missing.contains(c.mediaID)
        let selected = model.selectedClips.contains(c.id)
        let shape = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (missing ? Theme.missing.withAlphaComponent(0.22) : color.withAlphaComponent(0.12)).setFill()
        shape.fill()

        // Wellenform (dB-Skala: Pausen und Raumrauschen bleiben flach)
        if !missing, let peaks = model.library.peaks[c.mediaID] {
            let ctx = NSGraphicsContext.current!.cgContext
            let spp = 1 / pxPerSec
            let level = peaks.level(forSecondsPerPixel: spp)
            let mid = r.midY, half = r.height / 2 - 4
            let x0 = max(r.minX, M.headerWidth), x1 = min(r.maxX, bounds.maxX)
            var px = floor(x0)
            ctx.setFillColor(color.withAlphaComponent(0.85).cgColor)
            while px < x1 {
                let a = c.sourceIn + Double(px - r.minX) / pxPerSec
                let v = peaks.peak(from: a, to: a + spp, level: level) * c.gain
                if v > 0.0001 {
                    let db = 20 * log10(Double(v))
                    let h = CGFloat(min(1, max(0, (db + 48) / 48))) * half
                    if h > 0.25 { ctx.fill(CGRect(x: px, y: mid - h, width: 1, height: 2 * h)) }
                }
                px += 1
            }
        } else if !missing, r.width > 120 {
            text("Welle wird berechnet …", at: NSPoint(x: max(r.minX, M.headerWidth) + 8, y: r.midY - 7), size: 11,
                 color: Theme.secondaryText)
        }

        if r.width > 44 {
            let name = missing ? "Datei fehlt: " + (model.project.media(c.mediaID)?.name ?? "")
                               : (model.project.media(c.mediaID)?.name ?? "")
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r.insetBy(dx: 4, dy: 0)).addClip()
            text(name, at: NSPoint(x: max(r.minX, M.headerWidth) + 7, y: r.minY + 3), size: 10,
                 color: missing ? Theme.missing : Theme.secondaryText)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Lautstärke-Linie
        let gy = gainY(c.gain, in: r)
        let line = NSBezierPath()
        line.move(to: NSPoint(x: r.minX + 2, y: gy))
        line.line(to: NSPoint(x: r.maxX - 2, y: gy))
        line.lineWidth = 1.5
        var dragging = false
        if case .gain(let id) = drag, id == c.id { dragging = true }
        (dragging ? Theme.accent : NSColor.white.withAlphaComponent(abs(c.gain - 1) < 0.001 ? 0.28 : 0.6)).setStroke()
        line.stroke()
        if abs(c.gain - 1) >= 0.001, r.width > 70, !dragging {
            let db = c.gain < 0.0005 ? "stumm" : String(format: "%+.1f dB", 20 * log10(Double(c.gain)))
            text(db, at: NSPoint(x: min(r.maxX, bounds.maxX) - 52, y: gy - 15), size: 10, color: .white.withAlphaComponent(0.7))
        }

        if selected {
            Theme.accent.setStroke()
            let b = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            b.lineWidth = 2
            b.stroke()
        } else {
            color.withAlphaComponent(0.35).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }

    private func drawHeader(_ track: Track, index: Int, top: CGFloat, selected: Bool) {
        let r = NSRect(x: 0, y: top, width: M.headerWidth - 1, height: M.trackHeight)
        (selected ? Theme.laneSelected : Theme.header).setFill()
        r.fill()
        if selected {
            Theme.accent.setFill()
            NSRect(x: 0, y: top, width: 3, height: M.trackHeight).fill()
        }
        let color = Theme.color(for: track.kind)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 14, y: top + 17, width: 8, height: 8)).fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: 0, y: top, width: M.headerWidth - 8, height: M.trackHeight)).addClip()
        text(track.name, at: NSPoint(x: 30, y: top + 12), size: 13, color: Theme.text, weight: .semibold)
        text(track.kind == .music ? "Musik" : "Stimme", at: NSPoint(x: 30, y: top + 31), size: 11, color: Theme.secondaryText)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRuler() {
        let r = NSRect(x: 0, y: 0, width: bounds.width, height: M.rulerHeight)
        Theme.ruler.setFill()
        r.fill()
        let steps: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { $0 * pxPerSec >= 80 } ?? 3600
        var t = floor(max(0, scrollT) / step) * step
        let end = time(bounds.maxX)
        NSColor.white.withAlphaComponent(0.25).setFill()
        while t <= end {
            let px = x(t)
            if px >= M.headerWidth {
                NSRect(x: px, y: M.rulerHeight - 8, width: 1, height: 8).fill()
                let label = step < 1 ? TimeText.format(t) : TimeText.format(t, tenths: false)
                text(label, at: NSPoint(x: px + 4, y: 5), size: 10, color: Theme.secondaryText)
                // Zwischenstriche
                for k in 1..<4 {
                    let sx = x(t + step * Double(k) / 4)
                    if sx > M.headerWidth { NSRect(x: sx, y: M.rulerHeight - 4, width: 1, height: 4).fill() }
                }
            }
            t += step
        }
        Theme.header.setFill()
        NSRect(x: 0, y: 0, width: M.headerWidth - 1, height: M.rulerHeight).fill()
        NSColor.white.withAlphaComponent(0.08).setFill()
        NSRect(x: 0, y: M.rulerHeight - 1, width: bounds.width, height: 1).fill()
    }

    /// Mittelpunkt des großen Plus in der leeren Zeitleiste
    private var emptyCenter: NSPoint {
        NSPoint(x: M.headerWidth + (bounds.width - M.headerWidth) / 2, y: max(M.rulerHeight + 60, bounds.midY - 24))
    }

    /// Klickfläche „Neues beginnen“: Plus und Beschriftung (nur solange das Projekt leer ist)
    var emptyAddRect: NSRect? {
        guard model.project.tracks.isEmpty else { return nil }
        let c = emptyCenter
        return NSRect(x: c.x - 170, y: c.y - M.emptyPlusRadius - 6, width: 340, height: M.emptyPlusRadius * 2 + 70)
    }

    private func drawEmptyState() {
        let c = emptyCenter
        let r = M.emptyPlusRadius
        let circle = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        Theme.accent.withAlphaComponent(hoverAdd ? 0.22 : 0.10).setFill()
        circle.fill()
        Theme.accent.withAlphaComponent(hoverAdd ? 1 : 0.85).setStroke()
        circle.lineWidth = 2
        circle.stroke()
        let plus = NSBezierPath()
        let arm = r * 0.42
        plus.move(to: NSPoint(x: c.x - arm, y: c.y))
        plus.line(to: NSPoint(x: c.x + arm, y: c.y))
        plus.move(to: NSPoint(x: c.x, y: c.y - arm))
        plus.line(to: NSPoint(x: c.x, y: c.y + arm))
        plus.lineWidth = 3.5
        plus.lineCapStyle = .round
        Theme.accent.setStroke()
        plus.stroke()

        let title = "Aufnahmen hinzufügen"
        let sub = "Klicken oder Dateien hierher ziehen · WAV, M4A, MP3, AIFF, Ton aus MOV/MP4"
        let a = attrs(17, Theme.text, .medium), b = attrs(12, Theme.secondaryText, .regular)
        let ts = (title as NSString).size(withAttributes: a), ss = (sub as NSString).size(withAttributes: b)
        (title as NSString).draw(at: NSPoint(x: c.x - ts.width / 2, y: c.y + r + 16), withAttributes: a)
        (sub as NSString).draw(at: NSPoint(x: c.x - ss.width / 2, y: c.y + r + 16 + ts.height + 4), withAttributes: b)
    }

    private func drawBadge(_ s: String, at p: NSPoint) {
        let a = attrs(11, .black, .semibold)
        let size = (s as NSString).size(withAttributes: a)
        let r = NSRect(x: p.x, y: p.y, width: size.width + 12, height: size.height + 6)
        Theme.accent.setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        (s as NSString).draw(at: NSPoint(x: r.minX + 6, y: r.minY + 3), withAttributes: a)
    }

    private func attrs(_ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    }

    private func text(_ s: String, at p: NSPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) {
        (s as NSString).draw(at: p, withAttributes: attrs(size, color, weight))
    }

    // MARK: Maus

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let overAdd = emptyAddRect?.contains(p) ?? false
        if overAdd != hoverAdd {
            hoverAdd = overAdd
            needsDisplay = true
        }
        if overAdd {
            NSCursor.pointingHand.set()
        } else if let (i, c) = hitClip(p), abs(p.y - gainY(c.gain, in: clipRect(c, track: i))) <= M.gainGrab {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if let r = emptyAddRect, r.contains(p) {
            hoverAdd = false
            needsDisplay = true
            onAddFiles?()
            return
        }
        let extend = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        drag = .none
        if p.y < M.rulerHeight {
            if p.x > M.headerWidth {
                drag = .scrub
                model.transport.seek(to: time(p.x))
            }
            return
        }
        if p.x < M.headerWidth {
            guard let i = trackIndex(at: p.y) else { model.clearSelection(); return }
            let id = model.project.tracks[i].id
            if event.clickCount == 2 { rename(track: id); return }
            model.selectTrack(id, extend: extend)
            return
        }
        if let (i, c) = hitClip(p) {
            let r = clipRect(c, track: i)
            if abs(p.y - gainY(c.gain, in: r)) <= M.gainGrab {
                model.beginLive()
                drag = .gain(clip: c.id)
                NSCursor.closedHand.set()
                applyGain(c.id, y: p.y)
                return
            }
            if extend {
                model.selectClip(c.id, extend: true)
                return
            }
            if !model.selectedClips.contains(c.id) { model.selectClip(c.id, extend: false) }
            drag = .pending(clip: c.id, start: p)
            return
        }
        if let i = trackIndex(at: p.y) {
            model.selectTrack(model.project.tracks[i].id, extend: extend)
        } else if !extend {
            model.clearSelection()
        }
        if !extend { model.transport.seek(to: time(p.x)) }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .none:
            break
        case .scrub:
            model.transport.seek(to: time(max(p.x, M.headerWidth)))
        case .gain(let id):
            applyGain(id, y: p.y)
        case .pending(let id, let start):
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
            let ids = model.selectedClips.contains(id) ? model.selectedClips : [id]
            model.beginLive()
            drag = .move(clip: id, start: start, origin: model.project, ids: ids)
            applyMove(to: p)
        case .move:
            applyMove(to: p)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .pending(let id, _):
            // Klick ohne Ziehen: genau diesen Clip wählen und die Abspiellinie dorthin setzen
            model.selectClip(id, extend: false)
            model.transport.seek(to: time(p.x))
        case .move, .gain:
            model.endLive()
        default:
            break
        }
        drag = .none
        snapTime = nil
        gainLabel = nil
        needsDisplay = true
        mouseMoved(with: event)
    }

    private func applyGain(_ id: UUID, y: CGFloat) {
        guard let (ti, ci) = model.project.locate(clip: id) else { return }
        let c = model.project.tracks[ti].clips[ci]
        let r = clipRect(c, track: ti)
        let g = gain(atY: y, in: r)
        model.live({ Edit.setGain(&$0, clips: [id], gain: g) }, mixOnly: true)
        gainLabel = (TimeText.gain(g), NSPoint(x: min(max(r.minX, M.headerWidth) + 8, bounds.maxX - 150),
                                              y: max(M.rulerHeight + 2, gainY(g, in: r) - 26)))
        needsDisplay = true
    }

    /// Verschieben: vom Stand beim Zugbeginn aus rechnen (kein Aufsummieren von Rundungen).
    /// Ein einzelner Clip darf auf eine andere Spur, mehrere bleiben auf ihren Spuren.
    private func applyMove(to p: NSPoint) {
        guard case .move(let id, let start, let origin, let ids) = drag, let clip = origin.clip(id) else { return }
        var delta = Double(p.x - start.x) / pxPerSec
        snapTime = nil
        if origin.magnet {
            var points: [Double] = [0, model.transport.time]
            for c in origin.allClips where !ids.contains(c.id) { points += [c.start, c.end] }
            let moved = origin.allClips.filter { ids.contains($0.id) }
            let lo = moved.map(\.start).min() ?? clip.start, hi = moved.map(\.end).max() ?? clip.end
            var best: (d: Double, at: Double)?
            for q in points {
                for edge in [lo, hi] {
                    let d = q - (edge + delta)
                    if abs(d) * pxPerSec <= Double(M.snapDistance), abs(d) < abs(best?.d ?? .infinity) { best = (d, q) }
                }
            }
            if let best { delta += best.d; snapTime = best.at }
        }
        var next = origin
        let fromTrack = origin.trackID(ofClip: id)
        if ids.count == 1, let i = trackIndex(at: p.y), origin.tracks[i].id != fromTrack,
           Edit.moveClip(&next, clip: id, toTrack: origin.tracks[i].id, start: clip.start + delta) {
            // auf andere Spur gelegt
        } else {
            next = origin
            let done = Edit.move(&next, clips: ids, by: delta)
            if abs(done - delta) > 1e-6 { snapTime = nil }
        }
        model.live({ $0 = next }, mixOnly: false)
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        if p.x < M.headerWidth, let i = trackIndex(at: p.y) {
            let track = model.project.tracks[i]
            menu.addItem(item("Umbenennen …") { [weak self] in self?.rename(track: track.id) })
            let voice = item("Stimme") { [weak self] in self?.model.setKind(.voice, track: track.id) }
            voice.state = track.kind == .voice ? .on : .off
            let music = item("Musik") { [weak self] in self?.model.setKind(.music, track: track.id) }
            music.state = track.kind == .music ? .on : .off
            menu.addItem(.separator())
            menu.addItem(voice)
            menu.addItem(music)
            menu.addItem(.separator())
            menu.addItem(item("Spur entfernen") { [weak self] in self?.model.removeTrack(track.id) })
            return menu
        }
        if let (_, c) = hitClip(p) {
            if !model.selectedClips.contains(c.id) { model.selectClip(c.id, extend: false) }
            menu.addItem(item("Teilen an der Abspiellinie   S") { [weak self] in self?.model.splitAtPlayhead() })
            menu.addItem(item("Lautstärke auf 100 %") { [weak self] in
                guard let self else { return }
                self.model.setGain(1, clips: self.model.selectedClips)
            })
            menu.addItem(.separator())
            menu.addItem(item("Löschen   ⌫") { [weak self] in self?.model.deleteSelection() })
            return menu
        }
        return nil
    }

    private func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, action: action)
        return i
    }

    func rename(track id: UUID) {
        guard let track = model.project.track(id) else { return }
        let alert = NSAlert()
        alert.messageText = "Spur umbenennen"
        let field = NSTextField(string: track.name)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Umbenennen")
        alert.addButton(withTitle: "Abbrechen")
        alert.window.initialFirstResponder = field
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .alertFirstButtonReturn { self?.model.renameTrack(id, to: field.stringValue) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    // MARK: Tasten

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    /// Tasten ohne ⌘ (die mit ⌘ laufen über das Menü)
    @discardableResult
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command) else { return false }
        let t = model.transport
        switch event.keyCode {
        case 49: t.toggle()                                    // Leertaste
        case 51, 117: model.deleteSelection()                  // ⌫, Entf
        case 53: model.clearSelection()                        // esc
        case 123, 124:                                         // ← →
            let step = flags.contains(.shift) ? 10 : flags.contains(.option) ? 0.1 : 1
            t.seek(to: t.time + (event.keyCode == 123 ? -step : step))
        case 115: t.seek(to: 0)                                // Pos1
        case 119: t.seek(to: model.project.duration)           // Ende
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "s": model.splitAtPlayhead()
            case "m": model.toggleMagnet()
            case "+": zoom(by: 1.5)
            case "-": zoom(by: 1 / 1.5)
            default: return false
            }
        }
        return true
    }

    // MARK: Ziehen und Ablegen

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = fileURLs(sender)
        guard urls.contains(where: { MediaProbe.accepts($0) || $0.pathExtension == ProjectModel.fileExtension }) else {
            return []
        }
        let p = convert(sender.draggingLocation, from: nil)
        dropHighlight = (trackIndex(at: p.y), max(0, time(p.x)))
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHighlight = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        let p = convert(sender.draggingLocation, from: nil)
        dropHighlight = nil
        needsDisplay = true
        let projects = urls.filter { $0.pathExtension == ProjectModel.fileExtension }
        if !projects.isEmpty { NotificationCenter.default.post(name: .cutOpenProjects, object: projects) }
        let media = urls.filter(MediaProbe.accepts)
        guard !media.isEmpty else { return !projects.isEmpty }
        // Auf eine Spur: dort ab der Stelle. Daneben: je Datei eine neue Spur ab 0 (gleichzeitig aufgenommen).
        let target = trackIndex(at: p.y).map { model.project.tracks[$0].id }
        let at = target == nil ? 0 : max(0, time(p.x))
        Task { await model.importFiles(media, toTrack: target, at: at) }
        return true
    }
}

extension Notification.Name {
    static let cutOpenProjects = Notification.Name("NimbleCutOpenProjects")
}

/// Menüeintrag mit Closure
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

/// Abspiellinie als eigene Ebene: bewegt sich, ohne dass die Wellenformen neu gezeichnet werden
final class PlayheadView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Theme.accent.setFill()
        NSRect(x: bounds.midX - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: bounds.midX - 6, y: 0))
        tri.line(to: NSPoint(x: bounds.midX + 6, y: 0))
        tri.line(to: NSPoint(x: bounds.midX, y: 9))
        tri.close()
        tri.fill()
    }
}
