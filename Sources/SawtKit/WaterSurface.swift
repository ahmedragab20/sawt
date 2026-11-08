import AppKit
import QuartzCore

/// What the status pill draws its water on. Blobs are around the view's centre.
@MainActor
protocol WaterSurface: NSView {
    /// A message, shown inside the water.
    var label: NSTextField { get }
    /// Text needs softer water behind it than the bare water does.
    var holdsText: Bool { get set }
    func render(_ blobs: [WaterModel.Blob])
}

/// A message's padding inside the water, both sides together.
private let textPadding: CGFloat = 48
private let smallestPuddle: CGFloat = 70
/// What the panel keeps around the widest puddle, both sides together.
let puddleClearance: CGFloat = 40

extension WaterSurface {
    /// Half the width of a puddle that shows all of `label`, up to `room`.
    func puddleHalfWidth(within room: CGFloat) -> CGFloat {
        let width = label.intrinsicContentSize.width.rounded(.up) + textPadding
        return max(min(width, room) / 2, smallestPuddle)
    }

    /// Centres the label. Its width answers to the panel and not to the water,
    /// which is still moving, so a message never cuts off as it settles.
    fileprivate func centerLabel() {
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        // Long text truncates. Left to push, it would stretch the whole window.
        label.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -(puddleClearance + textPadding)),
        ])
    }
}

/// The private layers inside `NSGlassEffectView`, found by name. That view can't
/// do what these do: even its clear style greys and frosts what's behind it, and
/// it rewrites its own settings as drops change size. The window server does the
/// work, so none of this needs Screen Recording permission and the app never sees
/// the pixels.
enum PrivateLayers {
    static func layer(_ name: String) -> CALayer? {
        (NSClassFromString(name) as? CALayer.Type)?.init()
    }

    /// Nil unless this system's filter takes everything in `inputs`.
    static func filter(_ type: String, taking inputs: some Sequence<String>) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        let listInputs = NSSelectorFromString("inputKeys")
        guard let filters: AnyObject = NSClassFromString("CAFilter"),
              filters.responds(to: make),
              let filter = filters.perform(make, with: type)?.takeUnretainedValue() as? NSObject,
              filter.responds(to: listInputs),
              let known = filter.perform(listInputs)?.takeUnretainedValue() as? [String],
              inputs.allSatisfy(known.contains)
        else { return nil }
        return filter
    }
}

/// Water on a window: what's behind it, bent inside the outline of `drops`.
/// Nil on a system without the layers.
struct WaterLayers {
    /// How near two drops come before they melt together.
    private static let melt = 18.0
    private static let shapeName = "water"

    /// `NSGlassEffectView`'s own filter settings, without the grey and the frost
    /// and with a lens that reaches deep into a drop. Anything left out changes
    /// nothing on screen, measured against the full set on macOS 27.
    private static let clearWater: [String: Double] = [
        "inputInnerRefractionAmount": -40,
        "inputInnerRefractionHeight": 24,
        "inputRefractionOpacity": 0,
        "inputBlurOpacity0": 1,
        "inputBlurOpacity1": 1,
        "inputShadowOpacity": 0,
        "inputKeyFillHighlightAmount": 0.9,
        "inputKeyFillHighlightHeight": 1,
        "inputKeyFillHighlightAngle": .pi / 2,
        "inputKeyFillHighlightSpread": 1.309,
        "inputKeyFillHighlightEffectOffset": -1,
        "inputKeyFillHighlightColorBias": -0.25,
    ]

    let backdrop: CALayer
    let shape: CALayer
    let drops: [CALayer]

    /// `filterType` and `edgeType` are here so a test can ask for what a system lacks.
    @MainActor
    init?(dropCount: Int, blur: Double, filterType: String = "glassBackground", edgeType: String = "CASDFOutputEffect") {
        let drops = (0..<dropCount).compactMap { _ in PrivateLayers.layer("CASDFElementLayer") }
        let inputs = Array(Self.clearWater.keys) + ["inputSourceSublayerName", "inputBlurRadius"]
        guard let backdrop = PrivateLayers.layer("CABackdropLayer"),
              let shape = PrivateLayers.layer("CASDFLayer"),
              let edge = (NSClassFromString(edgeType) as? NSObject.Type)?.init(),
              // Setting a key it lacks raises, which Swift can't catch.
              edge.responds(to: NSSelectorFromString("setMaximum:")),
              edge.responds(to: NSSelectorFromString("setMinimum:")),
              drops.count == dropCount,
              let filter = PrivateLayers.filter(filterType, taking: inputs)
        else { return nil }
        self.backdrop = backdrop
        self.shape = shape
        self.drops = drops

        filter.setValue(Self.shapeName, forKey: "inputSourceSublayerName")
        filter.setValue(blur, forKey: "inputBlurRadius")
        for (key, value) in Self.clearWater {
            filter.setValue(value, forKey: key)
        }
        edge.setValue(2.0, forKey: "maximum")
        edge.setValue(-10000.0, forKey: "minimum")
        shape.name = Self.shapeName
        shape.setValue(edge, forKey: "effect")
        shape.setValue(Self.melt, forKey: "smoothness")
        for drop in drops {
            drop.setValue("bounds", forKey: "mode")
            drop.setValue("union", forKey: "operation")
            drop.cornerCurve = .continuous
            shape.addSublayer(drop)
        }

        // Without this it would only see this window, not what's behind it.
        backdrop.setValue(true, forKey: "windowServerAware")
        // Apple's half resolution would blur what shows through.
        backdrop.setValue(1.0, forKey: "scale")
        backdrop.filters = [filter]
        backdrop.addSublayer(shape)
    }
}

/// Water that bends what's behind it, other apps' windows included, the way a
/// drop on a window does. A system without the layers gets `nil` from `init`,
/// and frost instead.
final class GlassSurface: NSView, WaterSurface {
    /// Below this a blob is hidden inside the bead, not a speck beside it.
    private static let smallestBlob = 3.5
    private static let clearBlur = 0.5
    /// Blurs what's behind a message, so that text there doesn't fight it.
    private static let textBlur = 3.0
    /// How often the window server reports the brightness behind the water, in
    /// seconds. It goes no faster, and its first report comes before a message's
    /// text shows.
    private static let brightnessInterval = 0.25
    /// Text turns dark above the first and light below the second. In between it
    /// stays as it is, so that it can't flicker over a mid-toned screen.
    private static let brightScreen = 0.5
    private static let darkScreen = 0.42

    let label = NSTextField(labelWithString: "")
    private let water: WaterLayers
    var backdrop: CALayer { water.backdrop }
    var drops: [CALayer] { water.drops }
    private(set) var textIsDark = false

    var holdsText = false {
        didSet {
            backdrop.setValue(holdsText ? Self.textBlur : Self.clearBlur, forKeyPath: Self.blurPath)
        }
    }

    private static let blurPath = "filters.glassBackground.inputBlurRadius"

    /// `filterType` and `edgeType` are here so a test can ask for what a system lacks.
    init?(filterType: String = "glassBackground", edgeType: String = "CASDFOutputEffect") {
        guard let water = WaterLayers(
            dropCount: WaterModel.blobCount,
            blur: Self.clearBlur,
            filterType: filterType,
            edgeType: edgeType
        ) else { return nil }
        self.water = water
        super.init(frame: .zero)

        backdrop.setValue(true, forKey: "tracksLuma")
        backdrop.setValue(Self.brightnessInterval, forKey: "lumaUpdateRate")
        backdrop.delegate = self

        let host = NSView()
        host.wantsLayer = true
        host.layer?.addSublayer(backdrop)
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        centerLabel()
        paintLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func render(_ blobs: [WaterModel.Blob]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.frame = bounds
        water.shape.frame = bounds
        // Text sits in the main drop, and the rest of the window may look nothing like it.
        backdrop.setValue(NSValue(rect: frame(of: blobs[WaterModel.mainIndex])), forKey: "lumaSubrect")
        for (drop, blob) in zip(drops, blobs) {
            drop.isHidden = min(blob.halfWidth, blob.halfHeight) < Self.smallestBlob
            guard !drop.isHidden else { continue }
            drop.frame = frame(of: blob)
            drop.cornerRadius = min(blob.halfWidth, blob.halfHeight)
        }
        CATransaction.commit()
    }

    private func frame(of blob: WaterModel.Blob) -> NSRect {
        NSRect(
            x: bounds.midX + blob.x - blob.halfWidth,
            y: bounds.midY + blob.y - blob.halfHeight,
            width: blob.halfWidth * 2,
            height: blob.halfHeight * 2
        )
    }

    /// Clear water has no background of its own to put text on, so the text
    /// takes the colour that reads over the screen behind it. All the app learns
    /// about that screen is this one number, from 0 to 1.
    func screenBehind(brightness: Double) {
        if brightness > Self.brightScreen, !textIsDark {
            textIsDark = true
            paintLabel()
        } else if brightness < Self.darkScreen, textIsDark {
            textIsDark = false
            paintLabel()
        }
    }

    /// The haze holds the text up where the screen behind it is busy.
    private func paintLabel() {
        label.textColor = textIsDark ? .black : .white
        let haze = NSShadow()
        haze.shadowColor = (textIsDark ? NSColor.white : .black).withAlphaComponent(0.9)
        haze.shadowBlurRadius = 3
        label.shadow = haze
    }
}

extension GlassSurface: CALayerDelegate {
    /// Private, and its thread isn't documented.
    @objc(backdropLayer:didChangeLuma:)
    nonisolated func backdropLayer(_ layer: CALayer, didChangeLuma luma: Double) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.screenBehind(brightness: luma) }
        }
    }
}

/// Frosted water for systems without glass: blurry, but it can't bend anything.
final class FrostSurface: NSVisualEffectView, WaterSurface {
    let label = NSTextField(labelWithString: "")
    var holdsText = false

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        centerLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func render(_ blobs: [WaterModel.Blob]) {
        maskImage = WaterMask.image(of: blobs, size: bounds.size)
    }
}
