import AppKit
import SwiftUI
import Testing
@testable import Steno
@testable import StenoKit

/// Draws views and pictures at a chosen number of pixels per point. Everything is laid out in
/// points and drawn once, at the final size, so nothing in a picture has been enlarged.
@MainActor
enum PictureCanvas {
    /// A window that never goes on screen and tells its views they are on a sharper display than
    /// this Mac has.
    private final class SharpWindow: NSWindow {
        var scale: CGFloat = 2
        override var backingScaleFactor: CGFloat { scale }
    }

    static func bitmap(_ size: CGSize, scale: CGFloat) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
        rep.size = size
        return rep
    }

    static func draw(on rep: NSBitmapImageRep, _ body: (CGContext) -> Void) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let context = NSGraphicsContext.current?.cgContext { body(context) }
    }

    static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// From the top of `rect` down.
    static func gradient(_ context: CGContext, _ colors: [UInt32], in rect: CGRect) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colors.map { color($0) } as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// A SwiftUI view, drawn as the app's own windows draw it.
    static func picture(of view: some View, controller: DictationController? = nil, size: CGSize, dark: Bool, scale: CGFloat,
                        prepare: (@MainActor () -> Void)? = nil, finish: (@MainActor (NSView, CGContext) -> Void)? = nil) async throws -> NSBitmapImageRep {
        AppFontRegistry.registerIfNeeded()
        var content = AnyView(view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.drawsWindowChromeInline, true)
            .environment(\.rendersPopoversInline, true)
            .environment(\.controlActiveState, .active)
            .environment(\._accessibilityReduceMotion, true)
            .environment(\._colorSchemeContrast, .standard)
            .environment(\._accessibilityReduceTransparency, false)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.systemTextSize, SystemTextSize(read: { SystemTextSize.baselineBodyPointSize }))
            .environment(\.locale, Locale(identifier: "en_US"))
            .frame(width: size.width, height: size.height))
        if let controller { content = AnyView(content.environmentObject(controller)) }
        return try await picture(of: NSHostingView(rootView: content), size: size, dark: dark, scale: scale, prepare: prepare, finish: finish)
    }

    /// `finish` draws on the picture afterwards, in points from the bottom left corner.
    static func picture(of view: NSView, size: CGSize, dark: Bool, scale: CGFloat,
                        prepare: (@MainActor () -> Void)? = nil, finish: (@MainActor (NSView, CGContext) -> Void)? = nil) async throws -> NSBitmapImageRep {
        let window = SharpWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.scale = scale
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        prepare?()
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        view.layoutSubtreeIfNeeded()
        if let layer = view.layer { redrawPillOutlines(in: layer, scale: scale) }
        let rep = bitmap(size, scale: scale)
        view.cacheDisplay(in: view.bounds, to: rep)
        if let finish { draw(on: rep) { finish(view, $0) } }
        return rep
    }

    /// Off screen, macOS adds a short line at each end of an outline whose continuous corners take
    /// up its whole height. In a window it doesn't. This fills the same ring in as a path instead.
    private static func redrawPillOutlines(in layer: CALayer, scale: CGFloat) {
        layer.sublayers?.forEach { redrawPillOutlines(in: $0, scale: scale) }
        let width = layer.borderWidth, radius = layer.cornerRadius, bounds = layer.bounds
        // A continuous corner reaches 1.53 times its radius along each side.
        guard width > 0, layer.cornerCurve == .continuous, 2 * 1.53 * radius > min(bounds.width, bounds.height) else { return }
        let ring = CGMutablePath()
        ring.addPath(Path(roundedRect: bounds, cornerRadius: radius, style: .continuous).cgPath)
        ring.addPath(Path(roundedRect: bounds.insetBy(dx: width, dy: width), cornerRadius: max(0, radius - width), style: .continuous).cgPath)
        let outline = CAShapeLayer()
        outline.frame = bounds
        outline.bounds = bounds
        outline.contentsScale = scale
        outline.path = ring
        outline.fillRule = .evenOdd
        outline.fillColor = layer.borderColor
        layer.borderWidth = 0
        layer.addSublayer(outline)
    }

    /// A layer-backed view of the overlay, on nothing, so it can be put over anything.
    static func overlay(_ view: NSView, size: CGSize, scale: CGFloat) async throws -> NSBitmapImageRep {
        let window = SharpWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.scale = scale
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.contentView = view
        defer { window.contentView = nil; window.close() }
        sharpen(view, scale)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        let rep = bitmap(size, scale: scale)
        let layer = try #require(view.layer)
        draw(on: rep) { context in
            if layer.contentsAreFlipped() {
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
            }
            layer.render(in: context)
        }
        return rep
    }

    /// Asks every view and layer to draw itself again for the new scale.
    private static func sharpen(_ view: NSView, _ scale: CGFloat) {
        func sharpen(_ layer: CALayer) {
            if layer.contentsScale != scale { layer.contentsScale = scale }
            layer.setNeedsDisplay()
            for child in layer.sublayers ?? [] { sharpen(child) }
        }
        view.viewDidChangeBackingProperties()
        view.needsDisplay = true
        for child in view.subviews { self.sharpen(child, scale) }
        if view.superview == nil || view.window?.contentView === view, let layer = view.layer { sharpen(layer) }
    }

    /// Puts pictures together. `body` works in points from the top left corner.
    static func compose(_ size: CGSize, scale: CGFloat, _ body: (Page) -> Void) -> NSBitmapImageRep {
        let rep = bitmap(size, scale: scale)
        draw(on: rep) { body(Page(context: $0, size: size)) }
        return rep
    }

    /// The picture as a PNG. The app's gradients are dithered, which a PNG can't make small, so a
    /// color channel may first move by one level in 255 to match the pixel beside or above it.
    static func png(_ picture: NSBitmapImageRep) -> Data? {
        guard let pixels = picture.bitmapData else { return nil }
        let row = picture.bytesPerRow, width = picture.pixelsWide, height = picture.pixelsHigh
        let drawn = UnsafeMutablePointer<UInt8>.allocate(capacity: row * height)
        defer { drawn.deallocate() }
        drawn.update(from: pixels, count: row * height)
        // Written for speed: this runs unoptimized over nine million pixels.
        var y = 0
        while y < height {
            var here = y * row
            let end = here + width * 4
            var isFirst = true
            while here < end {
                var other = isFirst ? here - row : here - 4
                var tries = isFirst ? 1 : 2
                while tries > 0, other >= 0 {
                    let red = Int(drawn[here]) &- Int(pixels[other]), green = Int(drawn[here &+ 1]) &- Int(pixels[other &+ 1])
                    let blue = Int(drawn[here &+ 2]) &- Int(pixels[other &+ 2])
                    if red < 2, red > -2, green < 2, green > -2, blue < 2, blue > -2, drawn[here &+ 3] == pixels[other &+ 3] {
                        pixels[here] = pixels[other]
                        pixels[here &+ 1] = pixels[other &+ 1]
                        pixels[here &+ 2] = pixels[other &+ 2]
                        break
                    }
                    other = here &- row
                    tries &-= 1
                }
                isFirst = false
                here &+= 4
            }
            y += 1
        }
        return picture.representation(using: .png, properties: [:])
    }

    /// One picture being put together.
    @MainActor struct Page {
        let context: CGContext
        let size: CGSize

        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
        }

        func place(_ picture: NSBitmapImageRep, at origin: CGPoint) {
            guard let image = picture.cgImage else { return }
            // Drawn pixel for pixel: the picture and the page have the same scale.
            context.interpolationQuality = .none
            context.draw(image, in: flipped(CGRect(origin: origin, size: picture.size)))
        }

        /// A shadow under a rounded shape, without the shape.
        func shadow(_ rect: CGRect, radius: CGFloat, blur: CGFloat, down: CGFloat, opacity: CGFloat) {
            let shape = CGPath(roundedRect: flipped(rect), cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            let outside = CGMutablePath()
            outside.addRect(CGRect(origin: .zero, size: size))
            outside.addPath(shape)
            context.addPath(outside)
            context.clip(using: .evenOdd)
            // A bitmap's context measures a shadow in points.
            context.setShadow(offset: CGSize(width: 0, height: -down), blur: blur, color: CGColor(gray: 0, alpha: opacity))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(shape)
            context.fillPath()
            context.restoreGState()
        }

        /// A window with rounded corners and the thin edge macOS draws around one.
        func window(_ picture: NSBitmapImageRep, at origin: CGPoint, dark: Bool, lifted: Bool = true, radius: CGFloat = 18) {
            let rect = CGRect(origin: origin, size: picture.size)
            if lifted {
                shadow(rect, radius: radius, blur: 60, down: 22, opacity: dark ? 0.6 : 0.26)
                shadow(rect, radius: radius, blur: 10, down: 3, opacity: dark ? 0.4 : 0.12)
            }
            context.saveGState()
            context.addPath(CGPath(roundedRect: flipped(rect), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            place(picture, at: origin)
            context.restoreGState()
            context.setStrokeColor(dark ? CGColor(gray: 1, alpha: 0.2) : CGColor(gray: 0, alpha: 0.16))
            context.setLineWidth(1)
            context.addPath(CGPath(roundedRect: flipped(rect).insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5, cornerHeight: radius - 0.5, transform: nil))
            context.strokePath()
        }

        /// Quiet hills, drawn here, for pictures that show a desktop.
        func desktop(dark: Bool, radius: CGFloat = 0) {
            let all = CGRect(origin: .zero, size: size)
            if radius > 0 {
                context.addPath(CGPath(roundedRect: all, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.clip()
            }
            // Flat colors: a gradient this large would double the size of the file.
            context.setFillColor(color(dark ? 0x12211F : 0xDCEBEC))
            context.fill(all)
            let hills: [(height: CGFloat, swing: CGFloat, turn: CGFloat, light: UInt32, dark: UInt32)] = [
                (0.70, 0.050, 0.4, 0xCCE1DD, 0x162A27),
                (0.55, 0.060, 2.1, 0xB6D4CB, 0x19332E),
                (0.40, 0.060, 3.6, 0x9DC5B7, 0x1B3D35),
                (0.26, 0.050, 5.0, 0x82B4A2, 0x1C473B),
                (0.13, 0.040, 0.9, 0x68A18C, 0x1D5141),
            ]
            for hill in hills {
                let top = CGMutablePath()
                top.move(to: .zero)
                for step in 0...240 {
                    let u = CGFloat(step) / 240
                    let wide: CGFloat = sin(u * 4.4 + hill.turn), narrow: CGFloat = sin(u * 9.1 + hill.turn * 1.7)
                    let y: CGFloat = hill.height + hill.swing * (wide + 0.35 * narrow)
                    top.addLine(to: CGPoint(x: u * size.width, y: y * size.height))
                }
                top.addLine(to: CGPoint(x: size.width, y: 0))
                top.closeSubpath()
                context.setFillColor(color(dark ? hill.dark : hill.light))
                context.addPath(top)
                context.fillPath()
            }
        }
    }
}
