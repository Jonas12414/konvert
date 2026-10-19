import AppKit
import KonvertCore

/// What one wheel shows: slice labels (target formats or tools) and what a drop on slice `i` does.
struct WheelContent {
    var labels: [String]
    /// Centre text while no slice is hovered ("2 files", "Tools · 1 file").
    var caption: String
    var onDrop: (Int, [URL]) -> Void
    /// Photos, Mail and Safari drop file promises instead of URLs. Called during the drop.
    var onPromiseDrop: (Int, [NSFilePromiseReceiver]) -> Void
    /// Slices these files can't use, by index, with the reason ("no audio track"). Runs in the background once the
    /// wheel is visible (ffprobe, cached); the slices grey out when it answers.
    var probe: (@Sendable () async -> [Int: String])?
}

/// Shows the wheel centred on the cursor and hides it when the drag ends.
@MainActor
final class WheelController {
    private lazy var view = WheelView(frame: .zero)
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        return panel
    }()
    private var releaseTimer: Timer?
    /// The tools wheel for this drag, offered when ⌥ is pressed after the format wheel appeared.
    private var upgrade: (() -> WheelContent?)?
    /// Bumped whenever the slices change, so a late probe answer can't grey out another wheel's slices.
    private var generation = 0
    private var probeTask: Task<Void, Never>?
    /// A drop on a slice that hadn't armed yet (released within the dwell): nothing happens, so say why.
    var onIgnoredDrop: (() -> Void)? {
        get { view.onIgnoredDrop }
        set { view.onIgnoredDrop = newValue }
    }

    /// - Parameter upgrade: switches to the tools wheel once ⌥ goes down during the drag. One way only:
    ///   letting go of the keys before the drop must not swap the slices under the cursor.
    func show(_ content: WheelContent, at point: NSPoint, upgrade: (() -> WheelContent?)? = nil) {
        configure(content)
        self.upgrade = upgrade
        place(centeredAt: point)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        watchForRelease()
    }

    func hide() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        upgrade = nil
        probeTask?.cancel()
        generation += 1
        panel.orderOut(nil)
    }

    /// The view is the drawn wheel plus a margin that still counts as a hit. Near a screen edge the drawn wheel is
    /// kept on screen; the margin may hang over the edge.
    private func place(centeredAt point: NSPoint) {
        let side = view.layout.diameter
        let radius = view.layout.outerRadius
        var center = point
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            let frame = screen.frame
            center.x = min(max(center.x, frame.minX + radius), frame.maxX - radius)
            center.y = min(max(center.y, frame.minY + radius), frame.maxY - radius)
        }
        panel.setFrame(NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), display: true)
    }

    private func configure(_ content: WheelContent) {
        generation += 1
        let token = generation
        let oldSide = view.layout.diameter
        view.configure(labels: content.labels, caption: content.caption)
        if panel.isVisible, view.layout.diameter != oldSide {
            place(centeredAt: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        }
        view.onDrop = { [weak self] index, urls in
            self?.hide()
            content.onDrop(index, urls)
        }
        view.onPromiseDrop = { [weak self] index, receivers in
            self?.hide()
            content.onPromiseDrop(index, receivers)
        }
        probeTask?.cancel()
        guard let probe = content.probe else { return }
        let labels = content.labels
        probeTask = Task { [weak self] in
            let unavailable = await probe()
            guard let self, !Task.isCancelled, self.generation == token, !unavailable.isEmpty else { return }
            let summary = unavailable.keys.sorted().map { "\(labels[$0]) (\(unavailable[$0] ?? ""))" }.joined(separator: ", ")
            Log.drag.notice("greyed out: \(summary, privacy: .public)")
            self.view.setUnavailable(unavailable)
        }
    }

    /// Global monitors don't reliably see the mouse-up that ends a Finder drag, so poll the
    /// button state. The short grace period lets a drop on the wheel be delivered first.
    private func watchForRelease() {
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRelease() }
        }
    }

    private func checkRelease() {
        if let upgrade, NSEvent.modifierFlags.contains(.option) {
            self.upgrade = nil
            if let tools = upgrade() {
                Log.drag.notice("⌥ pressed during the drag: tools wheel")
                configure(tools)
            }
        }
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        releaseTimer?.invalidate()
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }
}

/// One or two rings of slices (formats or tools) around a cancel hole; geometry from `WheelLayout`. The whole view
/// is the drop target, so a drop a little outside the drawn wheel still counts. A slice only becomes the drop target
/// once the cursor rested on it for a moment (`SliceArming`); greyed-out slices never do.
final class WheelView: NSView {
    private(set) var layout = WheelLayout(sliceCount: 0)

    var onDrop: ((Int, [URL]) -> Void)?
    var onPromiseDrop: ((Int, [NSFilePromiseReceiver]) -> Void)?
    var onIgnoredDrop: (() -> Void)?
    private var labels: [String] = []
    private var caption = ""
    /// Greyed-out slices and why.
    private var unavailable: [Int: String] = [:]
    private var arming = SliceArming()
    /// The slice under the cursor, armed or not (for the centre text).
    private var hovered: Int?
    private var armTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError("WheelView is code-only") }

    func configure(labels: [String], caption: String) {
        self.labels = Array(labels.prefix(WheelLayout.maxSlices))
        self.caption = caption
        layout = WheelLayout(sliceCount: self.labels.count)
        unavailable = [:]
        arming.reset()
        hovered = nil
        armTimer?.invalidate()
        needsDisplay = true
    }

    func setUnavailable(_ unavailable: [Int: String]) {
        self.unavailable = unavailable
        updateHover(hovered) // disarms a slice that just got greyed out
    }

    /// For `UISnapshot`: the cursor rests on `slice` (armed unless greyed out), then moved on to `pending`.
    func simulateHover(_ slice: Int?, then pending: Int? = nil) {
        arming.update(hovering: slice, enabled: slice.map { unavailable[$0] == nil } ?? true, at: 0)
        arming.update(hovering: slice, enabled: slice.map { unavailable[$0] == nil } ?? true, at: 1)
        hovered = slice
        if let pending {
            arming.update(hovering: pending, at: 1.01)
            hovered = pending
        }
        needsDisplay = true
    }

    // MARK: hover and arming

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func slice(at point: CGPoint) -> Int? {
        layout.slice(at: CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY))
    }

    private func updateHover(_ slice: Int?) {
        hovered = slice
        let changed = arming.update(hovering: slice, enabled: slice.map { unavailable[$0] == nil } ?? true, at: now)
        if changed, arming.armed != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        armTimer?.invalidate()
        armTimer = nil
        if let armsAt = arming.armsAt {
            // Arms while the cursor rests without moving, too.
            armTimer = Timer.scheduledTimer(withTimeInterval: max(armsAt - now, 0) + 0.005, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updateHover(self.hovered)
                }
            }
        }
        needsDisplay = true
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !labels.isEmpty else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        NSColor(calibratedWhite: 0.1, alpha: 0.94).setFill()
        let outer = layout.outerRadius
        NSBezierPath(ovalIn: NSRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2)).fill()
        NSGraphicsContext.restoreGraphicsState()

        for ring in layout.rings where !ring.slices.isEmpty {
            let step = ring.step
            let gap: CGFloat = ring.slices.count > 1 ? 0.015 : 0
            let first = layout.labelCenter(of: ring.slices.lowerBound)
            let labelRadius = hypot(first.x, first.y)
            // Chord of one slice at the label radius: wider labels ("Strip metadata") wrap onto two lines.
            let labelWidth = min(ring.slices.count > 1 ? 2 * labelRadius * sin(step / 2) - 10 : .infinity,
                                 ring.outerRadius - ring.innerRadius)
            let fontSize: CGFloat = layout.rings.count == 1 ? (labels.count > 9 ? 13 : 15)
                : ring.slices.lowerBound == 0 ? 14 : (ring.slices.count > 10 ? 12 : 13)
            for index in ring.slices {
                let mid = layout.midAngle(of: index)
                let isUnavailable = unavailable[index] != nil
                let fill: NSColor = index == arming.armed ? .controlAccentColor
                    : isUnavailable ? NSColor(calibratedWhite: 0.12, alpha: 1)
                    : index == arming.pending ? NSColor(calibratedWhite: 0.26, alpha: 1)
                    : NSColor(calibratedWhite: 0.17, alpha: 1)
                fill.setFill()
                sector(around: center, ring: ring, from: mid - step / 2 + gap, to: mid + step / 2 - gap).fill()

                let offset = layout.labelCenter(of: index)
                drawLabel(labels[index], at: CGPoint(x: center.x + offset.x, y: center.y + offset.y),
                          size: fontSize, weight: .semibold,
                          alpha: isUnavailable ? 0.3 : index == arming.armed ? 1 : 0.9, maxWidth: labelWidth)
            }
        }

        NSColor(calibratedWhite: 0.07, alpha: 1).setFill()
        let hole = layout.holeRadius - 5
        NSBezierPath(ovalIn: NSRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2)).fill()
        drawLabel(centerText, at: center, size: 11, weight: .medium, alpha: 0.75, maxWidth: hole * 2 - 8)
    }

    /// Why a hovered slice is greyed out, else where a drop goes now, else the caption.
    private var centerText: String {
        if let hovered, labels.indices.contains(hovered), let reason = unavailable[hovered] {
            return "\(labels[hovered]): \(reason)"
        }
        if let armed = arming.armed, labels.indices.contains(armed) { return "→ \(labels[armed])" }
        return caption
    }

    private func sector(around center: CGPoint, ring: WheelLayout.Ring, from start: CGFloat, to end: CGFloat) -> NSBezierPath {
        let degrees = { (radians: CGFloat) in radians * 180 / .pi }
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: ring.outerRadius, startAngle: degrees(start), endAngle: degrees(end), clockwise: false)
        path.appendArc(withCenter: center, radius: ring.innerRadius, startAngle: degrees(end), endAngle: degrees(start), clockwise: true)
        path.close()
        return path
    }

    /// Centred at `point`; wider than `maxWidth` breaks at the space nearest the middle (one break at most).
    private func drawLabel(_ text: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat,
                           maxWidth: CGFloat = .infinity) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ]
        var lines = [text]
        if NSAttributedString(string: text, attributes: attributes).size().width > maxWidth,
           let space = text.indices.filter({ text[$0] == " " })
               .min(by: { abs(text.distance(from: text.startIndex, to: $0) - text.count / 2)
                          < abs(text.distance(from: text.startIndex, to: $1) - text.count / 2) }) {
            lines = [String(text[..<space]), String(text[text.index(after: space)...])]
        }
        let strings = lines.map { NSAttributedString(string: $0, attributes: attributes) }
        let lineHeight = strings[0].size().height
        var y = point.y + CGFloat(strings.count) * lineHeight / 2 - lineHeight
        for string in strings {
            string.draw(at: CGPoint(x: point.x - string.size().width / 2, y: y))
            y -= lineHeight
        }
    }

    // MARK: drop target

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { updateHover(nil) }

    /// The copy badge shows over any usable slice; whether the drop counts is decided at the drop (armed or not).
    private func track(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateHover(slice(at: convert(sender.draggingLocation, from: nil)))
        if arming.armed != nil { return .copy }
        if let hovered, unavailable[hovered] == nil { return .copy }
        return [] // the centre hole cancels, a greyed-out slice does nothing
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        updateHover(slice(at: convert(sender.draggingLocation, from: nil)))
        if arming.armed == nil, let hovered, labels.indices.contains(hovered), unavailable[hovered] == nil {
            Log.drag.notice("drop on \(self.labels[hovered], privacy: .public) before it armed: ignored")
            onIgnoredDrop?()
        }
        return arming.armed != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let index = arming.armed, labels.indices.contains(index), unavailable[index] == nil else { return false }
        if let hovered, hovered != index, labels.indices.contains(hovered) {
            Log.drag.notice("drop slipped onto \(self.labels[hovered], privacy: .public); kept \(self.labels[index], privacy: .public)")
        }
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        arming.reset()
        armTimer?.invalidate()
        if urls.isEmpty {
            // File promises must be called in now, while the drop is being performed.
            let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
            guard !receivers.isEmpty else { return false }
            onPromiseDrop?(index, receivers)
            return true
        }
        onDrop?(index, urls)
        return true
    }
}
