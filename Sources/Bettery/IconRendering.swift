import AppKit
import SwiftUI

// MARK: - Icon asset

// Loaded once per PNG: cropped source, smiley-only mask, smiley-erased outline,
// plus pre-rasterized dark variants so a dark icon doesn't re-tint per frame.
struct IconAsset {
    let croppedCG: CGImage
    let smileyCG: CGImage?
    let outlineCG: CGImage?
    let darkCroppedCG: CGImage?
    let darkSmileyCG: CGImage?
    let darkOutlineCG: CGImage?
    let pxToPt: CGFloat
}

// MARK: - Static icon cache key

// Every input composedIcon reads. Reassigning button.image schedules an
// NSStatusItem replicant snapshot (software CALayer render + a full Auto Layout
// pass), so the 5-sec tick must not repaint an icon that has not changed.
// pct is bucketed to whole percent: the fill rect is ~10 pt wide, so a sub-1%
// change cannot move it by a whole pixel even at @2x.
struct IconKey: Equatable {
    let pct: Int
    let state: BatteryState
    let slot: FillSlot
    let enableFill: Bool
    let enableSmiley: Bool
    let darkOutline: Bool
    let darkSmiley: Bool
    let assetName: String
    let fillColor: Color
    let smileyColor: Color
}

// MARK: - Party cache key

// Captures the inputs each cached party frame depends on. slot subsumes the
// older useFrown flag; assetName/color are resolved for the active slot only
// (inactive slots' settings don't invalidate the running animation).
struct PartyCacheKey: Equatable {
    let pct: Int
    let enableFill: Bool
    let enableSmiley: Bool
    let darkIcon: Bool
    let darkOutline: Bool
    let darkSmiley: Bool
    let slot: FillSlot
    let smileyAssetName: String
    let smileyColor: Color
}

// MARK: - Party color LUT
// One NSColor per cycle frame, generated once at first access. Each entry is
// a 50/50 sRGB blend of OKLCh(L=0.72, max in-gamut C) — perceptually uniform —
// and HSB(s=v=1) — maximally vivid. Lands halfway between "no flash" and
// "vivid but flashy": perceived Δluma ~0.30 across the cycle.
// Runtime cost is one array lookup. 60 NSColor refs ≈ 1 KB.

enum PartyLUT {
    static let L: CGFloat = 0.72
    // 12 fps × 60 frames = 5-sec cycle, driven by a CAKeyframeAnimation in
    // the render server — our process does no per-frame work.
    static let fps: Double = 12
    static let frames = 60

    static let colors: [NSColor] = {
        var out: [NSColor] = []
        out.reserveCapacity(frames)
        for f in 0..<frames {
            let h = CGFloat(f) / CGFloat(frames)
            // OKLCh leg: binary-search max C in sRGB gamut at L.
            var lo: CGFloat = 0, hi: CGFloat = 0.4
            for _ in 0..<22 {
                let mid = (lo + hi) / 2
                if linearRGBInGamut(L: L, C: mid, h: h) { lo = mid }
                else { hi = mid }
            }
            let (or, og, ob) = oklchToLinearRGB(L: L, C: lo * 0.98, h: h)
            let osR = linearToSRGB(or), osG = linearToSRGB(og), osB = linearToSRGB(ob)
            // HSB leg: s=v=1 simplifies HSV→RGB to lerps between primaries.
            let (hR, hG, hB) = hsbToSRGB(h: h)
            out.append(NSColor(srgbRed: (osR + hR) / 2,
                               green:   (osG + hG) / 2,
                               blue:    (osB + hB) / 2,
                               alpha:   1))
        }
        return out
    }()

    static func color(frame: Int) -> NSColor { colors[frame % frames] }

    static func hsbToSRGB(h: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let scaled = h * 6
        let i = Int(scaled.rounded(.down)) % 6
        let f = scaled - floor(scaled)
        switch i {
        case 0: return (1, f, 0)
        case 1: return (1 - f, 1, 0)
        case 2: return (0, 1, f)
        case 3: return (0, 1 - f, 1)
        case 4: return (f, 0, 1)
        default: return (1, 0, 1 - f)
        }
    }

    // OKLab → linear sRGB (Björn Ottosson, https://bottosson.github.io/posts/oklab/).
    static func oklchToLinearRGB(L: CGFloat, C: CGFloat, h: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let hr = h * 2 * .pi
        let a = C * cos(hr)
        let b = C * sin(hr)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let lc = l_ * l_ * l_, mc = m_ * m_ * m_, sc = s_ * s_ * s_
        return (
             4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc,
            -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc,
            -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
        )
    }

    static func linearRGBInGamut(L: CGFloat, C: CGFloat, h: CGFloat) -> Bool {
        let (r, g, b) = oklchToLinearRGB(L: L, C: C, h: h)
        return r >= 0 && r <= 1 && g >= 0 && g <= 1 && b >= 0 && b <= 1
    }

    static func linearToSRGB(_ c: CGFloat) -> CGFloat {
        let v = max(0, min(1, c))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
}

// MARK: - Icon rendering (extension on AppDelegate)

extension AppDelegate {

    enum BlinkFrame { case fullFill, empty }

    // MARK: Asset loading

    func iconAsset(named name: String) -> IconAsset? {
        if let cached = iconAssetCache[name] { return cached }
        guard let asset = loadIconAsset(named: name) else { return nil }
        iconAssetCache[name] = asset
        return asset
    }

    func loadIconAsset(named name: String) -> IconAsset? {
        autoreleasepool {
            guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
                  let original = NSImage(contentsOf: url),
                  let originalCG = original.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let croppedCG = trimTransparentEdges(originalCG) else { return nil }
            let pxToPt = original.size.width / CGFloat(originalCG.width)
            let smileyCG = extractSmileyImage(croppedCG)
            // outlineCG = cropped with smiley pixels punched out (destinationOut),
            // used when Smiley is off so dots don't bleed through at 75% alpha.
            let outlineCG: CGImage? = smileyCG.flatMap { smiley in
                let w = croppedCG.width, h = croppedCG.height
                let cs = CGColorSpaceCreateDeviceRGB()
                guard let ctx = CGContext(data: nil, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return nil }
                ctx.draw(croppedCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setBlendMode(.destinationOut)
                ctx.draw(smiley, in: CGRect(x: 0, y: 0, width: w, height: h))
                return ctx.makeImage()
            }
            return IconAsset(
                croppedCG: croppedCG,
                smileyCG: smileyCG,
                outlineCG: outlineCG,
                darkCroppedCG: Self.tintBlack(croppedCG),
                darkSmileyCG:  smileyCG.flatMap { Self.tintBlack($0) },
                darkOutlineCG: outlineCG.flatMap { Self.tintBlack($0) },
                pxToPt: pxToPt
            )
        }
    }

    // Solid-black repaint, alpha preserved. Done once per asset, never per frame.
    static func tintBlack(_ src: CGImage) -> CGImage? {
        let w = src.width, h = src.height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(src, in: rect)
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(rect)
        return ctx.makeImage()
    }

    // MARK: Dark parts

    // Black on a light menu bar, as the icons of macOS, or always with Dark Icon.
    var darkOutline: Bool { settings.darkIcon || menuBarIsLight }

    // On a light menu bar only a white smiley turns black: other colors are the user's choice.
    func darkSmiley(for slot: FillSlot) -> Bool {
        if settings.darkIcon { return true }
        guard menuBarIsLight,
              let color = NSColor(settings.smileyColor(for: slot).wrappedValue).usingColorSpace(.sRGB) else { return false }
        return min(color.redComponent, color.greenComponent, color.blueComponent) > 0.98
    }

    // MARK: Compose icon

    // GOTCHA: never hand AppKit a closure-backed NSImage(size:flipped:) for the
    // status item. AppKit re-runs the drawing handler on EVERY draw of the image
    // — each menu-bar redraw and each NSStatusItem replicant snapshot — so the
    // whole compose cost is paid again and again. Rasterizing once here keeps a
    // status-item repaint to a bitmap blit.
    static func rasterized(size: NSSize, _ draw: (NSRect) -> Void) -> NSImage? {
        // Trade-off of baking: unlike a closure-backed image, a bitmap cannot
        // redraw itself at the destination's resolution. Bake at the highest
        // backing scale attached, so the icon is never under-sampled when the
        // menu bar moves to a Retina display. AppDelegate rebakes
        // when the screen set changes.
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2.0
        let pxW = max(1, Int((size.width  * scale).rounded()))
        let pxH = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // GOTCHA: set rep.size (points) BEFORE building the context. The context
        // derives its point-to-pixel scale from rep.size at creation time; a rep
        // still carrying its default pixel-valued size yields a 1:1 context, so
        // drawing into a `size`-sized rect covers only part of the bitmap and the
        // icon renders at half scale.
        rep.size = size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        draw(NSRect(origin: .zero, size: size))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: size)
        img.addRepresentation(rep)
        return img
    }

    // State-colored fill rect underneath + smiley PNG on top. blink overrides
    // the normal pct/fill choices: .fullFill = max-width red fill, .empty = no fill.
    func composedIcon(percentage: Double, state: BatteryState, blink: BlinkFrame? = nil) -> NSImage? {
        // Slot is already .lowBattery during blink (blink fires only at low-bat entry),
        // so no special-case asset lookup is needed.
        let slot = fillSlot(percentage: percentage, state: state)
        let assetName = settings.smileyAssetName(for: slot)
        guard let assets = iconAsset(named: assetName)
                        ?? iconAsset(named: Settings.defaultSmileyAsset)
        else { return nil }
        let scale: CGFloat = 0.38
        let renderSize = NSSize(
            width:  CGFloat(assets.croppedCG.width)  * assets.pxToPt * scale,
            height: CGFloat(assets.croppedCG.height) * assets.pxToPt * scale
        )
        let drawFill: Bool
        let fillFraction: CGFloat
        let fillColor: NSColor
        switch blink {
        case .fullFill:
            drawFill = true
            fillFraction = 1.0
            fillColor = NSColor(settings.fillLowBatteryColor)
        case .empty:
            drawFill = false
            fillFraction = 0
            fillColor = NSColor(settings.fillLowBatteryColor)  // unused; kept for smiley contrast paths
        case nil:
            drawFill = settings.enableFill
            fillFraction = max(0, min(1, percentage / 100.0))
            fillColor = fillNSColorForBattery(percentage: percentage, state: state)
        }

        let img = Self.rasterized(size: renderSize) { rect in
            // Battery body insets (fractions of bounds so they scale).
            let leftInset    = rect.width  * 0.075
            let rightInset   = rect.width  * 0.22       // wider to clear the tip
            let vInset       = rect.height * 0.14
            let cornerRadius = rect.height * 0.12

            let bodyRect = NSRect(
                x: rect.minX + leftInset,
                y: rect.minY + vInset,
                width:  rect.width  - leftInset - rightInset,
                height: rect.height - vInset * 2
            )
            let visibleWidth = bodyRect.width * fillFraction
            if drawFill && visibleWidth > 0.5 {
                let fillRect = NSRect(x: bodyRect.minX, y: bodyRect.minY,
                                      width: visibleWidth, height: bodyRect.height)
                let r = min(cornerRadius, visibleWidth / 2)
                fillColor.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r).fill()
            }

            // Smiley on: cropped PNG at 75% under, smiley repaint at 100% for crispness.
            // Smiley off: outlineCG (smiley pixels erased) at 100% so dots don't bleed.
            // The dark parts are pre-rasterized black variants — no per-frame tinting.
            let darkOn = self.darkOutline
            if self.settings.enableSmiley && assets.smileyCG != nil {
                let bg = darkOn ? (assets.darkCroppedCG ?? assets.croppedCG) : assets.croppedCG
                NSImage(cgImage: bg, size: rect.size)
                    .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.75)
            } else {
                let src: CGImage
                if darkOn {
                    src = assets.darkOutlineCG ?? assets.darkCroppedCG ?? assets.outlineCG ?? assets.croppedCG
                } else {
                    src = assets.outlineCG ?? assets.croppedCG
                }
                NSImage(cgImage: src, size: rect.size)
                    .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }

            if self.settings.enableSmiley {
                // Without the fill, the smiley gets the colors of Party Mode.
                // Otherwise the smiley uses its per-slot color, or black.
                let partyTint = !self.settings.enableFill
                    && self.isPartyState(percentage: percentage, state: state)
                if partyTint, let smiley = assets.smileyCG,
                   let cg = NSGraphicsContext.current?.cgContext {
                    cg.saveGState()
                    cg.clip(to: rect, mask: smiley)
                    fillColor.setFill()
                    cg.fill(rect)
                    cg.restoreGState()
                } else if self.darkSmiley(for: slot), let smiley = assets.darkSmileyCG ?? assets.smileyCG,
                          let cg = NSGraphicsContext.current?.cgContext {
                    cg.draw(smiley, in: rect)
                } else if let smiley = assets.smileyCG,
                          let cg = NSGraphicsContext.current?.cgContext {
                    let smileyColor = NSColor(self.settings.smileyColor(for: slot).wrappedValue)
                    cg.saveGState()
                    cg.clip(to: rect, mask: smiley)
                    smileyColor.setFill()
                    cg.fill(rect)
                    cg.restoreGState()
                }
            }
        }
        img?.isTemplate = false
        return img
    }

    // Identity of the static icon. Party frames are excluded — they are keyed
    // separately by PartyCacheKey and driven by the animation, not by refreshIcon.
    func iconKey(percentage: Double, state: BatteryState) -> IconKey {
        let slot = fillSlot(percentage: percentage, state: state)
        return IconKey(
            pct: Int(max(0, min(100, percentage)).rounded()),
            state: state,
            slot: slot,
            enableFill: settings.enableFill,
            enableSmiley: settings.enableSmiley,
            darkOutline: darkOutline,
            darkSmiley: darkSmiley(for: slot),
            assetName: settings.smileyAssetName(for: slot),
            fillColor: settings.fillColor(for: slot).wrappedValue,
            smileyColor: settings.smileyColor(for: slot).wrappedValue
        )
    }

    // NSColor-typed sibling of settings.fillColor(for:) — avoids the
    // SwiftUI→AppKit bridge in the party hot path.
    func fillNSColorForBattery(percentage: Double, state: BatteryState) -> NSColor {
        let slot = fillSlot(percentage: percentage, state: state)
        if isPartyState(percentage: percentage, state: state) { return PartyLUT.color(frame: partyFrame) }
        return NSColor(settings.fillColor(for: slot).wrappedValue)
    }

    // MARK: Blink frame

    // Even phase = full-fill warning, odd = empty (outline only). Reads cached
    // last-sample so the timer can flash without re-reading IOKit.
    func renderBlinkFrame() {
        guard let button = statusItem.button else { return }
        let frame: BlinkFrame = (blinkPhase % 2 == 0) ? .fullFill : .empty
        button.image = composedIcon(percentage: lastBatteryPct, state: lastBatteryState, blink: frame)
        lastIconKey = nil       // blink frames aren't the static icon; force a repaint after
    }

    // MARK: Party animation

    // Builds the CGImages the keyframe animation consumes directly, plus the
    // point size the button must reserve for them.
    func buildPartyFrames() -> (size: NSSize, frames: [CGImage]) {
        var out: [CGImage] = []
        out.reserveCapacity(PartyLUT.frames)
        var size = NSSize.zero
        let saved = partyFrame
        for f in 0..<PartyLUT.frames {
            partyFrame = f
            if let img = composedIcon(percentage: lastBatteryPct, state: lastBatteryState),
               let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                size = img.size
                out.append(cg)
            }
        }
        partyFrame = saved
        return (size, out)
    }

    // Idempotent: skips work if the key already matches the running animation.
    // button.image is set to a transparent placeholder so the status item
    // reserves the right width; the sublayer overlays the image area.
    func ensurePartyAnimation() {
        guard let layer = partyIconLayer, let button = statusItem.button else { return }
        let activeSlot = fillSlot(percentage: lastBatteryPct, state: lastBatteryState)
        let key = PartyCacheKey(
            pct: Int(lastBatteryPct.rounded()),
            enableFill: settings.enableFill,
            enableSmiley: settings.enableSmiley,
            darkIcon: settings.darkIcon,
            darkOutline: darkOutline,
            darkSmiley: darkSmiley(for: activeSlot),
            slot: activeSlot,
            smileyAssetName: settings.smileyAssetName(for: activeSlot),
            smileyColor: settings.smileyColor(for: activeSlot).wrappedValue
        )
        if partyAnimationKey == key, layer.animation(forKey: "party") != nil { return }

        if partyCache?.key != key {
            let built = buildPartyFrames()
            partyCache = (key, built.size, built.frames)
        }
        guard let cache = partyCache, !cache.frames.isEmpty else { return }

        button.image = NSImage(size: cache.size)
        updatePartyLayerFrame()
        // Copies of the icon on other displays show the layer without its animation.
        layer.contents = cache.frames[0]
        layer.isHidden = false

        let anim = CAKeyframeAnimation(keyPath: "contents")
        anim.values = cache.frames
        anim.duration = Double(cache.frames.count) / PartyLUT.fps
        anim.repeatCount = .infinity
        anim.calculationMode = .discrete
        layer.removeAnimation(forKey: "party")
        layer.add(anim, forKey: "party")
        partyAnimationKey = key
    }

    func stopPartyAnimation() {
        partyIconLayer?.removeAnimation(forKey: "party")
        partyIconLayer?.isHidden = true
        partyAnimationKey = nil
    }

    // Aligns the party sublayer with the NSButtonCell's image rect so the
    // animated icon overlays exactly where button.image would draw.
    func updatePartyLayerFrame() {
        guard let button = statusItem.button, let layer = partyIconLayer,
              let cell = button.cell as? NSButtonCell else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = cell.imageRect(forBounds: button.bounds)
        CATransaction.commit()
    }

    // MARK: Asset post-processing

    // Smiley-only pixels via flood-fill + connected components: only opaque
    // components fully enclosed by the body (not touching the exterior).
    // Excludes both the outline and the battery's nub.
    func extractSmileyImage(_ cg: CGImage) -> CGImage? {
        let origW = cg.width, origH = cg.height
        let w = origW + 2, h = origH + 2
        let bpp = 4
        var pixels = [UInt8](repeating: 0, count: w * h * bpp)
        guard Self.withContext(&pixels, width: w, height: h, {
            $0.draw(cg, in: CGRect(x: 1, y: 1, width: origW, height: origH))
        }) != nil else { return nil }

        // Pass 1: flood-fill exterior from the (0,0) padding pixel using flat indices.
        var exterior = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = [0]
        stack.reserveCapacity(w * 4)
        while let idx = stack.popLast() {
            if exterior[idx] != 0 || pixels[idx * 4 + 3] > 5 { continue }
            exterior[idx] = 1
            let x = idx % w
            let y = idx / w
            if x + 1 < w { stack.append(idx + 1) }
            if x > 0     { stack.append(idx - 1) }
            if y + 1 < h { stack.append(idx + w) }
            if y > 0     { stack.append(idx - w) }
        }

        // Pass 2: 4-connected label of opaque pixels; mark components touching exterior.
        var label = [Int32](repeating: -1, count: w * h)
        var touchesExterior: [Bool] = []
        for idx in 0..<(w * h) {
            guard pixels[idx * 4 + 3] > 5, label[idx] == -1 else { continue }
            let id = Int32(touchesExterior.count)
            touchesExterior.append(false)
            stack.append(idx)
            while let pIdx = stack.popLast() {
                if label[pIdx] != -1 || pixels[pIdx * 4 + 3] <= 5 { continue }
                label[pIdx] = id
                let x = pIdx % w
                let y = pIdx / w
                if x + 1 < w {
                    if exterior[pIdx + 1] != 0 { touchesExterior[Int(id)] = true }
                    else { stack.append(pIdx + 1) }
                }
                if x > 0 {
                    if exterior[pIdx - 1] != 0 { touchesExterior[Int(id)] = true }
                    else { stack.append(pIdx - 1) }
                }
                if y + 1 < h {
                    if exterior[pIdx + w] != 0 { touchesExterior[Int(id)] = true }
                    else { stack.append(pIdx + w) }
                }
                if y > 0 {
                    if exterior[pIdx - w] != 0 { touchesExterior[Int(id)] = true }
                    else { stack.append(pIdx - w) }
                }
            }
        }

        // Pass 3: emit only enclosed components.
        let outBpr = origW * bpp
        var smileyBuf = [UInt8](repeating: 0, count: origW * origH * bpp)
        var foundAny = false
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let l = Int(label[y * w + x])
                guard l != -1, !touchesExterior[l] else { continue }
                let srcIdx = (y * w + x) * bpp
                let dstIdx = (y - 1) * outBpr + (x - 1) * bpp
                smileyBuf[dstIdx + 0] = 255
                smileyBuf[dstIdx + 1] = 255
                smileyBuf[dstIdx + 2] = 255
                smileyBuf[dstIdx + 3] = pixels[srcIdx + 3]
                foundAny = true
            }
        }
        guard foundAny else { return nil }
        return Self.withContext(&smileyBuf, width: origW, height: origH) { $0.makeImage() } ?? nil
    }

    // Draws in `pixels` (RGBA). The context must not leave the closure: it keeps a pointer to
    // the array, which is valid only there.
    private static func withContext<Result>(_ pixels: inout [UInt8], width: Int, height: Int,
                                            _ body: (CGContext) -> Result) -> Result? {
        pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue).map(body)
        }
    }

    // Bounding-box crop to non-transparent pixels.
    func trimTransparentEdges(_ cg: CGImage) -> CGImage? {
        let w = cg.width, h = cg.height
        let bpp = 4, bpr = bpp * w
        var pixels = [UInt8](repeating: 0, count: w * h * bpp)
        guard Self.withContext(&pixels, width: w, height: h, {
            $0.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }) != nil else { return nil }

        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let alpha = pixels[(y * bpr) + (x * bpp) + 3]
                if alpha > 5 {
                    if x < minX { minX = x }
                    if y < minY { minY = y }
                    if x > maxX { maxX = x }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return cg }
        return cg.cropping(to: CGRect(x: minX, y: minY,
                                      width:  maxX - minX + 1,
                                      height: maxY - minY + 1))
    }
}
