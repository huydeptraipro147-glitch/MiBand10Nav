import UIKit
import CoreLocation
import MapKit
import ImageIO
import UniformTypeIdentifiers

struct MiniMapRenderResult {
    let image: UIImage
    let jpegData: Data
    let renderTimeMs: Double
}

/// Renders an ultra-crisp, zero-clutter Route-Only navigation frame on pure #000000 OLED black
/// (with optional MapKit flat background), compressed as a tiny ~1.2–2.5 KB 8-bit Indexed PNG
/// matching Mi Band 10's 212x520 aspect ratio for fast, non-jittery live updates.
final class MiniMapRenderer {
    private let snapshotCache = NSCache<NSString, MKMapSnapshotter.Snapshot>()

    /// 16-color indexed palette: pure #000000 OLED black, crisp cyan/blue route, subtle HUD ring, destination red, white markers.
    private static let flatPalette: [(UInt8, UInt8, UInt8)] = [
        (0, 0, 0),       // 0: Pure #000000 OLED black
        (17, 24, 34),    // 1: Dark block / subtle HUD ring (#111822)
        (38, 51, 68),    // 2: Dark minor street (#263344)
        (180, 83, 9),    // 3: Dark arterial highway (#b45309)
        (11, 43, 29),    // 4: Dark park (#0b2b1d)
        (34, 197, 94),   // 5: Start / Emerald accent (#22c55e)
        (30, 64, 175),   // 6: Dark route casing (#1e40af)
        (56, 189, 248),  // 7: Crisp cyan-blue route (#38bdf8)
        (244, 242, 236), // 8: Light ground (#f4f2ec)
        (230, 228, 222), // 9: Light city block (#e6e4de)
        (255, 255, 255), // 10: Pure white (#ffffff)
        (254, 186, 86),  // 11: Light highway amber (#feba56)
        (188, 238, 172), // 12: Light park mint (#bceea8)
        (150, 212, 252), // 13: Light water sky (#96d4fc)
        (16, 82, 212),   // 14: Royal blue puck / light casing (#1052d4)
        (255, 58, 68)    // 15: Destination red (#ff3a44)
    ]

    init() {
        snapshotCache.countLimit = 6
    }

    func renderMiniMap(
        userCoordinate: CLLocationCoordinate2D,
        heading: Double,
        routeCoordinates: [CLLocationCoordinate2D],
        direction: TurnDirection,
        quality: MapQualityPreset,
        useMapKitBackground: Bool = false,
        theme: BandMapTheme = .darkAmoled,
        zoomMeters: Double = 280,
        isNavigating: Bool = true
    ) async -> MiniMapRenderResult {
        let start = CFAbsoluteTimeGetCurrent()
        let size = quality.renderSize
        let clampedZoom = max(180.0, min(800.0, zoomMeters))

        let snapshot: MKMapSnapshotter.Snapshot?
        if useMapKitBackground && isNavigating {
            snapshot = await fetchMapSnapshot(center: userCoordinate, zoomMeters: clampedZoom)
        } else {
            snapshot = nil
        }

        let image = drawRouteFrame(
            size: size,
            userCoordinate: userCoordinate,
            heading: heading,
            routeCoordinates: routeCoordinates,
            snapshot: snapshot,
            theme: theme,
            zoomMeters: clampedZoom,
            isNavigating: isNavigating
        )

        let encoded = encodeCompactPNG(image: image, maxBytes: quality.targetMaxBytes)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let decoded = UIImage(data: encoded) ?? image

        return MiniMapRenderResult(
            image: decoded,
            jpegData: encoded,
            renderTimeMs: elapsedMs
        )
    }

    // MARK: - Route-Only & Optional MapKit Renderer

    private func drawRouteFrame(
        size: CGSize,
        userCoordinate: CLLocationCoordinate2D,
        heading: Double,
        routeCoordinates: [CLLocationCoordinate2D],
        snapshot: MKMapSnapshotter.Snapshot?,
        theme: BandMapTheme,
        zoomMeters: Double,
        isNavigating: Bool
    ) -> UIImage {
        let userPoint = CGPoint(x: size.width * 0.5, y: size.height * 0.53)
        let pxPerMeter = Double(size.height) / zoomMeters

        var bgImage: UIImage?
        var snapProjected: [CGPoint]?

        if let snap = snapshot, isNavigating {
            (bgImage, snapProjected) = renderFlatBackgroundFromMapKit(
                size: size,
                anchorPoint: userPoint,
                pixelsPerMeter: pxPerMeter,
                userCoordinate: userCoordinate,
                heading: heading,
                routeCoordinates: routeCoordinates,
                snapshot: snap,
                theme: theme
            )
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            let cg = context.cgContext
            let rect = CGRect(origin: .zero, size: size)
            cg.interpolationQuality = .none

            if let bgImage {
                bgImage.draw(in: rect)
            } else {
                // Pure #000000 OLED black or clean light ivory — zero noisy fake grid blocks
                if theme == .darkAmoled {
                    cg.setFillColor(UIColor.black.cgColor)
                } else {
                    cg.setFillColor(UIColor(red: 244 / 255, green: 242 / 255, blue: 236 / 255, alpha: 1.0).cgColor)
                }
                cg.fill(rect)

                if isNavigating {
                    drawDistanceRingsHUD(in: cg, center: userPoint, pxPerMeter: pxPerMeter, theme: theme)
                }
            }

            let projected: [CGPoint]
            if !isNavigating, routeCoordinates.count >= 2 {
                // Idle / standby mode: frame the entire route neatly inside the Band capsule safe area
                projected = fitRouteOverview(routeCoordinates, in: size)
            } else if let snapProjected {
                projected = snapProjected
            } else {
                projected = projectCoordinates(
                    routeCoordinates,
                    around: userCoordinate,
                    heading: heading,
                    anchorPoint: userPoint,
                    pixelsPerMeter: pxPerMeter,
                    size: size
                )
            }

            drawCrispRoute(
                in: cg,
                projected: projected,
                size: size,
                userPoint: isNavigating ? userPoint : (projected.first ?? userPoint),
                pxPerMeter: pxPerMeter,
                theme: theme,
                isOverview: !isNavigating
            )

            // Crisp GPS puck drawn 1:1 on the PNG so it aligns to the exact sub-pixel with the route
            let puckCenter = isNavigating ? userPoint : (projected.first ?? userPoint)
            drawHeadingPuck(in: cg, at: puckCenter, radius: max(7.5, size.width * 0.048))
        }
    }

    private func drawDistanceRingsHUD(
        in cg: CGContext,
        center: CGPoint,
        pxPerMeter: Double,
        theme: BandMapTheme
    ) {
        cg.saveGState()
        let ringColor = (theme == .darkAmoled)
            ? UIColor(red: 17 / 255, green: 24 / 255, blue: 34 / 255, alpha: 1.0).cgColor
            : UIColor(red: 222 / 255, green: 220 / 255, blue: 214 / 255, alpha: 1.0).cgColor
        cg.setStrokeColor(ringColor)
        cg.setLineWidth(1.0)

        for meters in [80.0, 160.0] {
            let r = CGFloat(meters * pxPerMeter)
            if r > 18 && r < 260 {
                cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
        }
        cg.restoreGState()
    }

    private func drawCrispRoute(
        in cg: CGContext,
        projected: [CGPoint],
        size: CGSize,
        userPoint: CGPoint,
        pxPerMeter: Double,
        theme: BandMapTheme,
        isOverview: Bool
    ) {
        guard projected.count >= 2 else { return }

        let outerWidth = isOverview ? max(8.0, size.width * 0.056) : max(11.0, size.width * 0.075)
        let innerWidth = isOverview ? max(5.0, size.width * 0.036) : max(7.0, size.width * 0.048)

        // Split polyline at the closest point to userPoint so traveled history dims and ahead path glows
        let split = isOverview ? nil : closestPointOnPolyline(projected, to: userPoint)
        var traveledPoints: [CGPoint] = []
        var aheadPoints: [CGPoint] = projected

        if let split {
            traveledPoints = Array(projected[0...split.segmentIndex]) + [split.point]
            aheadPoints = [split.point] + Array(projected[(split.segmentIndex + 1)...])
        }

        cg.saveGState()
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        // 1. Traveled route behind user (muted slate blue so user sees progress)
        if traveledPoints.count >= 2 {
            let pastPath = CGMutablePath()
            pastPath.move(to: traveledPoints[0])
            for pt in traveledPoints.dropFirst() {
                pastPath.addLine(to: pt)
            }
            cg.setLineWidth(max(5.0, innerWidth * 0.72))
            cg.setStrokeColor(
                theme == .darkAmoled
                    ? UIColor(red: 22 / 255, green: 48 / 255, blue: 85 / 255, alpha: 1.0).cgColor
                    : UIColor(red: 160 / 255, green: 185 / 255, blue: 225 / 255, alpha: 1.0).cgColor
            )
            cg.addPath(pastPath)
            cg.strokePath()
        }

        // 2. Remaining ahead route (glowing royal blue + cyan)
        if aheadPoints.count >= 2 {
            let aheadPath = CGMutablePath()
            aheadPath.move(to: aheadPoints[0])
            for pt in aheadPoints.dropFirst() {
                aheadPath.addLine(to: pt)
            }

            cg.setLineWidth(outerWidth)
            cg.setStrokeColor(
                theme == .darkAmoled
                    ? UIColor(red: 30 / 255, green: 64 / 255, blue: 175 / 255, alpha: 1.0).cgColor
                    : UIColor(red: 16 / 255, green: 82 / 255, blue: 212 / 255, alpha: 1.0).cgColor
            )
            cg.addPath(aheadPath)
            cg.strokePath()

            cg.setLineWidth(innerWidth)
            cg.setStrokeColor(
                theme == .darkAmoled
                    ? UIColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1.0).cgColor
                    : UIColor(red: 28 / 255, green: 118 / 255, blue: 252 / 255, alpha: 1.0).cgColor
            )
            cg.addPath(aheadPath)
            cg.strokePath()
        }
        cg.restoreGState()

        // 3. World-locked chevrons spaced every 35m from route start so straight roads visibly glide live!
        if !isOverview {
            drawWorldLockedRouteChevrons(
                in: cg,
                fullProjected: projected,
                startDistanceOffset: split?.distanceAlongRoute ?? 0,
                stepPx: max(22.0, CGFloat(35.0 * pxPerMeter)),
                viewport: CGRect(origin: .zero, size: size)
            )
        }

        // Turn junction nodes at bends (>= 18 deg)
        if projected.count >= 3 {
            let dotRadius = max(3.5, size.width * 0.024)
            for i in 1..<(projected.count - 1) {
                let p0 = projected[i - 1]
                let p1 = projected[i]
                let p2 = projected[i + 1]
                let v1 = CGPoint(x: p1.x - p0.x, y: p1.y - p0.y)
                let v2 = CGPoint(x: p2.x - p1.x, y: p2.y - p1.y)
                let l1 = hypot(v1.x, v1.y)
                let l2 = hypot(v2.x, v2.y)
                guard l1 > 6 && l2 > 6 else { continue }
                let dot = (v1.x * v2.x + v1.y * v2.y) / (l1 * l2)
                if dot < 0.95 {
                    let dotRect = CGRect(
                        x: p1.x - dotRadius,
                        y: p1.y - dotRadius,
                        width: dotRadius * 2,
                        height: dotRadius * 2
                    )
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fillEllipse(in: dotRect)
                    cg.setStrokeColor(UIColor(red: 30 / 255, green: 64 / 255, blue: 175 / 255, alpha: 1.0).cgColor)
                    cg.setLineWidth(1.5)
                    cg.strokeEllipse(in: dotRect)
                }
            }
        }

        // Destination pin
        if let endPoint = projected.last {
            let pinR = max(5.0, size.width * 0.032)
            let rect = CGRect(x: endPoint.x - pinR, y: endPoint.y - pinR, width: pinR * 2, height: pinR * 2)
            cg.setFillColor(UIColor(red: 1.0, green: 58 / 255, blue: 68 / 255, alpha: 1.0).cgColor)
            cg.fillEllipse(in: rect)
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(1.6)
            cg.strokeEllipse(in: rect)
        }
    }

    private func closestPointOnPolyline(
        _ points: [CGPoint],
        to target: CGPoint
    ) -> (segmentIndex: Int, point: CGPoint, distanceAlongRoute: CGFloat)? {
        guard points.count >= 2 else { return nil }
        var bestDist = CGFloat.greatestFiniteMagnitude
        var bestSeg = 0
        var bestPoint = points[0]
        var bestRouteDist: CGFloat = 0
        var accumulated: CGFloat = 0

        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let lenSq = dx * dx + dy * dy
            let segLen = sqrt(lenSq)
            let t: CGFloat
            if lenSq > 0.001 {
                t = max(0, min(1, ((target.x - a.x) * dx + (target.y - a.y) * dy) / lenSq))
            } else {
                t = 0
            }
            let proj = CGPoint(x: a.x + dx * t, y: a.y + dy * t)
            let d = hypot(target.x - proj.x, target.y - proj.y)
            if d < bestDist {
                bestDist = d
                bestSeg = i
                bestPoint = proj
                bestRouteDist = accumulated + segLen * t
            }
            accumulated += segLen
        }
        return (bestSeg, bestPoint, bestRouteDist)
    }

    private func drawWorldLockedRouteChevrons(
        in cg: CGContext,
        fullProjected: [CGPoint],
        startDistanceOffset: CGFloat,
        stepPx: CGFloat,
        viewport: CGRect
    ) {
        guard fullProjected.count >= 2, stepPx > 8 else { return }
        var accumulated: CGFloat = 0
        var nextMarkerDist = ceil((startDistanceOffset + 14.0) / stepPx) * stepPx

        for i in 0..<(fullProjected.count - 1) {
            let a = fullProjected[i]
            let b = fullProjected[i + 1]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let segLen = hypot(dx, dy)
            guard segLen > 0.5 else { continue }
            let segEnd = accumulated + segLen
            let angle = atan2(dy, dx)

            while nextMarkerDist <= segEnd {
                let frac = (nextMarkerDist - accumulated) / segLen
                let pt = CGPoint(x: a.x + dx * frac, y: a.y + dy * frac)
                if viewport.insetBy(dx: -12, dy: -12).contains(pt) {
                    cg.saveGState()
                    cg.translateBy(x: pt.x, y: pt.y)
                    cg.rotate(by: angle)
                    let tip = CGMutablePath()
                    tip.move(to: CGPoint(x: 4.0, y: 0))
                    tip.addLine(to: CGPoint(x: -2.2, y: -3.0))
                    tip.addLine(to: CGPoint(x: -0.7, y: 0))
                    tip.addLine(to: CGPoint(x: -2.2, y: 3.0))
                    tip.closeSubpath()
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.addPath(tip)
                    cg.fillPath()
                    cg.restoreGState()
                }
                nextMarkerDist += stepPx
            }
            accumulated = segEnd
        }
    }

    private func fitRouteOverview(_ coords: [CLLocationCoordinate2D], in size: CGSize) -> [CGPoint] {
        guard let first = coords.first else { return [] }
        let metersPerLat = 111_132.0
        let metersPerLon = max(1.0, 111_320.0 * cos(first.latitude * .pi / 180.0))

        let local = coords.map { coord -> CGPoint in
            CGPoint(
                x: (coord.longitude - first.longitude) * metersPerLon,
                y: -(coord.latitude - first.latitude) * metersPerLat
            )
        }

        let minX = local.map(\.x).min() ?? 0
        let maxX = local.map(\.x).max() ?? 1
        let minY = local.map(\.y).min() ?? 0
        let maxY = local.map(\.y).max() ?? 1
        let spanX = max(40.0, maxX - minX)
        let spanY = max(40.0, maxY - minY)

        // Safe capsule window avoiding top clock & bottom nav card
        let safeTop = size.height * 0.16
        let safeBottom = size.height * 0.72
        let safeW = size.width * 0.74
        let safeH = safeBottom - safeTop
        let scale = min(safeW / spanX, safeH / spanY)

        let centerX = size.width * 0.5
        let centerY = (safeTop + safeBottom) * 0.5
        let midX = (minX + maxX) * 0.5
        let midY = (minY + maxY) * 0.5

        return local.map { pt in
            CGPoint(
                x: centerX + (pt.x - midX) * scale,
                y: centerY + (pt.y - midY) * scale
            )
        }
    }

    private func drawRouteAheadArrow(in cg: CGContext, projected: [CGPoint], userPoint: CGPoint) {
        guard projected.count >= 2 else { return }
        for i in 0..<(projected.count - 1) {
            let a = projected[i]
            let b = projected[i + 1]
            let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            let dist = hypot(mid.x - userPoint.x, mid.y - userPoint.y)
            let segLen = hypot(b.x - a.x, b.y - a.y)
            if dist > 22 && segLen > 8 && mid.y < userPoint.y - 10 {
                let angle = atan2(b.y - a.y, b.x - a.x)
                cg.saveGState()
                cg.translateBy(x: mid.x, y: mid.y)
                cg.rotate(by: angle)
                let tip = CGMutablePath()
                tip.move(to: CGPoint(x: 4.5, y: 0))
                tip.addLine(to: CGPoint(x: -2.8, y: -3.5))
                tip.addLine(to: CGPoint(x: -1.0, y: 0))
                tip.addLine(to: CGPoint(x: -2.8, y: 3.5))
                tip.closeSubpath()
                cg.setFillColor(UIColor.white.cgColor)
                cg.addPath(tip)
                cg.fillPath()
                cg.restoreGState()
                break
            }
        }
    }

    private func drawHeadingPuck(in cg: CGContext, at point: CGPoint, radius: CGFloat) {
        cg.saveGState()

        let circleRect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        cg.setFillColor(UIColor.white.cgColor)
        cg.fillEllipse(in: circleRect)
        cg.setStrokeColor(UIColor(red: 17 / 255, green: 24 / 255, blue: 34 / 255, alpha: 1.0).cgColor)
        cg.setLineWidth(1.4)
        cg.strokeEllipse(in: circleRect)

        let arrowScale = radius / 9.0
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: point.x, y: point.y - 5.8 * arrowScale))
        arrow.addLine(to: CGPoint(x: point.x + 4.8 * arrowScale, y: point.y + 4.4 * arrowScale))
        arrow.addLine(to: CGPoint(x: point.x, y: point.y + 1.8 * arrowScale))
        arrow.addLine(to: CGPoint(x: point.x - 4.8 * arrowScale, y: point.y + 4.4 * arrowScale))
        arrow.closeSubpath()

        cg.setFillColor(UIColor(red: 16 / 255, green: 82 / 255, blue: 212 / 255, alpha: 1.0).cgColor)
        cg.addPath(arrow)
        cg.fillPath()

        cg.restoreGState()
    }

    private func projectCoordinates(
        _ coords: [CLLocationCoordinate2D],
        around origin: CLLocationCoordinate2D,
        heading: Double,
        anchorPoint: CGPoint,
        pixelsPerMeter: Double,
        size: CGSize
    ) -> [CGPoint] {
        guard !coords.isEmpty else {
            return [
                CGPoint(x: anchorPoint.x, y: size.height),
                anchorPoint,
                CGPoint(x: anchorPoint.x, y: size.height * 0.14)
            ]
        }

        let metersPerLat = 111_132.0
        let metersPerLon = max(1.0, 111_320.0 * cos(origin.latitude * .pi / 180.0))
        let rad = heading * .pi / 180.0
        let cosH = cos(rad)
        let sinH = sin(rad)

        return coords.map { coord in
            let eastMeters = (coord.longitude - origin.longitude) * metersPerLon
            let northMeters = (coord.latitude - origin.latitude) * metersPerLat
            let rightMeters = eastMeters * cosH - northMeters * sinH
            let aheadMeters = eastMeters * sinH + northMeters * cosH

            return CGPoint(
                x: anchorPoint.x + CGFloat(rightMeters * pixelsPerMeter),
                y: anchorPoint.y - CGFloat(aheadMeters * pixelsPerMeter)
            )
        }
    }

    // MARK: - Optional MapKit Flat Background (disabled by default in Route-Only mode)

    private func renderFlatBackgroundFromMapKit(
        size: CGSize,
        anchorPoint: CGPoint,
        pixelsPerMeter: Double,
        userCoordinate: CLLocationCoordinate2D,
        heading: Double,
        routeCoordinates: [CLLocationCoordinate2D],
        snapshot: MKMapSnapshotter.Snapshot,
        theme: BandMapTheme
    ) -> (UIImage?, [CGPoint]?) {
        let width = Int(size.width)
        let height = Int(size.height)
        let snapUser = snapshot.point(for: userCoordinate)
        let north100 = CLLocationCoordinate2D(latitude: userCoordinate.latitude + 100.0 / 111_132.0, longitude: userCoordinate.longitude)
        let snapNorth = snapshot.point(for: north100)
        let snapPxFor100m = max(10.0, hypot(snapNorth.x - snapUser.x, snapNorth.y - snapUser.y))
        let scale = CGFloat(pixelsPerMeter / (Double(snapPxFor100m) / 100.0))
        let rad = -CGFloat(heading) * .pi / 180.0

        let uiFormat = UIGraphicsImageRendererFormat()
        uiFormat.scale = 1.0
        uiFormat.opaque = true
        let rotatedUI = UIGraphicsImageRenderer(size: size, format: uiFormat).image { rendererCtx in
            let rcg = rendererCtx.cgContext
            rcg.setFillColor(UIColor(red: 244 / 255, green: 242 / 255, blue: 236 / 255, alpha: 1.0).cgColor)
            rcg.fill(CGRect(origin: .zero, size: size))
            rcg.interpolationQuality = .medium
            rcg.translateBy(x: anchorPoint.x, y: anchorPoint.y)
            rcg.rotate(by: rad)
            rcg.scaleBy(x: scale, y: scale)
            let snapSize = snapshot.image.size
            snapshot.image.draw(in: CGRect(
                x: -snapUser.x,
                y: -snapUser.y,
                width: snapSize.width,
                height: snapSize.height
            ))
        }

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: rgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ), let rotCG = rotatedUI.cgImage else {
            return (nil, nil)
        }
        ctx.draw(rotCG, in: CGRect(origin: .zero, size: size))

        let pixelCount = width * height
        for i in 0..<pixelCount {
            let off = i * 4
            let r = Int(rgba[off])
            let g = Int(rgba[off + 1])
            let b = Int(rgba[off + 2])
            let maxC = max(r, g, b)
            let minC = min(r, g, b)

            let mapped: (UInt8, UInt8, UInt8)
            if minC >= 244 {
                mapped = (theme == .darkAmoled) ? (38, 51, 68) : (255, 255, 255)
            } else if r >= 220 && (r - b) >= 48 && g >= 125 {
                mapped = (theme == .darkAmoled) ? (180, 83, 9) : (254, 186, 86)
            } else if g > r + 7 && g > b + 5 {
                mapped = (theme == .darkAmoled) ? (11, 43, 29) : (188, 238, 172)
            } else if b > r + 14 && b >= 180 {
                mapped = (theme == .darkAmoled) ? (17, 24, 34) : (150, 212, 252)
            } else if maxC < 232 && (maxC - minC) <= 22 {
                mapped = (theme == .darkAmoled) ? (17, 24, 34) : (230, 228, 222)
            } else {
                mapped = (theme == .darkAmoled) ? (0, 0, 0) : (244, 242, 236)
            }

            rgba[off] = mapped.0
            rgba[off + 1] = mapped.1
            rgba[off + 2] = mapped.2
            rgba[off + 3] = 255
        }

        let flatUI = ctx.makeImage().map { UIImage(cgImage: $0) }
        let cosR = cos(rad)
        let sinR = sin(rad)
        let routePoints: [CGPoint]? = routeCoordinates.isEmpty ? nil : routeCoordinates.map { coord in
            let p = snapshot.point(for: coord)
            let dx = (p.x - snapUser.x) * scale
            let dy = (p.y - snapUser.y) * scale
            return CGPoint(
                x: anchorPoint.x + (dx * cosR - dy * sinR),
                y: anchorPoint.y + (dx * sinR + dy * cosR)
            )
        }
        return (flatUI, routePoints)
    }

    private func fetchMapSnapshot(center: CLLocationCoordinate2D, zoomMeters: Double) async -> MKMapSnapshotter.Snapshot? {
        let spanMeters = max(480.0, zoomMeters * 2.1)
        let key = String(format: "%.3f_%.3f_%d", center.latitude, center.longitude, Int(spanMeters.rounded())) as NSString
        if let cached = snapshotCache.object(forKey: key) {
            return cached
        }

        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, latitudinalMeters: spanMeters, longitudinalMeters: spanMeters)
        options.size = CGSize(width: 440, height: 440)
        options.scale = 1.0
        options.traitCollection = UITraitCollection(userInterfaceStyle: .light)
        options.mapType = .standard
        options.pointOfInterestFilter = .excludingAll

        let snapshotter = MKMapSnapshotter(options: options)
        return await withTaskGroup(of: MKMapSnapshotter.Snapshot?.self) { group in
            group.addTask {
                try? await snapshotter.start()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let snap = first {
                snapshotCache.setObject(snap, forKey: key)
            } else {
                snapshotter.cancel()
            }
            return first
        }
    }

    // MARK: - Ultra-Compact 8-Bit Indexed PNG Encoder (~1.2–2.2 KB for Route-Only!)

    private func encodeCompactPNG(image: UIImage, maxBytes: Int) -> Data {
        if let data = makeQuantizedIndexedPNG(image: image), data.count <= maxBytes {
            return data
        }

        let smaller = CGSize(
            width: max(120, floor(image.size.width * 0.82)),
            height: max(294, floor(image.size.height * 0.82))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: smaller, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .none
            image.draw(in: CGRect(origin: .zero, size: smaller))
        }
        if let data = makeQuantizedIndexedPNG(image: resized) {
            return data
        }

        return image.pngData() ?? Data()
    }

    private func makeQuantizedIndexedPNG(image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        guard let drawCtx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: rgbSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        drawCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let palette = Self.flatPalette
        var indices = Data(count: width * height)
        indices.withUnsafeMutableBytes { outBuf in
            guard let dst = outBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let pixelCount = width * height
            for i in 0..<pixelCount {
                let off = i * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])

                // Fast exact shortcut for pure OLED black pixels (~85% of image!)
                if r <= 4 && g <= 4 && b <= 4 {
                    dst[i] = 0
                    continue
                }

                var bestIdx: UInt8 = 0
                var bestDist = Int.max
                for pIdx in 0..<palette.count {
                    let (pr, pg, pb) = palette[pIdx]
                    let dr = r - Int(pr)
                    let dg = g - Int(pg)
                    let db = b - Int(pb)
                    let dist = dr * dr + dg * dg + db * db
                    if dist < bestDist {
                        bestDist = dist
                        bestIdx = UInt8(pIdx)
                        if dist == 0 { break }
                    }
                }
                dst[i] = bestIdx
            }
        }

        var colorTable = [UInt8](repeating: 0, count: 256 * 3)
        for (i, rgb) in palette.enumerated() {
            colorTable[i * 3] = rgb.0
            colorTable[i * 3 + 1] = rgb.1
            colorTable[i * 3 + 2] = rgb.2
        }

        guard let indexedSpace = CGColorSpace(
            indexedBaseSpace: rgbSpace,
            last: palette.count - 1,
            colorTable: colorTable
        ),
        let provider = CGDataProvider(data: indices as CFData),
        let indexedCG = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: indexedSpace,
            bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, indexedCG, nil)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return mutableData as Data
    }
}
