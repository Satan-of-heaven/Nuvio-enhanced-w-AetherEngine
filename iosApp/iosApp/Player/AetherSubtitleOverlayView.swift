import AVFoundation
import AetherEngine
import CoreGraphics
import UIKit

/// Visual style applied to text/rich-text subtitles rendered by `AetherSubtitleOverlayView`.
struct AetherSubtitleStyle: Equatable {
    var textColor: UIColor = .white
    var backgroundColor: UIColor = .clear
    var outlineColor: UIColor = .black
    var outlineSize: CGFloat = 2.0
    var bold: Bool = false
    /// Raw mpv-scaled font size (18...96, roughly 3x sp from Compose).
    var fontSize: CGFloat = 54.0
    /// Vertical position 0...150 (100 = bottom edge, lower = higher up).
    var subPos: Int = 92
    var stripSdh: Bool = false
    /// When true, Compose's `StyledSubtitleOverlay` draws text cues while this view renders bitmap (`CGImage`) cues.
    var styledOverlay: Bool = false

    static func parseColor(_ hex: String, fallback: UIColor) -> UIColor {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return fallback }
        let digits = String(trimmed.dropFirst())
        guard let value = UInt32(digits, radix: 16) else { return fallback }
        if digits.count == 8 {
            // #AARRGGBB from PlayerEngine.ios.kt `toMpvColorString()`
            let a = CGFloat((value >> 24) & 0xFF) / 255.0
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: a)
        } else if digits.count == 6 {
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: 1.0)
        }
        return fallback
    }
}

/// Renders AetherEngine `SubtitleCue` text, rich-text, and bitmap (`CGImage`) cues
/// over `AetherPlayerView`. AetherEngine intentionally ships no built-in subtitle UI.
@MainActor
final class AetherSubtitleOverlayView: UIView {

    private var style = AetherSubtitleStyle()
    private var activeCues: [SubtitleCue] = []
    private var videoSize: CGSize = .zero
    private var videoGravity: AVLayerVideoGravity = .resizeAspect

    private var bitmapViews: [UIImageView] = []
    private let topContainer = SubtitleTextBoxView()
    private let middleContainer = SubtitleTextBoxView()
    private let bottomContainer = SubtitleTextBoxView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true

        for container in [topContainer, middleContainer, bottomContainer] {
            container.isHidden = true
            addSubview(container)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCues()
    }

    func applyStyle(_ newStyle: AetherSubtitleStyle) {
        guard newStyle != style else { return }
        style = newStyle
        renderActiveCues()
    }

    /// Updates visible cues for `currentTime` (source PTS) adjusted by `delaySeconds`.
    /// Returns the combined active text string (for forwarding to Compose's `StyledSubtitleOverlay` when enabled).
    @discardableResult
    func update(
        cues: [SubtitleCue],
        currentTime: Double,
        delaySeconds: Double,
        videoSize: CGSize,
        videoGravity: AVLayerVideoGravity
    ) -> String {
        self.videoSize = videoSize
        self.videoGravity = videoGravity

        let lookupTime = currentTime - delaySeconds
        let matching = cues.filter { cue in
            guard cue.startTime.isFinite, cue.endTime.isFinite else { return false }
            if cue.endTime <= cue.startTime {
                return lookupTime >= cue.startTime && lookupTime <= cue.startTime + 6.0
            }
            return lookupTime >= cue.startTime && lookupTime < cue.endTime
        }

        let changed = matching != activeCues
        activeCues = matching
        if changed {
            renderActiveCues()
        } else if !matching.isEmpty {
            layoutCues()
        }

        return combinedPlainText(from: matching)
    }

    func clear() {
        guard !activeCues.isEmpty else { return }
        activeCues = []
        renderActiveCues()
    }

    // MARK: - Rendering

    private func renderActiveCues() {
        var bitmapCues: [SubtitleImage] = []
        var topStrings: [NSAttributedString] = []
        var middleStrings: [NSAttributedString] = []
        var bottomStrings: [NSAttributedString] = []

        for cue in activeCues {
            switch cue.body {
            case .image(let subtitleImage):
                bitmapCues.append(subtitleImage)

            case .text(let rawText):
                guard !style.styledOverlay else { continue }
                let cleaned = sanitizeText(rawText)
                guard !cleaned.isEmpty else { continue }
                let attr = makeAttributedString(text: cleaned)
                append(attr, placement: cue.placement, top: &topStrings, middle: &middleStrings, bottom: &bottomStrings)

            case .richText(let runs):
                guard !style.styledOverlay else { continue }
                let attr = makeAttributedString(runs: runs)
                guard attr.length > 0 else { continue }
                append(attr, placement: cue.placement, top: &topStrings, middle: &middleStrings, bottom: &bottomStrings)
            }
        }

        syncBitmapViews(with: bitmapCues)

        applyText(topStrings, to: topContainer)
        applyText(middleStrings, to: middleContainer)
        applyText(bottomStrings, to: bottomContainer)

        layoutCues()
    }

    private func syncBitmapViews(with images: [SubtitleImage]) {
        while bitmapViews.count < images.count {
            let imageView = UIImageView()
            imageView.backgroundColor = .clear
            imageView.contentMode = .scaleToFill
            imageView.isUserInteractionEnabled = false
            insertSubview(imageView, belowSubview: topContainer)
            bitmapViews.append(imageView)
        }
        for (index, imageView) in bitmapViews.enumerated() {
            if index < images.count {
                imageView.image = UIImage(cgImage: images[index].cgImage)
                imageView.isHidden = false
            } else {
                imageView.image = nil
                imageView.isHidden = true
            }
        }
    }

    private func applyText(_ parts: [NSAttributedString], to container: SubtitleTextBoxView) {
        guard !parts.isEmpty else {
            container.isHidden = true
            container.label.attributedText = nil
            return
        }
        let joined = NSMutableAttributedString()
        for (idx, part) in parts.enumerated() {
            if idx > 0 {
                joined.append(NSAttributedString(string: "\n"))
            }
            joined.append(part)
        }
        container.label.attributedText = joined
        container.backgroundColor = style.backgroundColor
        container.layer.cornerRadius = style.backgroundColor.cgColor.alpha > 0.01 ? 6.0 : 0.0
        container.isHidden = false
    }

    private func layoutCues() {
        guard bounds.width > 1, bounds.height > 1 else { return }

        let videoRect = presentedVideoRect()
        let bitmapImages: [SubtitleImage] = activeCues.compactMap { cue in
            if case .image(let img) = cue.body { return img }
            return nil
        }

        for (index, subtitleImage) in bitmapImages.enumerated() where index < bitmapViews.count {
            let frame = bitmapFrame(for: subtitleImage, in: videoRect)
            bitmapViews[index].frame = frame
        }

        let horizontalInset = max(16.0, bounds.width * 0.06)
        let maxTextWidth = max(40.0, bounds.width - horizontalInset * 2.0)

        let bottomRatio = max(0.04, min(0.45, CGFloat(100 - style.subPos) / 100.0 + 0.05))
        let bottomInset = max(18.0, bounds.height * bottomRatio)
        let topInset = max(18.0, bounds.height * 0.06)

        layoutTextBox(bottomContainer, maxWidth: maxTextWidth) { size in
            CGRect(
                x: (bounds.width - size.width) * 0.5,
                y: max(topInset, bounds.height - bottomInset - size.height),
                width: size.width,
                height: size.height
            )
        }
        layoutTextBox(topContainer, maxWidth: maxTextWidth) { size in
            CGRect(
                x: (bounds.width - size.width) * 0.5,
                y: topInset,
                width: size.width,
                height: size.height
            )
        }
        layoutTextBox(middleContainer, maxWidth: maxTextWidth) { size in
            CGRect(
                x: (bounds.width - size.width) * 0.5,
                y: (bounds.height - size.height) * 0.5,
                width: size.width,
                height: size.height
            )
        }
    }

    private func layoutTextBox(
        _ container: SubtitleTextBoxView,
        maxWidth: CGFloat,
        frameForSize: (CGSize) -> CGRect
    ) {
        guard !container.isHidden else { return }
        let padX: CGFloat = style.backgroundColor.cgColor.alpha > 0.01 ? 12.0 : 4.0
        let padY: CGFloat = style.backgroundColor.cgColor.alpha > 0.01 ? 6.0 : 2.0
        container.contentInsets = UIEdgeInsets(top: padY, left: padX, bottom: padY, right: padX)
        let innerMaxWidth = max(20.0, maxWidth - padX * 2.0)
        let labelSize = container.label.sizeThatFits(CGSize(width: innerMaxWidth, height: bounds.height * 0.45))
        let boxSize = CGSize(
            width: min(maxWidth, ceil(labelSize.width) + padX * 2.0),
            height: min(bounds.height * 0.45, ceil(labelSize.height) + padY * 2.0)
        )
        container.frame = frameForSize(boxSize)
    }

    // MARK: - Geometry

    private func presentedVideoRect() -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        if videoGravity == .resize {
            return bounds
        }
        let scaleX = bounds.width / videoSize.width
        let scaleY = bounds.height / videoSize.height
        let scale = videoGravity == .resizeAspectFill ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let width = videoSize.width * scale
        let height = videoSize.height * scale
        return CGRect(
            x: bounds.midX - width * 0.5,
            y: bounds.midY - height * 0.5,
            width: width,
            height: height
        )
    }

    private func bitmapFrame(for image: SubtitleImage, in videoRect: CGRect) -> CGRect {
        let canvasRect: CGRect
        if image.canvasSize.width > 0, image.canvasSize.height > 0,
           videoSize.width > 0, videoSize.height > 0 {
            // Map PGS/DVB/DVD canvas onto the coded video frame (width-aligned, center-anchored),
            // then project onto the displayed video rect.
            let codedCanvasHeight = videoSize.width * (image.canvasSize.height / image.canvasSize.width)
            let scaleY = videoRect.height / videoSize.height
            let displayCanvasHeight = codedCanvasHeight * scaleY
            canvasRect = CGRect(
                x: videoRect.minX,
                y: videoRect.midY - displayCanvasHeight * 0.5,
                width: videoRect.width,
                height: displayCanvasHeight
            )
        } else {
            canvasRect = videoRect
        }

        let norm = image.position
        return CGRect(
            x: canvasRect.minX + norm.origin.x * canvasRect.width,
            y: canvasRect.minY + norm.origin.y * canvasRect.height,
            width: max(1.0, norm.size.width * canvasRect.width),
            height: max(1.0, norm.size.height * canvasRect.height)
        )
    }

    // MARK: - Text formatting

    private func append(
        _ attributed: NSAttributedString,
        placement: SubtitleTextPlacement?,
        top: inout [NSAttributedString],
        middle: inout [NSAttributedString],
        bottom: inout [NSAttributedString]
    ) {
        switch placement?.alignment {
        case 7, 8, 9:
            top.append(attributed)
        case 4, 5, 6:
            middle.append(attributed)
        default:
            bottom.append(attributed)
        }
    }

    private func resolvedPointSize() -> CGFloat {
        let base = max(14.0, min(46.0, style.fontSize / 2.6))
        let viewportHeight = max(bounds.height, 320.0)
        let scale = max(0.85, min(1.35, viewportHeight / 430.0))
        return round(base * scale)
    }

    private func makeFont(bold: Bool, italic: Bool, size: CGFloat) -> UIFont {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .semibold)
        if !traits.isEmpty, let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }

    private func baseTextAttributes(
        color: UIColor,
        bold: Bool,
        italic: Bool,
        underlined: Bool,
        struckThrough: Bool
    ) -> [NSAttributedString.Key: Any] {
        let pointSize = resolvedPointSize()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 2.0

        var attrs: [NSAttributedString.Key: Any] = [
            .font: makeFont(bold: bold, italic: italic, size: pointSize),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]

        if style.outlineSize > 0.01 {
            // Negative strokeWidth draws both fill and outline stroke in CoreText/UIKit.
            attrs[.strokeColor] = style.outlineColor
            attrs[.strokeWidth] = -max(1.5, min(8.0, style.outlineSize * 2.2))
        }

        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
        shadow.shadowOffset = CGSize(width: 0, height: 1.5)
        shadow.shadowBlurRadius = 3.0
        attrs[.shadow] = shadow

        if underlined {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if struckThrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private func makeAttributedString(text: String) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: baseTextAttributes(
                color: style.textColor,
                bold: style.bold,
                italic: false,
                underlined: false,
                struckThrough: false
            )
        )
    }

    private func makeAttributedString(runs: [SubtitleTextRun]) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for run in runs {
            let text = style.stripSdh ? stripSdhMarkers(run.text) : run.text
            guard !text.isEmpty else { continue }
            let color: UIColor
            if let c = run.color {
                color = UIColor(
                    red: CGFloat(c.r) / 255.0,
                    green: CGFloat(c.g) / 255.0,
                    blue: CGFloat(c.b) / 255.0,
                    alpha: style.textColor.cgColor.alpha
                )
            } else {
                color = style.textColor
            }
            let attrs = baseTextAttributes(
                color: color,
                bold: style.bold || run.isBold,
                italic: run.isItalic,
                underlined: run.isUnderlined,
                struckThrough: run.isStruckThrough
            )
            output.append(NSAttributedString(string: text, attributes: attrs))
        }
        return output
    }

    private func combinedPlainText(from cues: [SubtitleCue]) -> String {
        var lines: [String] = []
        for cue in cues {
            switch cue.body {
            case .text(let raw):
                let cleaned = sanitizeText(raw)
                if !cleaned.isEmpty {
                    lines.append(alignmentPrefix(for: cue.placement) + cleaned)
                }
            case .richText(let runs):
                var buffer = ""
                for run in runs {
                    let piece = style.stripSdh ? stripSdhMarkers(run.text) : run.text
                    guard !piece.isEmpty else { continue }
                    if run.isItalic { buffer += "{\\i1}" }
                    if run.isBold { buffer += "{\\b1}" }
                    buffer += piece
                    if run.isBold { buffer += "{\\b0}" }
                    if run.isItalic { buffer += "{\\i0}" }
                }
                let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(alignmentPrefix(for: cue.placement) + trimmed)
                }
            case .image:
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    private func alignmentPrefix(for placement: SubtitleTextPlacement?) -> String {
        guard let alignment = placement?.alignment, (1...9).contains(alignment), alignment != 2 else {
            return ""
        }
        return "{\\an\(alignment)}"
    }

    private func sanitizeText(_ text: String) -> String {
        let candidate = style.stripSdh ? stripSdhMarkers(text) : text
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripSdhMarkers(_ text: String) -> String {
        // Remove bracketed/parenthesized SDH cues like [music playing] or (door creaks).
        var result = text
        let patterns = ["\\[[^\\]]*\\]", "\\([^\\)]*\\)"]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        return result
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
private final class SubtitleTextBoxView: UIView {
    let label = UILabel()
    var contentInsets: UIEdgeInsets = .zero {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.backgroundColor = .clear
        label.isUserInteractionEnabled = false
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.inset(by: contentInsets)
    }
}
