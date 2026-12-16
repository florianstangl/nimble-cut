import AppKit
import Combine

/// Maße der Zeitleiste
enum TimelineMetrics {
    static let headerWidth: CGFloat = 196
    static let rulerHeight: CGFloat = 26
    static let trackGap: CGFloat = 4
    /// Abstand der Lautstärke-Linie zum Clip-Rand (oben/unten)
    static let gainInset: CGFloat = 9
    /// So nah (Punkte) muss man an die Linie, um sie zu greifen
    static let gainGrab: CGFloat = 5
    static let minPxPerSec = 0.02
    /// Ganz nah: einzelne Tonwerte sichtbar (48 kHz ≈ 2 Werte je Punkt)
    static let maxPxPerSec = 24_000.0
    /// Einrasten (Magnet) in Bildpunkten
    static let snapDistance: CGFloat = 8
    /// Großes Plus in der leeren Zeitleiste
    static let emptyPlusRadius: CGFloat = 34
    /// Zeile „Spur hinzufügen“ unter der letzten Spur
    static let addRowHeight: CGFloat = 48
    /// Greifzone an der Unterkante einer Spur zum Aufziehen
    static let resizeGrab: CGFloat = 4
    /// Schiebebalken unten
    static let scrollBarHeight: CGFloat = 16
    /// So nah (Punkte) an der Abspiellinie greift man sie zum Ziehen
    static let playheadGrab: CGFloat = 6
    /// Knöpfe im Spurkopf
    static let headerButtonSize = NSSize(width: 30, height: 24)
}

/// Knöpfe unten im Spurkopf
enum HeaderButton: CaseIterable {
    case eye, lock, menu
}

/// Die Zeitleiste: Lineal, Spurköpfe, Clips mit Wellenform und Lautstärke-Linie, Abspiellinie.
/// Alle Bearbeitungen gehen über das `ProjectModel` (⌘Z), die Ansicht selbst hält nur Zoom und Lage.
@MainActor
final class TimelineView: NSView, NSViewToolTipOwner {
    typealias M = TimelineMetrics
    let model: ProjectModel
    private(set) var pxPerSec: Double = 40
    private(set) var scrollT: Double = 0
    private(set) var scrollY: CGFloat = 0
    private let playheadView = PlayheadView()
    let scrollBar = TimelineScrollBar()
    private var observers: [AnyCancellable] = []

    private enum Drag {
        case none
        case scrub
        case gain(clip: UUID)
        case pending(clip: UUID, start: NSPoint)
        case move(clip: UUID, start: NSPoint, origin: Project, ids: Set<UUID>)
        case resize(track: Int, startY: CGFloat, startHeight: Double)
    }
    private var drag: Drag = .none
    private var snapTime: Double?
    private var gainLabel: (text: String, at: NSPoint)?
    private var dropHighlight: (track: Int?, time: Double)?
    private var hoverAdd = false
    private var hoverAddRow = false
    private var hoverButton: (track: Int, button: HeaderButton)?
    private var hoverResize: Int?
    /// Klick auf das Plus in der leeren Zeitleiste (öffnet die Dateiauswahl)
    var onAddFiles: (() -> Void)?
    /// Zählt `draw`-Aufrufe (Prüfprogramm)
    private(set) var drawCount = 0

    init(model: ProjectModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        wantsLayer = true
        addSubview(playheadView)
        scrollBar.timeline = self
        addSubview(scrollBar)   // über der Abspiellinie
        registerForDraggedTypes([.fileURL])
        observers.append(model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.needsDisplay = true; self?.updatePlayhead() } }
        })
        observers.append(AppSettings.shared.$trackHeight.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.clampScroll(); self?.needsDisplay = true } }
        })
        observers.append(AppSettings.shared.$waveScale.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.needsDisplay = true } }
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
    /// Höhe jeder Spur (Einstellung, unten am Spurkopf aufziehen)
    var trackHeight: CGFloat { CGFloat(AppSettings.shared.trackHeight) }
    func trackTop(_ i: Int) -> CGFloat {
        M.rulerHeight + M.trackGap + CGFloat(i) * (trackHeight + M.trackGap) - scrollY
    }
    func trackIndex(at y: CGFloat) -> Int? {
        guard y > M.rulerHeight else { return nil }
        let i = Int(floor((y - M.rulerHeight + scrollY) / (trackHeight + M.trackGap)))
        return (0..<model.project.tracks.count).contains(i) ? i : nil
    }
    func clipRect(_ c: Clip, track i: Int) -> NSRect {
        NSRect(x: x(c.start), y: trackTop(i) + 2, width: max(1, CGFloat(c.length * pxPerSec)), height: trackHeight - 4)
    }
    /// Spur, deren Unterkante bei `p` liegt (zum Aufziehen)
    func resizeTrack(at p: NSPoint) -> Int? {
        guard p.y > M.rulerHeight else { return nil }
        for i in model.project.tracks.indices {
            let bottom = trackTop(i) + trackHeight
            if p.y >= bottom - M.resizeGrab, p.y <= bottom + M.trackGap + 2 { return i }
        }
        return nil
    }
    /// Knöpfe unten im Spurkopf: Auge und Schloss links, „⋯“ rechts (über dem Griff zum Aufziehen)
    func headerButtonRect(_ b: HeaderButton, track i: Int) -> NSRect {
        let s = M.headerButtonSize
        let y = trackTop(i) + trackHeight - 14 - s.height
        switch b {
        case .eye: return NSRect(x: 10, y: y, width: s.width, height: s.height)
        case .lock: return NSRect(x: 10 + s.width + 6, y: y, width: s.width, height: s.height)
        case .menu: return NSRect(x: M.headerWidth - 10 - s.width, y: y, width: s.width, height: s.height)
        }
    }
    func menuButtonRect(track i: Int) -> NSRect { headerButtonRect(.menu, track: i) }

    func headerButton(at p: NSPoint) -> (track: Int, button: HeaderButton)? {
        guard p.x < M.headerWidth, let i = trackIndex(at: p.y) else { return nil }
        for b in HeaderButton.allCases where headerButtonRect(b, track: i).contains(p) { return (i, b) }
        return nil
    }

    /// Liegt `p` (unter dem Lineal) so nah an der Abspiellinie, dass man sie greift?
    func nearPlayhead(_ p: NSPoint) -> Bool {
        !model.project.isEmpty && p.x > M.headerWidth && abs(p.x - x(model.transport.time)) <= M.playheadGrab
    }
    /// Zeile „Spur hinzufügen“ unter der letzten Spur
    var addRowRect: NSRect? {
        guard !model.project.tracks.isEmpty else { return nil }
        let r = NSRect(x: 0, y: trackTop(model.project.tracks.count), width: bounds.width, height: M.addRowHeight)
        return r.minY < bounds.maxY ? r : nil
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
        M.rulerHeight + M.trackGap + CGFloat(model.project.tracks.count) * (trackHeight + M.trackGap) + M.addRowHeight + M.trackGap
            + M.scrollBarHeight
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

    /// Weiteste Stelle, bis zu der sich nach rechts blättern lässt (halbe Breite Luft hinter dem Ende)
    var maxScrollT: Double { max(0, model.project.duration - visibleSeconds * 0.5) }

    /// Lage für den Schiebebalken (Start 0…1, sichtbarer Anteil 0…1); nil = alles passt ins Fenster
    var scrollFractions: (position: Double, visible: Double)? {
        let maxT = maxScrollT
        guard !model.project.isEmpty, model.project.duration > visibleSeconds * 0.98 || scrollT > 0.001, maxT > 0 else { return nil }
        return (min(1, max(0, scrollT / maxT)), min(1, visibleSeconds / (maxT + visibleSeconds)))
    }

    /// Vom Schiebebalken: auf Lage 0…1 blättern
    func scroll(toFraction f: Double) {
        scrollT = min(max(0, f), 1) * maxScrollT
        clampScroll()
        needsDisplay = true
        updatePlayhead()
    }

    func clampScroll() {
        let maxT = maxScrollT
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
        layoutScrollBar()
    }

    func layoutScrollBar() {
        scrollBar.frame = NSRect(x: M.headerWidth, y: bounds.height - M.scrollBarHeight,
                                 width: max(0, bounds.width - M.headerWidth), height: M.scrollBarHeight)
        let hide = scrollFractions == nil
        if scrollBar.isHidden != hide { scrollBar.isHidden = hide }
        scrollBar.needsDisplay = true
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
            guard top < bounds.maxY, top + trackHeight > M.rulerHeight else { continue }
            let selected = model.selectedTracks.contains(track.id)
            let lane = NSRect(x: M.headerWidth, y: top, width: bounds.width - M.headerWidth, height: trackHeight)
            (selected ? Theme.laneSelected : Theme.lane).setFill()
            lane.fill()
            if let d = dropHighlight, d.track == i {
                Theme.accent.withAlphaComponent(0.08).setFill()
                lane.fill()
            }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: lane).addClip()
            if track.hidden { NSGraphicsContext.current?.cgContext.setAlpha(0.32) }
            for c in track.clips {
                let r = clipRect(c, track: i)
                guard r.maxX >= M.headerWidth, r.minX <= bounds.maxX else { continue }
                drawClip(c, rect: r, kind: track.kind, locked: track.locked)
            }
            NSGraphicsContext.restoreGraphicsState()
            drawHeader(track, index: i, top: top, selected: selected)
        }
        drawPausePreview()
        if dropHighlight?.track != nil || dropHighlight == nil { drawAddRow() }
        if let d = dropHighlight, d.track == nil {
            let y = trackTop(p.tracks.count)
            let r = NSRect(x: M.headerWidth, y: y, width: bounds.width - M.headerWidth, height: max(M.addRowHeight, trackHeight))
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

    private func drawClip(_ c: Clip, rect r: NSRect, kind: TrackKind, locked: Bool = false) {
        let color = Theme.color(for: kind)
        let missing = model.library.missing.contains(c.mediaID)
        let selected = model.selectedClips.contains(c.id)
        let shape = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (missing ? Theme.missing.withAlphaComponent(0.22) : color.withAlphaComponent(0.12)).setFill()
        shape.fill()

        // Wellenform (Höhe nach Einstellung: dB oder linear). Ganz nah: die echten Tonwerte statt der Spitzen.
        if !missing, let peaks = model.library.peaks[c.mediaID] {
            let ctx = NSGraphicsContext.current!.cgContext
            let scale = AppSettings.shared.waveScale
            // Sekunden der Datei je Bildpunkt (bei schneller gestelltem Clip entsprechend mehr)
            let spp = c.speed / pxPerSec
            let mid = r.midY, half = r.height / 2 - 4
            let x0 = max(r.minX, M.headerWidth), x1 = min(r.maxX, bounds.maxX)
            ctx.setFillColor(color.withAlphaComponent(0.85).cgColor)
            var detailed = false
            if 1 / spp > Peaks.rate * 2, x1 > x0 {
                let a = c.sourceIn + Double(x0 - r.minX) * spp, b = c.sourceIn + Double(x1 - r.minX) * spp
                if let slice = model.library.slice(c.mediaID, from: a, to: b) {
                    drawSamples(slice, clip: c, rect: r, x0: x0, x1: x1, scale: scale, color: color)
                    detailed = true
                }
            }
            if !detailed {
                let level = peaks.level(forSecondsPerPixel: spp)
                var px = floor(x0)
                while px < x1 {
                    let a = c.sourceIn + Double(px - r.minX) * spp
                    let h = scale.height(peaks.peak(from: a, to: a + spp, level: level) * c.gain) * half
                    if h > 0.25 { ctx.fill(CGRect(x: px, y: mid - h, width: 1, height: 2 * h)) }
                    px += 1
                }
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
            var lx = max(r.minX, M.headerWidth) + 7
            if locked {
                symbol("lock.fill", in: NSRect(x: lx - 1, y: r.minY + 2, width: 12, height: 14), color: Theme.accent, size: 9)
                lx += 14
            }
            text(name, at: NSPoint(x: lx, y: r.minY + 3), size: 11,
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
        if kind == .music, let duck = model.duckCurve {
            drawDuck(duck, clip: c, rect: r)
        }
        if abs(c.speed - 1) > 1e-6, r.width > 60 {
            let label = "\(Int((c.speed * 100).rounded())) %"
            let a = attrs(11, .black, .semibold)
            let sz = (label as NSString).size(withAttributes: a)
            let br = NSRect(x: min(r.maxX, bounds.maxX) - sz.width - 18, y: r.minY + 4, width: sz.width + 12, height: sz.height + 2)
            if br.minX > max(r.minX, M.headerWidth) + 40 {
                Theme.accent.withAlphaComponent(0.9).setFill()
                NSBezierPath(roundedRect: br, xRadius: 4, yRadius: 4).fill()
                (label as NSString).draw(at: NSPoint(x: br.minX + 6, y: br.minY + 1), withAttributes: a)
            }
        }
        if abs(c.gain - 1) >= 0.001, r.width > 70, !dragging {
            let db = c.gain < 0.0005 ? "stumm" : String(format: "%+.1f dB", 20 * log10(Double(c.gain)))
            text(db, at: NSPoint(x: min(r.maxX, bounds.maxX) - 52, y: gy - 15), size: 10, color: .white.withAlphaComponent(0.7))
        }

        if locked {
            // gesperrt: gestrichelter Rand statt Auswahl
            let b = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            b.setLineDash([5, 4], count: 2, phase: 0)
            b.lineWidth = 1.5
            Theme.accent.withAlphaComponent(0.55).setStroke()
            b.stroke()
        } else if selected {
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
        let h = trackHeight
        let r = NSRect(x: 0, y: top, width: M.headerWidth - 1, height: h)
        (selected ? Theme.laneSelected : Theme.header).setFill()
        r.fill()
        if selected {
            Theme.accent.setFill()
            NSRect(x: 0, y: top, width: 3, height: h).fill()
        }
        // Name: normale Schrift, bis zu so vielen Zeilen, wie über den Knöpfen Platz ist; wächst mit der Spur
        let big = min(1, max(0, (h - 92) / 120))
        let layout = nameLayout(track, index: index)
        let color = Theme.color(for: track.kind)
        color.withAlphaComponent(track.hidden ? 0.4 : 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: layout.rect.minY + layout.lineHeight / 2 - 4, width: 8, height: 8)).fill()
        if layout.rect.height > 0 {
            (track.name as NSString).draw(with: layout.rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                          attributes: nameAttributes(size: layout.fontSize, dim: track.hidden))
        }
        // Art der Spur darunter, wenn noch Platz ist
        let kindSize = 11 + 2 * big
        let kindY = layout.rect.minY + layout.usedHeight + 2
        if kindY + kindSize + 3 <= headerButtonRect(.eye, track: index).minY - 2 {
            var kindText = track.kind == .music ? "Musik" : "Stimme"
            if track.kind == .music, model.duckCurve != nil, !track.hidden { kindText += " · wird leiser" }
            if track.hidden { kindText += " · ausgeblendet" }
            if track.locked { kindText += " · gesperrt" }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: 0, y: top, width: M.headerWidth - 8, height: h)).addClip()
            text(kindText, at: NSPoint(x: 28, y: kindY), size: kindSize, color: Theme.secondaryText)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Knöpfe: Auge, Schloss, „⋯“
        for b in HeaderButton.allCases {
            let br = headerButtonRect(b, track: index)
            let hover = hoverButton?.track == index && hoverButton?.button == b
            let active = (b == .eye && track.hidden) || (b == .lock && track.locked)
            (active ? Theme.accent.withAlphaComponent(hover ? 0.32 : 0.22) : NSColor.white.withAlphaComponent(hover ? 0.16 : 0.07)).setFill()
            NSBezierPath(roundedRect: br, xRadius: 6, yRadius: 6).fill()
            let tint = active ? Theme.accent : NSColor.white.withAlphaComponent(hover ? 0.95 : 0.65)
            switch b {
            case .eye: symbol(track.hidden ? "eye.slash" : "eye", in: br, color: tint, size: 12)
            case .lock: symbol(track.locked ? "lock.fill" : "lock.open", in: br, color: tint, size: 12)
            case .menu:
                tint.setFill()
                for k in -1...1 {
                    NSBezierPath(ovalIn: NSRect(x: br.midX + CGFloat(k) * 6 - 1.75, y: br.midY - 1.75, width: 3.5, height: 3.5)).fill()
                }
            }
        }

        // Griff unten: Spur aufziehen
        let grip = hoverResize == index || { if case .resize(let t, _, _) = drag { return t == index }; return false }()
        NSColor.white.withAlphaComponent(grip ? 0.7 : 0.22).setFill()
        let gw: CGFloat = 26
        for k in 0..<2 {
            NSBezierPath(roundedRect: NSRect(x: (M.headerWidth - gw) / 2, y: top + h - 9 + CGFloat(k) * 3.5, width: gw, height: 1.5),
                         xRadius: 0.75, yRadius: 0.75).fill()
        }
        if grip {
            Theme.accent.withAlphaComponent(0.8).setFill()
            NSRect(x: 0, y: top + h + M.trackGap / 2 - 1, width: bounds.width, height: 2).fill()
        }
    }

    private func nameAttributes(size: CGFloat, dim: Bool) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        return [.font: NSFont.systemFont(ofSize: size, weight: .regular),
                .foregroundColor: dim ? Theme.secondaryText : Theme.text,
                .paragraphStyle: para]
    }

    /// Wo der Spurname steht: Rechteck (so viele ganze Zeilen, wie über den Knöpfen Platz haben) und genutzte Höhe
    func nameLayout(_ track: Track, index: Int) -> (rect: NSRect, usedHeight: CGFloat, lineHeight: CGFloat, fontSize: CGFloat) {
        let h = trackHeight
        let big = min(1, max(0, (h - 92) / 120))
        let size = 13 + 4 * big
        let font = NSFont.systemFont(ofSize: size, weight: .regular)
        let line = ceil(font.ascender - font.descender + font.leading) + 1
        let top = trackTop(index) + (h < 80 ? 5 : 9)
        let room = headerButtonRect(.eye, track: index).minY - 4 - top
        let lines = max(0, min(4, Int(floor(room / line))))
        let width = M.headerWidth - 28 - 10
        let rect = NSRect(x: 28, y: top, width: width, height: CGFloat(lines) * line)
        let needed = (track.name as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin],
                                                          attributes: nameAttributes(size: size, dim: false)).height
        return (rect, min(rect.height, ceil(needed)), line, size)
    }

    /// SF-Symbol eingefärbt und mittig in `r`
    private var symbolCache: [String: NSImage] = [:]
    private func symbol(_ name: String, in r: NSRect, color: NSColor, size: CGFloat) {
        let key = "\(name)|\(size)|\(color.description)"
        let img: NSImage
        if let cached = symbolCache[key] {
            img = cached
        } else {
            let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let made = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
            symbolCache[key] = made
            img = made
        }
        let sz = img.size
        img.draw(in: NSRect(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2, width: sz.width, height: sz.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Ganz nah: echte Tonwerte. Mehrere Werte je Punkt → senkrechte Striche von kleinstem bis größtem Wert;
    /// weniger → Linie durch die einzelnen Werte (ab ~6 Punkten Abstand mit Punkten).
    private func drawSamples(_ slice: SampleSlice, clip c: Clip, rect r: NSRect, x0: CGFloat, x1: CGFloat,
                             scale: WaveScale, color: NSColor) {
        let ctx = NSGraphicsContext.current!.cgContext
        let mid = r.midY, half = r.height / 2 - 4
        func y(_ v: Float) -> CGFloat { mid - (v < 0 ? -1 : 1) * scale.height(abs(v) * c.gain) * half }
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.fill(CGRect(x: x0, y: mid - 0.5, width: x1 - x0, height: 1))
        ctx.setFillColor(color.withAlphaComponent(0.9).cgColor)
        ctx.setStrokeColor(color.withAlphaComponent(0.95).cgColor)
        let spp = c.speed / pxPerSec   // Sekunden der Datei je Bildpunkt
        let perPx = slice.rate * spp
        if perPx >= 1.5 {
            var px = floor(x0)
            while px < x1 {
                let a = c.sourceIn + Double(px - r.minX) * spp
                if let (lo, hi) = slice.range(a, a + spp) {
                    let top = y(hi), bottom = y(lo)
                    ctx.fill(CGRect(x: px, y: min(top, bottom), width: 1, height: max(1, abs(bottom - top))))
                }
                px += 1
            }
        } else {
            let a = c.sourceIn + Double(x0 - r.minX) * spp, b = c.sourceIn + Double(x1 - r.minX) * spp
            let i0 = max(0, Int(((a - slice.start) * slice.rate).rounded(.down)) - 1)
            let i1 = min(slice.values.count - 1, Int(((b - slice.start) * slice.rate).rounded(.up)) + 1)
            guard i1 > i0 else { return }
            let path = CGMutablePath()
            var dots: [CGPoint] = []
            for i in i0...i1 {
                let t = slice.start + Double(i) / slice.rate
                let pt = CGPoint(x: r.minX + CGFloat((t - c.sourceIn) / spp), y: y(slice.values[i]))
                if i == i0 { path.move(to: pt) } else { path.addLine(to: pt) }
                dots.append(pt)
            }
            ctx.addPath(path)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            if 1 / perPx >= 6 { for d in dots { ctx.fillEllipse(in: CGRect(x: d.x - 2, y: d.y - 2, width: 4, height: 4)) } }
        }
    }

    /// „Spur hinzufügen“: Plus und Hinweis unter der letzten Spur
    private func drawAddRow() {
        guard let row = addRowRect else { return }
        let r = NSRect(x: 0, y: row.minY, width: row.width, height: M.addRowHeight)
        let alpha: CGFloat = hoverAddRow ? 1 : 0.7
        let c = NSPoint(x: 26, y: r.midY)
        let circle = NSBezierPath(ovalIn: NSRect(x: c.x - 12, y: c.y - 12, width: 24, height: 24))
        Theme.accent.withAlphaComponent(hoverAddRow ? 0.25 : 0.12).setFill()
        circle.fill()
        Theme.accent.withAlphaComponent(alpha).setStroke()
        circle.lineWidth = 1.5
        circle.stroke()
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: c.x - 5.5, y: c.y))
        plus.line(to: NSPoint(x: c.x + 5.5, y: c.y))
        plus.move(to: NSPoint(x: c.x, y: c.y - 5.5))
        plus.line(to: NSPoint(x: c.x, y: c.y + 5.5))
        plus.lineWidth = 2
        plus.lineCapStyle = .round
        plus.stroke()
        text("Spur hinzufügen", at: NSPoint(x: 46, y: r.midY - 9), size: 13, color: Theme.accent.withAlphaComponent(alpha), weight: .medium)
        let lane = NSRect(x: M.headerWidth + 4, y: r.minY + 4, width: r.width - M.headerWidth - 8, height: r.height - 8)
        let dashed = NSBezierPath(roundedRect: lane, xRadius: 6, yRadius: 6)
        dashed.setLineDash([5, 4], count: 2, phase: 0)
        dashed.lineWidth = 1
        NSColor.white.withAlphaComponent(hoverAddRow ? 0.3 : 0.12).setStroke()
        dashed.stroke()
        text("Weitere Aufnahmen hierher ziehen oder klicken", at: NSPoint(x: lane.minX + 14, y: lane.midY - 8), size: 12,
             color: Theme.secondaryText.withAlphaComponent(hoverAddRow ? 1 : 0.7))
    }

    /// Ducking-Kurve im Musik-Clip: wo die Musik unter Sprache leiser wird
    private func drawDuck(_ duck: DuckCurve, clip c: Clip, rect r: NSRect) {
        let x0 = max(r.minX + 2, M.headerWidth), x1 = min(r.maxX - 2, bounds.maxX)
        guard x1 > x0 else { return }
        let path = NSBezierPath()
        var px = x0
        var first = true
        while px <= x1 {
            let g = c.gain * duck.value(at: time(px))
            let pt = NSPoint(x: px, y: gainY(g, in: r))
            if first { path.move(to: pt); first = false } else { path.line(to: pt) }
            px += 2
        }
        path.lineWidth = 2
        Theme.accent.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }

    /// Vorschau „Stille kürzen“: diese Stellen fallen heraus
    private func drawPausePreview() {
        guard !model.pausePreview.isEmpty else { return }
        let top = M.rulerHeight, bottom = min(bounds.maxY, trackTop(model.project.tracks.count))
        for r in model.pausePreview {
            let a = max(x(r.lowerBound), M.headerWidth), b = min(x(r.upperBound), bounds.maxX)
            guard b > a else { continue }
            let rect = NSRect(x: a, y: top, width: max(2, b - a), height: bottom - top)
            Theme.missing.withAlphaComponent(0.22).setFill()
            rect.fill()
            Theme.missing.withAlphaComponent(0.8).setFill()
            NSRect(x: rect.minX, y: top, width: 1, height: rect.height).fill()
            NSRect(x: rect.maxX - 1, y: top, width: 1, height: rect.height).fill()
        }
    }

    private func drawRuler() {
        let r = NSRect(x: 0, y: 0, width: bounds.width, height: M.rulerHeight)
        Theme.ruler.setFill()
        r.fill()
        let steps: [Double] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300,
                               600, 900, 1800, 3600]
        let step = steps.first { $0 * pxPerSec >= 80 } ?? 3600
        let digits = step < 0.01 ? 3 : step < 0.1 ? 2 : 1
        var n = floor(max(0, scrollT) / step)
        let end = time(bounds.maxX)
        NSColor.white.withAlphaComponent(0.25).setFill()
        // Stelle aus Zählwert × Schritt (kein Aufsummieren – sonst wandern die Striche bei kleinen Schritten)
        var t = n * step
        while t <= end {
            let px = x(t)
            if px >= M.headerWidth {
                NSRect(x: px, y: M.rulerHeight - 8, width: 1, height: 8).fill()
                let label = step < 1 ? TimeText.fine(t, digits: digits) : TimeText.format(t, tenths: false)
                text(label, at: NSPoint(x: px + 4, y: 5), size: 10, color: Theme.secondaryText)
                // Zwischenstriche
                for k in 1..<4 {
                    let sx = x(t + step * Double(k) / 4)
                    if sx > M.headerWidth { NSRect(x: sx, y: M.rulerHeight - 4, width: 1, height: 4).fill() }
                }
            }
            n += 1
            t = n * step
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
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Mauszeiger über Cursor-Bereiche (nicht per `NSCursor.set` im Mausweg): sonst setzt AppKit den Zeiger bei jeder
    /// Bewegung der Abspiellinie auf den Pfeil zurück, und die Hand flackert beim Abspielen.
    override func resetCursorRects() {
        switch drag {
        case .gain, .move:
            addCursorRect(visibleRect, cursor: .closedHand)
            return
        case .resize:
            addCursorRect(visibleRect, cursor: .resizeUpDown)
            return
        default:
            break
        }
        if let r = emptyAddRect { addCursorRect(r, cursor: .pointingHand) }
        if let r = addRowRect { addCursorRect(r, cursor: .pointingHand) }
        let lanes = NSRect(x: M.headerWidth, y: M.rulerHeight, width: max(0, bounds.width - M.headerWidth), height: max(0, bounds.height - M.rulerHeight))
        if !model.project.isEmpty {
            addCursorRect(NSRect(x: M.headerWidth, y: 0, width: max(0, bounds.width - M.headerWidth), height: M.rulerHeight),
                          cursor: .resizeLeftRight)
        }
        for (i, track) in model.project.tracks.enumerated() {
            let top = trackTop(i)
            guard top < bounds.maxY, top + trackHeight > M.rulerHeight else { continue }
            for b in HeaderButton.allCases { addCursorRect(headerButtonRect(b, track: i), cursor: .pointingHand) }
            addCursorRect(NSRect(x: 0, y: top + trackHeight - M.resizeGrab, width: bounds.width, height: M.resizeGrab + M.trackGap + 2),
                          cursor: .resizeUpDown)
            guard !track.locked else { continue }
            for c in track.clips {
                let r = clipRect(c, track: i)
                let gy = gainY(c.gain, in: r)
                let grab = NSRect(x: r.minX, y: gy - M.gainGrab, width: r.width, height: 2 * M.gainGrab).intersection(lanes)
                if !grab.isEmpty { addCursorRect(grab, cursor: .openHand) }
            }
        }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        window?.invalidateCursorRects(for: self)
        layoutScrollBar()
        // Hilfetexte: voller Spurname, Bedeutung der Knöpfe
        removeAllToolTips()
        for i in model.project.tracks.indices {
            let top = trackTop(i)
            guard top < bounds.maxY, top + trackHeight > M.rulerHeight else { continue }
            addToolTip(NSRect(x: 0, y: top, width: M.headerWidth, height: trackHeight), owner: self, userData: nil)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let i = trackIndex(at: point.y) else { return "" }
        let track = model.project.tracks[i]
        if let (_, b) = headerButton(at: point) {
            switch b {
            case .eye: return track.hidden ? "Spur wieder einblenden (wieder zu hören)" : "Spur ausblenden: nicht zu hören, auch nicht im Export"
            case .lock: return track.locked ? "Spur entsperren" : "Spur sperren: lässt sich nicht mehr schneiden, verschieben oder löschen"
            case .menu: return "Spur-Menü: umbenennen, Stimme/Musik, Lücken schließen, entfernen"
            }
        }
        return track.name
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let overAdd = emptyAddRect?.contains(p) ?? false
        let overRow = addRowRect?.contains(p) ?? false
        let button = headerButton(at: p)
        let resize = resizeTrack(at: p)
        let buttonChanged = button?.track != hoverButton?.track || button?.button != hoverButton?.button
        if overAdd != hoverAdd || overRow != hoverAddRow || buttonChanged || resize != hoverResize {
            hoverAdd = overAdd
            hoverAddRow = overRow
            hoverButton = button
            hoverResize = resize
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverAdd || hoverAddRow || hoverButton != nil || hoverResize != nil {
            hoverAdd = false
            hoverAddRow = false
            hoverButton = nil
            hoverResize = nil
            needsDisplay = true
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
        if let i = resizeTrack(at: p) {
            drag = .resize(track: i, startY: p.y, startHeight: AppSettings.shared.trackHeight)
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
            return
        }
        if let (i, b) = headerButton(at: p) {
            let id = model.project.tracks[i].id
            switch b {
            case .eye: model.toggleHidden(track: id)
            case .lock: model.toggleLock(track: id)
            case .menu:
                let r = headerButtonRect(.menu, track: i)
                trackMenu(i).popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY + 4), in: self)
            }
            needsDisplay = true
            return
        }
        if let r = addRowRect, r.contains(p) {
            hoverAddRow = false
            needsDisplay = true
            onAddFiles?()
            return
        }
        let extend = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        drag = .none
        if p.y < M.rulerHeight {
            if p.x > M.headerWidth { startScrub(at: p) }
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
            let locked = model.project.tracks[i].locked
            if !locked, abs(p.y - gainY(c.gain, in: r)) <= M.gainGrab {
                model.beginLive()
                drag = .gain(clip: c.id)
                window?.invalidateCursorRects(for: self)
                applyGain(c.id, y: p.y)
                return
            }
            // Abspiellinie greifen geht auch über einem Clip
            if !extend, nearPlayhead(p) { startScrub(at: p); return }
            // Gesperrte Spur: Clip bleibt, wo er ist – Ziehen bewegt nur die Abspiellinie
            if locked {
                model.selectTrack(model.project.tracks[i].id, extend: extend)
                if !extend { startScrub(at: p) }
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
        if !extend { startScrub(at: p) }
    }

    /// Abspiellinie an die Maus und mitziehen; der Ton folgt langsam (Transport.beginScrub)
    private func startScrub(at p: NSPoint) {
        drag = .scrub
        model.transport.beginScrub(at: max(0, time(max(p.x, M.headerWidth))))
        updatePlayhead()
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .none:
            break
        case .scrub:
            model.transport.scrub(to: max(0, time(min(max(p.x, M.headerWidth), bounds.maxX))))
        case .gain(let id):
            applyGain(id, y: p.y)
        case .resize(let i, let startY, let startHeight):
            // Alle Spuren gleich hoch; die gegriffene Kante folgt der Maus
            AppSettings.shared.setTrackHeight(startHeight + Double(p.y - startY) / Double(i + 1))
            needsDisplay = true
        case .pending(let id, let start):
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
            let ids = model.selectedClips.contains(id) ? model.selectedClips : [id]
            model.beginLive()
            drag = .move(clip: id, start: start, origin: model.project, ids: ids)
            window?.invalidateCursorRects(for: self)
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
        case .move:
            // Mit Magnet schließen sich Lücken, die das Verschieben auf allen Spuren hinterlassen hat (gleicher ⌘Z-Schritt)
            if model.project.magnet { model.live({ Edit.closeAllGaps(&$0) }, mixOnly: false) }
            model.endLive()
        case .gain:
            model.endLive()
        case .scrub:
            model.transport.endScrub()
        default:
            break
        }
        drag = .none
        snapTime = nil
        gainLabel = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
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
        if p.x < M.headerWidth, let i = trackIndex(at: p.y) { return trackMenu(i) }
        if let (ti, c) = hitClip(p), !model.project.tracks[ti].locked {
            if !model.selectedClips.contains(c.id) { model.selectClip(c.id, extend: false) }
            menu.addItem(item("Teilen an der Abspiellinie   S") { [weak self] in self?.model.splitAtPlayhead() })
            menu.addItem(item("Lautstärke auf 100 %") { [weak self] in
                guard let self else { return }
                self.model.setGain(1, clips: self.model.selectedClips)
            })
            let tempo = NSMenuItem(title: "Tempo (auch im Export)", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for v in [0.75, 0.9, 1.0, 1.1, 1.25, 1.5] {
                let it = item("\(Int(v * 100)) %\(v == 1 ? " (normal)" : v < 1 ? " langsamer" : " schneller")") { [weak self] in
                    guard let self else { return }
                    self.model.setSpeed(v, clips: self.model.selectedClips)
                }
                it.state = abs(c.speed - v) < 1e-6 ? .on : .off
                sub.addItem(it)
            }
            tempo.submenu = sub
            menu.addItem(tempo)
            menu.addItem(.separator())
            menu.addItem(item("Löschen   ⌫") { [weak self] in self?.model.deleteSelection() })
            return menu
        }
        return nil
    }

    /// Menü einer Spur (Rechtsklick auf den Spurkopf oder Knopf „⋯“)
    func trackMenu(_ i: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let track = model.project.tracks[i]
        menu.addItem(item("Umbenennen …") { [weak self] in self?.rename(track: track.id) })
        menu.addItem(item(track.hidden ? "Einblenden (wieder zu hören)" : "Ausblenden (nicht zu hören)") { [weak self] in
            self?.model.toggleHidden(track: track.id)
        })
        menu.addItem(item(track.locked ? "Entsperren" : "Sperren (nichts mehr ändern)") { [weak self] in
            self?.model.toggleLock(track: track.id)
        })
        let voice = item("Stimme") { [weak self] in self?.model.setKind(.voice, track: track.id) }
        voice.state = track.kind == .voice ? .on : .off
        voice.isEnabled = !track.locked
        let music = item("Musik (wird leiser, wenn jemand spricht)") { [weak self] in self?.model.setKind(.music, track: track.id) }
        music.state = track.kind == .music ? .on : .off
        music.isEnabled = !track.locked
        menu.addItem(.separator())
        menu.addItem(voice)
        menu.addItem(music)
        menu.addItem(.separator())
        let gaps = item("Lücken dieser Spur schließen") { [weak self] in self?.model.closeGaps(track: track.id) }
        gaps.isEnabled = !track.locked && !Edit.gaps(in: track).isEmpty
        menu.addItem(gaps)
        menu.addItem(.separator())
        let remove = item("Spur entfernen") { [weak self] in self?.model.removeTrack(track.id) }
        remove.isEnabled = !track.locked
        menu.addItem(remove)
        return menu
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
        let over = trackIndex(at: p.y).flatMap { model.project.tracks[$0].locked ? nil : $0 }
        dropHighlight = (over, max(0, time(p.x)))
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

/// Schiebebalken unten in der Zeitleiste – erscheint, sobald das Projekt länger ist als das Fenster.
/// Griff ziehen blättert, Klick daneben springt dorthin.
@MainActor
final class TimelineScrollBar: NSView {
    weak var timeline: TimelineView?
    private var grabOffset: CGFloat?
    private var hover = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var thumbRect: NSRect {
        guard let f = timeline?.scrollFractions else { return .zero }
        let track = bounds.insetBy(dx: 4, dy: 3)
        let w = max(40, track.width * CGFloat(f.visible))
        return NSRect(x: track.minX + (track.width - w) * CGFloat(f.position), y: track.minY, width: w, height: track.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.header.setFill()
        bounds.fill()
        NSColor.white.withAlphaComponent(0.06).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        let t = thumbRect
        guard !t.isEmpty else { return }
        (grabOffset != nil ? Theme.accent.withAlphaComponent(0.85) : NSColor.white.withAlphaComponent(hover ? 0.45 : 0.3)).setFill()
        NSBezierPath(roundedRect: t, xRadius: t.height / 2, yRadius: t.height / 2).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let t = thumbRect
        guard !t.isEmpty else { return }
        // Daneben geklickt: Griff mittig dorthin, dann weiterziehen wie am Griff
        grabOffset = t.contains(p) ? p.x - t.minX : t.width / 2
        move(to: p.x)
    }

    override func mouseDragged(with event: NSEvent) {
        move(to: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        grabOffset = nil
        needsDisplay = true
    }

    private func move(to x: CGFloat) {
        guard let grabOffset, let timeline else { return }
        let track = bounds.insetBy(dx: 4, dy: 3)
        let w = thumbRect.width
        guard track.width - w > 0 else { return }
        timeline.scroll(toFraction: Double((x - grabOffset - track.minX) / (track.width - w)))
        needsDisplay = true
    }
}
