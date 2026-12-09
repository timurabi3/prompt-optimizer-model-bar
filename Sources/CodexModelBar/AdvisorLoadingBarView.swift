import AppKit
import CodexModelBarCore

/// The advisor popovers' progress bar: a slim capsule in the host app's accent color with softly
/// marching stripes, on a translucent track that lets the popover background show through, and a
/// caption with the request's real stage, live counts, percent and estimated time left.
final class AdvisorLoadingBarView: NSView {
    private enum Metrics {
        static let barHeight: CGFloat = 8
        static let captionGap: CGFloat = 6
        static let captionHeight: CGFloat = 14
        static let stripePeriod: CGFloat = 10
        static let stripeWidth: CGFloat = 4
        /// Points per second the stripes move while the request runs.
        static let marchSpeed: CGFloat = 14
        /// How fast the drawn fill catches up with the progress, per second.
        static let glideRate: Double = 12
    }

    let run: AdvisorRunProgress
    var theme: HostThemeProfile {
        didSet { needsDisplay = true }
    }

    var isAnimating: Bool { timer != nil }
    var fillColor: NSColor { HostThemePalette.accentColor(for: theme) }
    var trackColor: NSColor { HostThemePalette.hostBadgeFill(for: theme) }
    var trackRect: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.barHeight) }
    /// The right-hand caption: percent and estimated time left (`64% · ~5s left`).
    var detailCaption: String { run.progress.detailText(at: AdvisorRunProgress.now()) }

    private let createdAt = AdvisorRunProgress.now()
    private var lastFrameAt = AdvisorRunProgress.now()
    /// Trails the run's progress so a jump at a real event glides instead of snapping.
    private var shownFraction: Double
    private var timer: Timer?

    init(run: AdvisorRunProgress, theme: HostThemeProfile) {
        self.run = run
        self.theme = theme
        self.shownFraction = run.progress.fraction
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { timer?.invalidate() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Metrics.barHeight + Metrics.captionGap + Metrics.captionHeight)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityLabel() -> String? { "Request progress" }
    override func accessibilityValue() -> Any? { NSNumber(value: run.progress.percent) }
    override func accessibilityMinValue() -> Any? { NSNumber(value: 0) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: 100) }
    override func accessibilityValueDescription() -> String? {
        "\(run.progress.stageText), \(detailCaption)"
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopAnimating() } else { startAnimating() }
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private func startAnimating() {
        guard timer == nil else { return }
        lastFrameAt = AdvisorRunProgress.now()
        let frames = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            self.step()
        }
        RunLoop.main.add(frames, forMode: .common) // keeps moving during menus and window drags
        timer = frames
    }

    private func step() {
        let now = AdvisorRunProgress.now()
        run.advance()
        let target = run.progress.fraction
        shownFraction += (target - shownFraction) * min(1, (now - lastFrameAt) * Metrics.glideRate)
        if target - shownFraction < 0.001 { shownFraction = target }
        lastFrameAt = now
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = trackRect
        guard track.width > 0 else { return }
        let radius = track.height / 2
        trackColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let fill = NSRect(
            x: track.minX,
            y: track.minY,
            width: min(track.width, max(track.height, track.width * CGFloat(shownFraction))),
            height: track.height
        )
        let fillPath = NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        fillPath.fill()
        drawStripes(in: fill, clippedTo: fillPath)
        drawCaption(top: track.maxY + Metrics.captionGap)
    }

    private func drawStripes(in area: NSRect, clippedTo path: NSBezierPath) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        path.addClip()

        let moves = run.progress.stage != .done && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let march = moves ? CGFloat(AdvisorRunProgress.now() - createdAt) * Metrics.marchSpeed : 0
        let slant = area.height
        NSColor.white.withAlphaComponent(theme.mode == .dark ? 0.16 : 0.22).setFill()
        var x = area.minX - slant - Metrics.stripePeriod + march.truncatingRemainder(dividingBy: Metrics.stripePeriod)
        while x < area.maxX {
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: x, y: area.maxY))
            stripe.line(to: NSPoint(x: x + Metrics.stripeWidth, y: area.maxY))
            stripe.line(to: NSPoint(x: x + Metrics.stripeWidth + slant, y: area.minY))
            stripe.line(to: NSPoint(x: x + slant, y: area.minY))
            stripe.close()
            stripe.fill()
            x += Metrics.stripePeriod
        }
    }

    private func drawCaption(top: CGFloat) {
        let progress = run.progress
        let detail = NSAttributedString(string: detailCaption, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: HostThemePalette.tertiaryLabelColor(for: theme),
        ])
        let detailWidth = ceil(detail.size().width)
        detail.draw(at: NSPoint(x: bounds.maxX - detailWidth, y: top))

        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: progress.stageText, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: HostThemePalette.secondaryLabelColor(for: theme),
            .paragraphStyle: truncating,
        ]).draw(in: NSRect(x: 0, y: top, width: max(0, bounds.width - detailWidth - 12), height: Metrics.captionHeight))
    }
}
