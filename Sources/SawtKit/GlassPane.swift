import AppKit
import QuartzCore

/// How the Models window stays readable with the desktop showing through. Each
/// pixel's veil is only as thick as that pixel needs, so a desktop keeps its colour
/// and a white page behind a dark window turns dark, not grey.
public enum GlassVeil {
    /// Opacity of secondary and tertiary text.
    public static let softText = 0.8
    public static let faintText = 0.72
    /// How much of the veil lies over the pool, which has its own rim to show.
    static let poolThickness = 0.9

    private static let thinnest = 0.42
    private static let range = 0.46
    private static let brightnessWeights = [0.2126, 0.7152, 0.0722]

    /// Opacity of the veil over a pixel of `brightness`, from 0 to 1.
    static func opacity(brightness: Double, isDark: Bool, thickness: Double = 1) -> Double {
        (thinnest + range * (isDark ? brightness : 1 - brightness)) * thickness
    }

    /// `opacity` for a filter to work out on every pixel: rows of red, green, blue
    /// and alpha, each taking red, green, blue, alpha and a constant.
    static func matrix(isDark: Bool, thickness: Double = 1) -> [Float] {
        let ink: Float = isDark ? 0 : 1
        let overBlack = opacity(brightness: 0, isDark: isDark, thickness: thickness)
        let overWhite = opacity(brightness: 1, isDark: isDark, thickness: thickness)
        let alpha = brightnessWeights.map { Float((overWhite - overBlack) * $0) }
        return [
            0, 0, 0, 0, ink,
            0, 0, 0, 0, ink,
            0, 0, 0, 0, ink,
            alpha[0], alpha[1], alpha[2], 0, Float(overBlack),
        ]
    }
}

/// One sheet of glass behind a whole window: the desktop blurred, with its colour
/// kept, under a veil. `pool` is a place on it where water sits, and the desktop
/// comes through sharper. Nil on a system without the layers.
///
/// The veils are backdrops too, so they see the glass below them and thicken over
/// its bright pixels on the GPU. The window server's brightness reports can't do
/// this: on macOS 27 they stop soon after a still layer appears.
public final class GlassPane: NSView {
    public static let poolCornerRadius: CGFloat = 22

    private static let blur = 32.0
    // Only compensate for colour lost to the blur.
    private static let saturation = 1.08
    /// A blur this wide loses nothing at half resolution, and costs a quarter.
    private static let scale = 0.5
    private static let poolBlur = 8.0
    /// The sheet reaches under the water's rim, so no gap shows at its corners.
    private static let poolOverlap: CGFloat = 1
    private static let veilPath = "filters.colorMatrix.inputColorMatrix"

    /// Where the water sits, y down from the top of this view. Empty for none.
    public var pool = CGRect.zero {
        didSet {
            if pool != oldValue { needsLayout = true }
        }
    }

    let backdrop: CALayer
    let veil: CALayer
    let water: WaterLayers
    let waterVeil: CALayer
    private let sheet = CALayer()
    private let hole = CAShapeLayer()

    /// `blurType` is here so a test can ask for what a system lacks.
    public init?(blurType: String = "gaussianBlur") {
        guard let backdrop = PrivateLayers.layer("CABackdropLayer"),
              let blur = PrivateLayers.filter(blurType, taking: ["inputRadius", "inputNormalizeEdges"]),
              let colour = PrivateLayers.filter("colorSaturate", taking: ["inputAmount"]),
              let water = WaterLayers(dropCount: 1, blur: Self.poolBlur),
              let veil = Self.makeVeil(),
              let waterVeil = Self.makeVeil()
        else { return nil }
        self.backdrop = backdrop
        self.veil = veil
        self.water = water
        self.waterVeil = waterVeil
        super.init(frame: .zero)

        blur.setValue(Self.blur, forKey: "inputRadius")
        blur.setValue(true, forKey: "inputNormalizeEdges")
        colour.setValue(Self.saturation, forKey: "inputAmount")
        backdrop.setValue(true, forKey: "windowServerAware")
        backdrop.setValue(Self.scale, forKey: "scale")
        backdrop.filters = [blur, colour]

        hole.fillRule = .evenOdd
        sheet.mask = hole
        sheet.addSublayer(backdrop)
        sheet.addSublayer(veil)
        waterVeil.cornerRadius = Self.poolCornerRadius
        waterVeil.cornerCurve = .continuous
        waterVeil.masksToBounds = true

        wantsLayer = true
        layer?.addSublayer(sheet)
        layer?.addSublayer(water.backdrop)
        layer?.addSublayer(waterVeil)
        paintVeil()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    private static func makeVeil() -> CALayer? {
        guard let veil = PrivateLayers.layer("CABackdropLayer"),
              let filter = PrivateLayers.filter("colorMatrix", taking: ["inputColorMatrix"])
        else { return nil }
        veil.setValue(true, forKey: "windowServerAware")
        veil.setValue(scale, forKey: "scale")
        veil.filters = [filter]
        return veil
    }

    override public func layout() {
        super.layout()
        // In AppKit's coordinates, which run up from the bottom.
        let place = CGRect(x: pool.minX, y: bounds.height - pool.maxY, width: pool.width, height: pool.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheet.frame = bounds
        hole.frame = bounds
        backdrop.frame = bounds
        veil.frame = bounds

        let outline = CGMutablePath()
        outline.addRect(bounds)
        if !pool.isEmpty {
            let radius = Self.poolCornerRadius - Self.poolOverlap
            outline.addRoundedRect(
                in: place.insetBy(dx: Self.poolOverlap, dy: Self.poolOverlap),
                cornerWidth: radius,
                cornerHeight: radius
            )
        }
        hole.path = outline

        water.backdrop.frame = bounds
        water.shape.frame = bounds
        water.backdrop.isHidden = pool.isEmpty
        waterVeil.isHidden = pool.isEmpty
        water.drops[0].frame = place
        water.drops[0].cornerRadius = Self.poolCornerRadius
        waterVeil.frame = place
        CATransaction.commit()
    }

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintVeil()
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func paintVeil() {
        veil.setValue(veilMatrix(thickness: 1), forKeyPath: Self.veilPath)
        waterVeil.setValue(veilMatrix(thickness: GlassVeil.poolThickness), forKeyPath: Self.veilPath)
    }

    private func veilMatrix(thickness: Double) -> NSValue {
        var matrix = GlassVeil.matrix(isDark: isDark, thickness: thickness)
        return NSValue(bytes: &matrix, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
    }
}
