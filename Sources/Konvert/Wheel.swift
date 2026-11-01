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
    /// How many of the first slices are pinned to the inner ring (Settings → Wheel, T17t).
    var pinned = 0
}

/// Borderless panels can't become key by default. Click mode needs the keys (arrows, Return, digits, Esc); the panel
/// is non-activating, so it takes them without activating Konvert and Finder stays the app in front.
final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Shows the wheel. Drag mode (the ⇧ gesture): centred on the cursor, hidden when the drag ends. Click mode (a Finder
/// service, a drop on the menu-bar icon): stays up until a slice is picked by click or key, or Esc / a click in the
/// hole or anywhere outside the wheel closes it.
@MainActor
final class WheelController {
    private lazy var view: WheelView = {
        let view = WheelView(frame: .zero)
        view.glass = true
        view.autoresizingMask = [.width, .height]
        return view
    }()
    /// The frosted glass behind the tiles, masked to their shape (`WheelView.glassMask`): no plate around them.
    private lazy var blur: NSVisualEffectView = {
        let blur = NSVisualEffectView(frame: .zero)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active // the panel never becomes the active app's window
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.autoresizingMask = [.width, .height]
        return blur
    }()
    private lazy var panel: NSPanel = {
        let panel = WheelPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let content = NSView(frame: .zero)
        content.addSubview(blur)
        content.addSubview(view)
        panel.contentView = content
        return panel
    }()
    private var releaseTimer: Timer?
    /// The tools wheel for this drag, offered when ⌥ is pressed after the format wheel appeared.
    private var upgrade: (() -> WheelContent?)?
    /// Bumped whenever the slices change, so a late probe answer can't grey out another wheel's slices.
    private var generation = 0
    private var probeTask: Task<Void, Never>?
    /// Click mode: the files a pick converts, nil in drag mode.
    private var pickingFiles: [URL]?
    /// Click mode: a click anywhere but the wheel closes it.
    private var clickMonitors: [Any] = []
    /// A drop on a slice that hadn't armed yet (released within the dwell): nothing happens, so say why.
    var onIgnoredDrop: (() -> Void)? {
        get { view.onIgnoredDrop }
        set { view.onIgnoredDrop = newValue }
    }

    /// - Parameter upgrade: switches to the tools wheel once ⌥ goes down during the drag. One way only:
    ///   letting go of the keys before the drop must not swap the slices under the cursor.
    func show(_ content: WheelContent, at point: NSPoint, upgrade: (() -> WheelContent?)? = nil) {
        if isPicking { hide() } // a gesture drag takes over from an open click wheel
        configure(content)
        self.upgrade = upgrade
        place(centeredAt: point)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        fadeIn()
        watchForRelease()
    }

    /// Click mode, for files that are already chosen (a Finder service, a drop on the menu-bar icon): the wheel is
    /// picked by mouse move + click or by the keyboard (`WheelPicker`), and a pick converts `files`.
    func showForPicking(_ content: WheelContent, files: [URL], at point: NSPoint) {
        hide()
        pickingFiles = files
        configure(content, interaction: .click(files))
        place(centeredAt: point, inside: \.visibleFrame)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        fadeIn()
        watchForOutsideClicks()
        // Esc as a hot key as well, for when the panel couldn't take the keys.
        EscapeKey.shared.register(for: .wheel)
        Log.drag.notice("click wheel for \(files.count) file(s), key: \(self.panel.isKeyWindow, privacy: .public)")
    }

    /// The click wheel is up.
    var isPicking: Bool { pickingFiles != nil }

    func hide() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        upgrade = nil
        probeTask?.cancel()
        generation += 1
        if pickingFiles != nil {
            pickingFiles = nil
            for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
            clickMonitors = []
            EscapeKey.shared.unregister(for: .wheel)
        }
        panel.orderOut(nil)
    }

    private func fadeIn() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    /// The view is the drawn wheel plus a margin that still counts as a hit. Near a screen edge the drawn wheel is
    /// kept on screen (the margin may hang over the edge); click mode also keeps it below the menu bar and above
    /// the Dock, so a wheel opened from the menu-bar icon hangs just below it.
    private func place(centeredAt point: NSPoint, inside area: KeyPath<NSScreen, NSRect> = \.frame) {
        let side = view.layout.diameter
        let radius = view.layout.outerRadius
        var center = point
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main {
            let frame = screen[keyPath: area]
            center.x = min(max(center.x, frame.minX + radius), frame.maxX - radius)
            center.y = min(max(center.y, frame.minY + radius), frame.maxY - radius)
        }
        panel.setFrame(NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), display: true)
    }

    private func configure(_ content: WheelContent, interaction: WheelInteraction = .drag) {
        generation += 1
        let token = generation
        let oldSide = view.layout.diameter
        view.configure(labels: content.labels, caption: content.caption, clickMode: interaction.isClick, pinned: content.pinned)
        blur.maskImage = view.glassMask()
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
        if case .click(let files) = interaction {
            view.onPick = { [weak self] index in
                Log.drag.notice("picked \(content.labels[index], privacy: .public)")
                self?.hide()
                content.onDrop(index, files)
            }
            view.onCancel = { [weak self] in
                Log.drag.notice("click wheel closed")
                self?.hide()
            }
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

    /// Click mode: a click outside the wheel's panel, in another app (global monitor, no permission needed for mouse
    /// events) or in one of Konvert's own windows such as the menu (local monitor), closes the wheel.
    private func watchForOutsideClicks() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.outsideClick()
        }) {
            clickMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            if let self, event.window !== self.panel { self.outsideClick() }
            return event
        }) {
            clickMonitors.append(monitor)
        }
    }

    private func outsideClick() {
        guard isPicking else { return }
        Log.drag.notice("click outside the wheel: closed")
        hide()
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

/// How the wheel is driven: by the ⇧-drag gesture (a drop on a dwell-armed slice) or, for files that are already
/// chosen (a Finder service, a drop on the menu-bar icon), by click and keyboard.
enum WheelInteraction {
    case drag
    case click([URL])

    var isClick: Bool {
        if case .click = self { return true }
        return false
    }
}

/// One or two rings of slices (formats or tools) around a cancel hole; geometry from `WheelLayout`. The whole view
/// is the drop target, so a drop a little outside the drawn wheel still counts. A slice only becomes the drop target
/// once the cursor rested on it for a moment (`SliceArming`); greyed-out slices never do.
/// Click mode (`WheelPicker`): the slice under the mouse is selected at once and a click picks it; arrows/Tab move
/// the selection, Return picks it, 1–9 and 0 pick directly (the digits are drawn on the slices), Esc closes.
final class WheelView: NSView {
    private(set) var layout = WheelLayout(sliceCount: 0)

    var onDrop: ((Int, [URL]) -> Void)?
    var onPromiseDrop: ((Int, [NSFilePromiseReceiver]) -> Void)?
    var onIgnoredDrop: (() -> Void)?
    /// Click mode: a slice was picked / the wheel should close.
    var onPick: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    private var labels: [String] = []
    private var caption = ""
    /// Greyed-out slices and why.
    private var unavailable: [Int: String] = [:]
    private var arming = SliceArming()
    private(set) var clickMode = false
    private var picker = WheelPicker(sliceCount: 0)
    /// The slice under the cursor, armed or not (for the centre text).
    private var hovered: Int?
    private var armTimer: Timer?
    /// Click mode: mouse moves over the whole view.
    private var mouseArea: NSTrackingArea?

    /// Where a drop or Return goes now, drawn in the accent colour.
    private var highlighted: Int? { clickMode ? picker.selected : arming.armed }
    /// Drag mode: the slice waiting out its dwell, drawn lighter.
    private var waiting: Int? { clickMode ? nil : arming.pending }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    required init?(coder: NSCoder) { fatalError("WheelView is code-only") }

    /// - Parameter pinned: the first slices pinned to the inner ring in Settings → Wheel (`WheelLayout`).
    func configure(labels: [String], caption: String, clickMode: Bool = false, pinned: Int = 0) {
        self.labels = Array(labels.prefix(WheelLayout.maxSlices))
        self.caption = caption
        self.clickMode = clickMode
        layout = WheelLayout(sliceCount: self.labels.count, pinned: min(pinned, self.labels.count))
        unavailable = [:]
        arming.reset()
        picker = WheelPicker(sliceCount: self.labels.count)
        hovered = nil
        armTimer?.invalidate()
        needsDisplay = true
    }

    func setUnavailable(_ unavailable: [Int: String]) {
        self.unavailable = unavailable
        picker.setUnavailable(Set(unavailable.keys))
        if clickMode {
            needsDisplay = true
        } else {
            updateHover(hovered) // disarms a slice that just got greyed out
        }
    }

    /// For `UISnapshot`, click mode: the mouse on `slice` (nil: it hasn't moved), then `keys` typed.
    func simulateClickMode(hovering slice: Int?, keys: [WheelPicker.Key] = []) {
        if let slice {
            hovered = slice
            picker.hover(slice)
        }
        for key in keys { _ = picker.press(key) }
        needsDisplay = true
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

    /// A drop may land a little outside the drawn wheel; a click there means "not the wheel" and closes it.
    private func slice(at point: CGPoint) -> Int? {
        layout.slice(at: CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY),
                     margin: clickMode ? 0 : WheelLayout.hitMargin)
    }

    private func updateHover(_ slice: Int?) {
        hovered = slice
        let changed = arming.update(hovering: slice, enabled: slice.map { unavailable[$0] == nil } ?? true, at: now)
        if changed, arming.armed != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            WheelSound.tick()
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

    /// Space between two tiles, between the rings and around the centre.
    private static let gap: CGFloat = 6
    /// A tile's corner radius; less where the tile is too narrow for it (the inner corners on a ring of many slices).
    private static let corner: CGFloat = 16

    /// A frosted blur sits behind the tiles (`WheelController`, shaped by `glassMask`): the tiles only tint it. Without
    /// one (Settings' preview, the welcome demo, snapshots) they bring their own dark, see-through fill.
    var glass = false

    private func disc(_ center: CGPoint, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// Every slice's tile by index, and the centre's disc, around `center`. No plate: only the tiles are drawn.
    private func shapes(around center: CGPoint) -> (tiles: [NSBezierPath], centre: NSBezierPath) {
        let gap = Self.gap
        var tiles: [NSBezierPath] = []
        for (number, ring) in layout.rings.enumerated() where !ring.slices.isEmpty {
            // Half a gap in from the hole, the middle between two rings, and the outer edge.
            let inner = (number == 0 ? ring.innerRadius : (layout.rings[number - 1].outerRadius + ring.innerRadius) / 2) + gap / 2
            let outer = (number == layout.rings.count - 1 ? ring.outerRadius
                : (ring.outerRadius + layout.rings[number + 1].innerRadius) / 2) - gap / 2
            for index in ring.slices {
                let mid = layout.midAngle(of: index)
                tiles.append(tile(around: center, inner: inner, outer: outer, from: mid - ring.step / 2,
                                  to: mid + ring.step / 2, whole: ring.slices.count == 1))
            }
        }
        return (tiles, disc(center, layout.holeRadius - gap / 2))
    }

    /// The tiles and the centre as one shape, opaque on clear, the size of the view: the blur's mask.
    func glassMask() -> NSImage? {
        let side = layout.diameter
        guard side > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side * 2), pixelsHigh: Int(side * 2),
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = NSSize(width: side, height: side)
        let (tiles, centre) = shapes(around: CGPoint(x: side / 2, y: side / 2))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.black.setFill()
        tiles.forEach { $0.fill() }
        centre.fill()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !labels.isEmpty else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let (tiles, centre) = shapes(around: center)
        let all = NSBezierPath()
        tiles.forEach { all.append($0) }
        all.append(centre)

        // A soft shadow, outside the tiles only, so it never darkens the see-through glass.
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        outside.append(all)
        outside.windingRule = .evenOdd
        outside.addClip()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.set()
        NSColor.black.setFill()
        all.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Frosted glass lit from above, one light for the whole wheel: a milky veil, lighter at the top, and a rim that
        // catches the light at the top and fades out below.
        let lit = NSRect(x: center.x - layout.outerRadius, y: center.y - layout.outerRadius,
                         width: layout.outerRadius * 2, height: layout.outerRadius * 2)
        let frost = NSGradient(starting: NSColor.white.withAlphaComponent(glass ? 0.07 : 0.05),
                               ending: NSColor.white.withAlphaComponent(glass ? 0.22 : 0.14))
        let rim = NSGradient(starting: NSColor.white.withAlphaComponent(0.06), ending: NSColor.white.withAlphaComponent(0.5))
        func shade(_ path: NSBezierPath, _ gradient: NSGradient?) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            gradient?.draw(in: lit, angle: 90)
            NSGraphicsContext.restoreGraphicsState()
        }
        func paint(_ path: NSBezierPath, tint: NSColor?) {
            if !glass {
                // No blur behind (Settings' preview, snapshots): a dark see-through body of its own.
                NSColor(calibratedWhite: 0.1, alpha: 0.72).setFill()
                path.fill()
            }
            if let tint {
                tint.setFill()
                path.fill()
            }
            shade(path, frost)
            shade(NSBezierPath(cgPath: path.cgPath.copy(strokingWithWidth: 1.2, lineCap: .round, lineJoin: .round,
                                                        miterLimit: 1)), rim)
        }
        for (number, ring) in layout.rings.enumerated() where !ring.slices.isEmpty {
            let step = ring.step
            let first = layout.labelCenter(of: ring.slices.lowerBound)
            let labelRadius = hypot(first.x, first.y)
            // Chord of one slice at the label radius: wider labels ("Strip metadata") wrap onto two lines.
            let labelWidth = min(ring.slices.count > 1 ? 2 * labelRadius * sin(step / 2) - 10 : .infinity,
                                 ring.outerRadius - ring.innerRadius)
            let fontSize: CGFloat = layout.rings.count == 1 ? (labels.count > 9 ? 13 : 15)
                : number == 0 ? 14 : (ring.slices.count > 10 ? 12 : 13)
            for index in ring.slices {
                let mid = layout.midAngle(of: index)
                let isUnavailable = unavailable[index] != nil
                // The slice a drop or Return goes to is frosted glass in the accent colour; the frost stays on top.
                paint(tiles[index], tint: index == highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.8)
                      : isUnavailable ? NSColor.black.withAlphaComponent(0.32)
                      : index == waiting ? NSColor.white.withAlphaComponent(0.12)
                      : nil)

                let offset = layout.labelCenter(of: index)
                drawLabel(labels[index], at: CGPoint(x: center.x + offset.x, y: center.y + offset.y),
                          size: fontSize, weight: .semibold,
                          alpha: isUnavailable ? 0.3 : index == highlighted ? 1 : 0.92, maxWidth: labelWidth)
                if clickMode, let digit = WheelPicker.digitLabel(of: index) {
                    // The key that picks this slice, near the slice's inner edge; closer to it on two rings, where the
                    // rings are thinner and two-line labels (T17q's PDF tools: "Split pages") would run into it.
                    let radius = ring.innerRadius + (layout.rings.count > 1 ? 6 : 11)
                    drawLabel(digit, at: CGPoint(x: center.x + cos(mid) * radius, y: center.y + sin(mid) * radius),
                              size: 10, weight: .bold,
                              alpha: isUnavailable ? 0.15 : index == highlighted ? 0.85 : 0.45)
                }
            }
        }

        // The centre (cancel) as a round tile of its own, a little darker.
        paint(centre, tint: NSColor.black.withAlphaComponent(0.16))
        let hole = layout.holeRadius - Self.gap / 2
        drawLabel(centerText, at: center, size: 11, weight: .medium, alpha: 0.8, maxWidth: hole * 2 - 8)
        if clickMode { drawHint(below: center.y - layout.outerRadius) }
    }

    /// Click mode: how to pick, in a pill just below the wheel (inside the view's hit margin).
    private func drawHint(below top: CGFloat) {
        let text = labels.count > 1 ? "Click a slice or type its number · Esc closes" : "Click or press Return · Esc closes"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.8),
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let pill = NSRect(x: bounds.midX - size.width / 2 - 10, y: top - 10 - size.height - 6,
                          width: size.width + 20, height: size.height + 6)
        NSColor(calibratedWhite: 0.1, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        string.draw(at: CGPoint(x: pill.minX + 10, y: pill.minY + 3))
    }

    /// Why a hovered slice is greyed out, else where a drop goes now, else the caption.
    private var centerText: String {
        if let hovered, labels.indices.contains(hovered), let reason = unavailable[hovered] {
            return "\(labels[hovered]): \(reason)"
        }
        if let armed = highlighted, labels.indices.contains(armed) { return "→ \(labels[armed])" }
        return caption
    }

    /// One slice as a rounded tile: the ring between `inner` and `outer` from `start` to `end` (radians,
    /// counter-clockwise), its straight sides half a gap in from the slice's edges (parallel, so two neighbours are a
    /// gap apart all the way out) and each corner rounded by a circle touching both sides. `whole`: the ring's only
    /// slice, a plain ring.
    private func tile(around center: CGPoint, inner: CGFloat, outer: CGFloat, from start: CGFloat, to end: CGFloat,
                      whole: Bool) -> NSBezierPath {
        if whole {
            let path = disc(center, outer)
            path.append(disc(center, inner).reversed)
            return path
        }
        let degrees = { (radians: CGFloat) in radians * 180 / .pi }
        let side = Self.gap / 2
        let sine = sin((end - start) / 2)
        // The largest corners that fit: the two on one arc must not overlap, nor the two on one side.
        let room = (outer - inner) / 2 - 0.5
        let outerCorner = max(0, min(Self.corner, room, 0.98 * (sine * outer - side) / (1 + sine)))
        let innerCorner = max(0, min(Self.corner, room, sine < 1 ? 0.98 * (sine * inner - side) / (1 - sine) : room))
        // Corner circles' centres (radius, angle), each `side + corner` from its straight side.
        let outerRadius = outer - outerCorner, innerRadius = inner + innerCorner
        let outerTurn = asin(min((side + outerCorner) / outerRadius, 1))
        let innerTurn = asin(min((side + innerCorner) / innerRadius, 1))
        func point(_ radius: CGFloat, _ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        // Where a corner circle touches the straight side: its centre's distance along the side, `side` across.
        func onSide(_ radius: CGFloat, turn: CGFloat, edge: CGFloat, inward: CGFloat) -> CGPoint {
            let along = radius * cos(turn)
            return CGPoint(x: center.x + along * cos(edge) - inward * side * sin(edge),
                           y: center.y + along * sin(edge) + inward * side * cos(edge))
        }
        let path = NSBezierPath()
        path.move(to: onSide(innerRadius, turn: innerTurn, edge: start, inward: 1))
        path.line(to: onSide(outerRadius, turn: outerTurn, edge: start, inward: 1))
        path.appendArc(withCenter: point(outerRadius, start + outerTurn), radius: outerCorner,
                       startAngle: degrees(start - .pi / 2), endAngle: degrees(start + outerTurn), clockwise: false)
        path.appendArc(withCenter: center, radius: outer,
                       startAngle: degrees(start + outerTurn), endAngle: degrees(end - outerTurn), clockwise: false)
        path.appendArc(withCenter: point(outerRadius, end - outerTurn), radius: outerCorner,
                       startAngle: degrees(end - outerTurn), endAngle: degrees(end + .pi / 2), clockwise: false)
        path.line(to: onSide(innerRadius, turn: innerTurn, edge: end, inward: -1))
        path.appendArc(withCenter: point(innerRadius, end - innerTurn), radius: innerCorner,
                       startAngle: degrees(end + .pi / 2), endAngle: degrees(end - innerTurn + .pi), clockwise: false)
        path.appendArc(withCenter: center, radius: inner,
                       startAngle: degrees(end - innerTurn), endAngle: degrees(start + innerTurn), clockwise: true)
        path.appendArc(withCenter: point(innerRadius, start + innerTurn), radius: innerCorner,
                       startAngle: degrees(start + innerTurn + .pi), endAngle: degrees(start + 3 * .pi / 2), clockwise: false)
        path.close()
        return path
    }

    /// Centred at `point`; wider than `maxWidth` breaks at the space nearest the middle. A half that is still too wide
    /// breaks once more (T17v: "Scans → / searchable / PDF"); labels that fit on two lines are unchanged.
    private func drawLabel(_ text: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat,
                           maxWidth: CGFloat = .infinity) {
        // A faint shadow keeps white text readable over a bright desktop seen through the glass.
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = .zero
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            .shadow: shadow,
        ]
        func tooWide(_ line: String) -> Bool { NSAttributedString(string: line, attributes: attributes).size().width > maxWidth }
        func halves(_ line: String) -> [String]? {
            guard let space = line.indices.filter({ line[$0] == " " })
                .min(by: { abs(line.distance(from: line.startIndex, to: $0) - line.count / 2)
                           < abs(line.distance(from: line.startIndex, to: $1) - line.count / 2) }) else { return nil }
            return [String(line[..<space]), String(line[line.index(after: space)...])]
        }
        var lines = [text]
        if tooWide(text), let split = halves(text) {
            lines = split
            if let index = lines.firstIndex(where: tooWide), let again = halves(lines[index]) {
                lines.replaceSubrange(index...index, with: again)
            }
        }
        let strings = lines.map { NSAttributedString(string: $0, attributes: attributes) }
        let lineHeight = strings[0].size().height
        var y = point.y + CGFloat(strings.count) * lineHeight / 2 - lineHeight
        for string in strings {
            string.draw(at: CGPoint(x: point.x - string.size().width / 2, y: y))
            y -= lineHeight
        }
    }

    // MARK: click mode

    override var acceptsFirstResponder: Bool { clickMode }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseArea { removeTrackingArea(mouseArea) }
        // Konvert isn't the active app while the click wheel is up, hence `.activeAlways`.
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        mouseArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard clickMode else { return super.mouseMoved(with: event) }
        mouseOver(slice(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        guard clickMode else { return super.mouseExited(with: event) }
        mouseOver(nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard clickMode else { return super.mouseDown(with: event) }
        let slice = slice(at: convert(event.locationInWindow, from: nil))
        hovered = slice
        let outcome = picker.click(slice)
        if outcome == .none { NSSound.beep() } // a greyed-out slice
        perform(outcome)
    }

    override func keyDown(with event: NSEvent) {
        guard clickMode else { return super.keyDown(with: event) }
        guard let key = WheelPicker.Key(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                        shift: event.modifierFlags.contains(.shift))
        else { return NSSound.beep() }
        let before = picker.selected
        let outcome = picker.press(key)
        if outcome == .none, key != .next, key != .previous { NSSound.beep() } // no such slice, greyed out, nothing selected
        if outcome == .none { tickIfMoved(from: before) }
        perform(outcome)
    }

    private func mouseOver(_ slice: Int?) {
        let before = picker.selected
        hovered = slice
        picker.hover(slice)
        tickIfMoved(from: before)
        needsDisplay = true
    }

    /// Click mode: a soft tick each time the selection moves to another slice (mouse or keys).
    private func tickIfMoved(from before: Int?) {
        if let now = picker.selected, now != before { WheelSound.tick() }
    }

    private func perform(_ outcome: WheelPicker.Outcome) {
        needsDisplay = true
        switch outcome {
        case .pick(let index): onPick?(index)
        case .cancel: onCancel?()
        case .none: break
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

/// The soft tick when a slice lights up (armed in a drag, selected in click mode), modelled on the hover tick Jonas
/// recorded (WhatsApp audio, 2026-11-01): a 2–4 ms bright click, mostly 7–10 kHz with partials at 2.4–6.7 kHz, -20 dB
/// within 8 ms, over a soft 234 Hz "tock" about 25 dB down that fades out over ~50 ms. Made here (noise from a fixed
/// seed, so it's the same tick every launch), not a system sound: those ring for half a second. Off in Settings →
/// General.
@MainActor
enum WheelSound {
    private static let sound: NSSound? = {
        let sound = NSSound(data: tone())
        sound?.volume = 0.45
        return sound
    }()

    static func tick() {
        guard Prefs.wheelSound, let sound else { return }
        sound.stop()
        sound.play()
    }

    /// 16-bit mono WAV, 75 ms.
    static func tone(rate: Int = 48_000, seconds: Double = 0.075) -> Data {
        let count = Int(Double(rate) * seconds)
        let sr = Double(rate)
        // White noise from a fixed seed, high-passed at 2.5 kHz, then three low-passes at 7 kHz: the click's hiss.
        var seed: UInt32 = 0x9E37_79B9
        var hiss = [Double](repeating: 0, count: count)
        let hp = 1 / (1 + 2 * .pi * 2500 / sr)
        var high = 0.0, previous = 0.0
        for i in 0..<count {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Double(seed) / Double(UInt32.max) * 2 - 1
            high = hp * (high + noise - previous)
            previous = noise
            hiss[i] = high
        }
        let lp = exp(-2 * .pi * 7000 / sr)
        for _ in 0..<3 {
            var state = 0.0
            for i in 0..<count {
                state = (1 - lp) * hiss[i] + lp * state
                hiss[i] = state
            }
        }
        let hissPeak = hiss.prefix(Int(0.003 * sr)).map(abs).max() ?? 1
        func partials(_ list: [(Double, Double, Double)], _ t: Double) -> Double {
            list.reduce(0) { $0 + $1.1 * sin(2 * .pi * $1.0 * t + $1.2) }
        }
        let ring: [(Double, Double, Double)] = [(2370, 0.45, 0.3), (3014, 0.2, 2.4), (4550, 0.3, 1.1), (5580, 0.35, 2.0),
                                                (6680, 0.25, 0.7), (7600, 0.4, 0.2), (8300, 0.75, 1.3), (8700, 0.75, 1.7)]
        let tail: [(Double, Double, Double)] = [(2370, 0.4, 1.2), (3014, 0.3, 0.5), (4550, 0.5, 0.4), (5431, 0.5, 1.9),
                                                (8500, 0.5, 2.8)]
        var wave = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sr
            let click = (0.45 * hiss[i] / hissPeak + 0.4 * partials(ring, t)) * (1 - exp(-t / 0.0002)) * exp(-t / 0.0016)
            let shimmer = 0.08 * partials(tail, t) * (1 - exp(-t / 0.002)) * exp(-t / 0.008)
            let body = 0.03 * (1 - exp(-t / 0.0015))
                * (sin(2 * .pi * 234 * t) * exp(-t / 0.03) + 0.3 * sin(2 * .pi * 460 * t) * exp(-t / 0.015))
            wave[i] = click + shimmer + body
        }
        let peak = wave.map(abs).max() ?? 1
        var samples = Data(capacity: count * 2)
        for value in wave {
            var sample = Int16(0.6 * value / peak * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &sample) { samples.append(contentsOf: $0) }
        }
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var wav = Data("RIFF".utf8) + le(UInt32(36 + samples.count)) + Data("WAVEfmt ".utf8)
        wav += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(UInt32(rate)) + le(UInt32(rate * 2)) + le(UInt16(2)) + le(UInt16(16))
        wav += Data("data".utf8) + le(UInt32(samples.count)) + samples
        return wav
    }
}
