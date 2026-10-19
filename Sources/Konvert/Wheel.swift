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
}

/// Shows the wheel centred on the cursor and hides it when the drag ends.
@MainActor
final class WheelController {
    private lazy var view = WheelView(frame: NSRect(x: 0, y: 0, width: WheelView.diameter, height: WheelView.diameter))
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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

    /// - Parameter upgrade: switches to the tools wheel once ⌥ goes down during the drag. One way only:
    ///   letting go of the keys before the drop must not swap the slices under the cursor.
    func show(_ content: WheelContent, at point: NSPoint, upgrade: (() -> WheelContent?)? = nil) {
        configure(content)
        self.upgrade = upgrade

        let side = WheelView.diameter
        var origin = NSPoint(x: point.x - side / 2, y: point.y - side / 2)
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
            let frame = screen.frame
            origin.x = min(max(origin.x, frame.minX), frame.maxX - side)
            origin.y = min(max(origin.y, frame.minY), frame.maxY - side)
        }
        panel.setFrameOrigin(origin)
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
        panel.orderOut(nil)
    }

    private func configure(_ content: WheelContent) {
        view.configure(labels: content.labels, caption: content.caption)
        view.onDrop = { [weak self] index, urls in
            self?.hide()
            content.onDrop(index, urls)
        }
        view.onPromiseDrop = { [weak self] index, receivers in
            self?.hide()
            content.onPromiseDrop(index, receivers)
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

/// Ring of slices (formats or tools) around a cancel hole. Each slice is a drop target.
final class WheelView: NSView {
    static let diameter: CGFloat = 340
    static let maxSlices = 12
    private let innerRadius: CGFloat = 52
    private let outerRadius: CGFloat = 158

    var onDrop: ((Int, [URL]) -> Void)?
    var onPromiseDrop: ((Int, [NSFilePromiseReceiver]) -> Void)?
    private var labels: [String] = []
    private var caption = ""
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            if hovered != nil {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError("WheelView is code-only") }

    func configure(labels: [String], caption: String) {
        self.labels = labels
        self.caption = caption
        hovered = nil
        needsDisplay = true
    }

    // MARK: geometry — slice 0 is centred at 12 o'clock, then clockwise

    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var step: CGFloat { 2 * .pi / CGFloat(max(labels.count, 1)) }
    private func midAngle(_ index: Int) -> CGFloat { .pi / 2 - CGFloat(index) * step }

    private func slice(at point: CGPoint) -> Int? {
        let dx = point.x - center.x, dy = point.y - center.y
        let radius = hypot(dx, dy)
        guard !labels.isEmpty, radius >= innerRadius, radius <= outerRadius + 30 else { return nil }
        var angle = (.pi / 2 - atan2(dy, dx) + step / 2).truncatingRemainder(dividingBy: 2 * .pi)
        if angle < 0 { angle += 2 * .pi }
        return Int(angle / step) % labels.count
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !labels.isEmpty else { return }

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.set()
        NSColor(calibratedWhite: 0.1, alpha: 0.94).setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - outerRadius, y: center.y - outerRadius,
                                    width: outerRadius * 2, height: outerRadius * 2)).fill()
        NSGraphicsContext.restoreGraphicsState()

        let gap: CGFloat = labels.count > 1 ? 0.015 : 0
        let labelRadius = (innerRadius + outerRadius) / 2 + 6
        // Chord of one slice at the label radius: wider labels ("Strip metadata") wrap onto two lines.
        let labelWidth = min(labels.count > 1 ? 2 * labelRadius * sin(step / 2) - 10 : .infinity, outerRadius - innerRadius)
        for (index, label) in labels.enumerated() {
            let mid = midAngle(index)
            let path = sector(from: mid - step / 2 + gap, to: mid + step / 2 - gap)
            (index == hovered ? NSColor.controlAccentColor : NSColor(calibratedWhite: 0.17, alpha: 1)).setFill()
            path.fill()

            drawLabel(label, at: CGPoint(x: center.x + cos(mid) * labelRadius, y: center.y + sin(mid) * labelRadius),
                      size: labels.count > 9 ? 13 : 15, weight: .semibold, alpha: index == hovered ? 1 : 0.9, maxWidth: labelWidth)
        }

        NSColor(calibratedWhite: 0.07, alpha: 1).setFill()
        let hole = innerRadius - 5
        NSBezierPath(ovalIn: NSRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2)).fill()
        let text = hovered.map { "→ \(labels[$0])" } ?? caption
        drawLabel(text, at: center, size: 11, weight: .medium, alpha: 0.75, maxWidth: hole * 2 - 10)
    }

    private func sector(from start: CGFloat, to end: CGFloat) -> NSBezierPath {
        let degrees = { (radians: CGFloat) in radians * 180 / .pi }
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: outerRadius, startAngle: degrees(start), endAngle: degrees(end), clockwise: false)
        path.appendArc(withCenter: center, radius: innerRadius, startAngle: degrees(end), endAngle: degrees(start), clockwise: true)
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
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { hovered = nil }

    private func track(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hovered = slice(at: convert(sender.draggingLocation, from: nil))
        return hovered == nil ? [] : .copy // the centre hole cancels
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { hovered != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let index = hovered, labels.indices.contains(index) else { return false }
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.isEmpty {
            // File promises must be called in now, while the drop is being performed.
            let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
            guard !receivers.isEmpty else { return false }
            hovered = nil
            onPromiseDrop?(index, receivers)
            return true
        }
        hovered = nil
        onDrop?(index, urls)
        return true
    }
}
