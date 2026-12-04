import AppKit
import CodexModelBarCore

/// The advisor popovers' live loading bar: slanted stripes that march while a request runs and light up
/// as far as its progress, above a caption naming the real stage and the elapsed time.
final class AdvisorLoadingBarView: NSView {
    private enum Palette {
        static let card = NSColor(srgbRed: 0.012, green: 0.016, blue: 0.145, alpha: 1)
        static let outline = NSColor(srgbRed: 0.31, green: 0.76, blue: 0.89, alpha: 0.9)
        static let unlitStripe = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.33, alpha: 1)
        static let firstLitStripe = NSColor(srgbRed: 0.11, green: 0.24, blue: 0.50, alpha: 1)
        static let leadingStripe = NSColor(srgbRed: 0.45, green: 0.86, blue: 0.97, alpha: 1)
        static let caption = NSColor(srgbRed: 0.38, green: 0.80, blue: 0.93, alpha: 1)
    }

    private(set) var progress: AdvisorProgress
    var isAnimating: Bool { timer != nil }

    private let startedAt: TimeInterval
    private var lastFrameAt: TimeInterval
    /// Trails `progress.fraction` so stage jumps glide instead of snapping.
    private var shownFraction: Double
    private var timer: Timer?

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(expectedSeconds: TimeInterval) {
        let now = Self.now()
        startedAt = now
        lastFrameAt = now
        progress = AdvisorProgress(expectedSeconds: expectedSeconds, startedAt: now)
        shownFraction = progress.fraction
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { timer?.invalidate() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 56) }
    override var mouseDownCanMoveWindow: Bool { true }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityLabel() -> String? { "Loading" }
    override func accessibilityValue() -> Any? { progress.statusText(at: Self.now()) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopAnimating() } else { startAnimating() }
    }

    func apply(_ event: AdvisorProgressEvent) {
        progress.apply(event, at: Self.now())
        needsDisplay = true
    }

    func finish() {
        progress.complete()
        needsDisplay = true
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private func startAnimating() {
        guard timer == nil else { return }
        let frames = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            self.step()
        }
        RunLoop.main.add(frames, forMode: .common) // keeps moving during menus and window drags
        timer = frames
    }

    private func step() {
        let now = Self.now()
        progress.advance(to: now)
        shownFraction += (progress.fraction - shownFraction) * min(1, (now - lastFrameAt) * 14)
        lastFrameAt = now
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.card.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()

        let track = NSRect(x: 12, y: 10, width: max(0, bounds.width - 24), height: 18)
        let outline = NSBezierPath(roundedRect: track.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
        Palette.outline.setStroke()
        outline.stroke()

        let elapsed = Self.now() - startedAt
        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        drawStripes(in: track.insetBy(dx: 4, dy: 4), march: moves ? elapsed * 16 : 0)
        drawCaption(top: track.maxY + 7, litDots: moves ? 1 + Int(elapsed * 5) % 6 : 6)
    }

    private func drawStripes(in area: NSRect, march: Double) {
        guard area.width > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: area, xRadius: area.height / 2, yRadius: area.height / 2).addClip()

        let thickness: CGFloat = 3.5
        let period: CGFloat = 7
        let slant = area.height
        let litEdge = area.minX + area.width * CGFloat(shownFraction)
        var x = area.minX - slant - period + CGFloat(march).truncatingRemainder(dividingBy: period)
        while x < area.maxX {
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: x, y: area.maxY))
            stripe.line(to: NSPoint(x: x + thickness, y: area.maxY))
            stripe.line(to: NSPoint(x: x + thickness + slant, y: area.minY))
            stripe.line(to: NSPoint(x: x + slant, y: area.minY))
            stripe.close()

            let center = x + (thickness + slant) / 2
            if center <= litEdge {
                let nearness = max(0, (center - area.minX) / max(1, litEdge - area.minX))
                let color = Palette.firstLitStripe.blended(withFraction: nearness, of: Palette.leadingStripe)
                (color ?? Palette.leadingStripe).setFill()
            } else {
                Palette.unlitStripe.setFill()
            }
            stripe.fill()
            x += period
        }
    }

    private func drawCaption(top: CGFloat, litDots: Int) {
        let heading: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: Palette.caption,
            .kern: 1.2,
        ]
        let caption: NSMutableAttributedString
        if progress.stage == .complete {
            caption = NSMutableAttributedString(string: "DONE", attributes: heading)
        } else {
            var hidden = heading
            hidden[.foregroundColor] = NSColor.clear
            caption = NSMutableAttributedString(string: "LOADING" + String(repeating: ".", count: litDots), attributes: heading)
            // Unlit dots are still laid out, so the caption does not shift while they animate.
            caption.append(NSAttributedString(string: String(repeating: ".", count: 6 - litDots), attributes: hidden))
            caption.append(NSAttributedString(string: "   " + progress.statusText(at: Self.now()), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: Palette.caption.withAlphaComponent(0.85),
            ]))
        }
        caption.draw(at: NSPoint(x: max(12, (bounds.width - caption.size().width) / 2), y: top))
    }
}
