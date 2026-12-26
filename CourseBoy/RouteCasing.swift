import AppKit
import MapKit

/// 섹션 선에 두르는 테두리. 섹션 선 바로 아래에 한 줄로 깐다. 코스에 넣은 섹션은 어두운 색으로, 고른 섹션은 흰색으로 두른다.
/// 구간(leg)이나 경사 색마다 따로 두르면 이음매에 테두리가 겹쳐 보이므로 섹션 전체를 한 번에 두른다.
final class RouteCasingPolyline: MKPolyline {
    var sectionID: UUID?
    var color: NSColor = .black
    /// 고르지 않았을 때도 테두리를 두르는지. 코스에서 뺀 섹션은 골랐을 때만 두른다.
    var drawsWhenUnselected = true
    /// 테두리 한쪽의 화면 두께(pt).
    static let borderWidth: CGFloat = 1.25
    /// 고른 섹션에 두르는 흰 테두리의 색과 한쪽 두께(pt).
    static let selectedColor = NSColor.white
    static let selectedBorderWidth: CGFloat = 2.5

    /// 섹션 색과 이어져 보이면서 지도와는 구분되는 어두운 색.
    static func color(for sectionColor: NSColor) -> NSColor {
        sectionColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.55, of: .black) ?? .black
    }
}

/// 가운데를 비운 테두리만 그린다. 섹션 선이 반투명해도 테두리 색이 비쳐 선 색을 어둡게 하지 않는다.
final class RouteCasingRenderer: MKPolylineRenderer {
    private let routeLineWidth: CGFloat
    /// 테두리 한쪽의 화면 두께(pt).
    var borderWidth: CGFloat = RouteCasingPolyline.borderWidth {
        didSet { lineWidth = routeLineWidth + borderWidth * 2 }
    }

    init(polyline: MKPolyline, routeLineWidth: CGFloat) {
        self.routeLineWidth = routeLineWidth
        super.init(overlay: polyline)
        lineWidth = routeLineWidth + borderWidth * 2
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let strokeColor, strokeColor.alphaComponent > 0, let path = visiblePath(in: mapRect, margin: Double(lineWidth / zoomScale)) else { return }
        // 긴 선은 나뉘어 그려져 반투명 색이 이음매에서 겹친다. 불투명하게 그린 뒤 한꺼번에 흐리게 한다.
        context.setAlpha(strokeColor.alphaComponent)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(strokeColor.withAlphaComponent(1).cgColor)
        context.setLineWidth(lineWidth / zoomScale)
        context.addPath(path)
        context.strokePath()
        // 선과 테두리 사이에 틈이 보이지 않도록 선보다 조금 좁게 비운다.
        context.setBlendMode(.clear)
        context.setLineWidth((routeLineWidth - 0.5) / zoomScale)
        context.addPath(path)
        context.strokePath()
        context.endTransparencyLayer()
    }

    /// 화면 조각에 걸치는 부분만 이은 경로.
    private func visiblePath(in mapRect: MKMapRect, margin: Double) -> CGPath? {
        let clip = mapRect.insetBy(dx: -margin, dy: -margin)
        let points = polyline.points()
        let path = CGMutablePath()
        var isDrawing = false
        for index in stride(from: 1, to: polyline.pointCount, by: 1) {
            let start = points[index - 1], end = points[index]
            let isVisible = min(start.x, end.x) <= clip.maxX && max(start.x, end.x) >= clip.minX
                && min(start.y, end.y) <= clip.maxY && max(start.y, end.y) >= clip.minY
            if isVisible {
                if !isDrawing { path.move(to: point(for: start)) }
                path.addLine(to: point(for: end))
            }
            isDrawing = isVisible
        }
        return path.isEmpty ? nil : path
    }
}
