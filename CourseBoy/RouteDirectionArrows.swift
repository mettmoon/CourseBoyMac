import AppKit
import MapKit

/// 끊기지 않고 이어진 경로 한 조각. 선은 그리지 않고 진행 방향 화살표만 그리는 데 쓴다.
final class RouteDirectionPolyline: MKPolyline {
    /// 그린 섹션들 가운데 몇 번째 섹션의 조각인지. 섹션별 투명도를 찾는 데 쓴다.
    var sectionIndex = 0
    /// 참고 코스의 조각이면 그 코스의 ID.
    var referenceRouteID: UUID?

    static func make(_ coordinates: [CLLocationCoordinate2D]) -> RouteDirectionPolyline {
        RouteDirectionPolyline(coordinates: coordinates, count: coordinates.count)
    }
}

/// 경로 선 위에 진행 방향 화살표(›)를 일정한 화면 간격으로 그린다. 선 자체는 다른 오버레이가 그린다.
/// 모바일 앱의 CourseRouteRenderer와 같은 방식이지만, 맥은 선이 가늘어 화살표를 선보다 조금 크게,
/// 어두운 테두리를 둘러 그린다.
final class RouteDirectionRenderer: MKOverlayRenderer {
    /// 화살표 사이 화면 간격(pt).
    private static let arrowSpacing: CGFloat = 180
    /// 경로가 이 개수만큼의 간격보다 짧게 보이면 화살표를 그리지 않는다.
    private static let minimumArrowCount: Double = 3

    /// 화살표를 얹을 경로 선의 두께(pt).
    private let routeLineWidth: CGFloat
    /// 화살표 투명도. 섹션·참고 코스의 선 투명도를 따라간다.
    var opacity: CGFloat = 1

    private let polyline: MKPolyline
    /// 경로 시작점부터 각 포인트까지의 누적 길이(맵 포인트 단위).
    private let cumulativeLengths: [Double]

    init(polyline: MKPolyline, routeLineWidth: CGFloat) {
        self.polyline = polyline
        self.routeLineWidth = routeLineWidth
        var lengths = [Double](repeating: 0, count: polyline.pointCount)
        let points = polyline.points()
        for index in stride(from: 1, to: polyline.pointCount, by: 1) {
            let dx = points[index].x - points[index - 1].x
            let dy = points[index].y - points[index - 1].y
            lengths[index] = lengths[index - 1] + (dx * dx + dy * dy).squareRoot()
        }
        cumulativeLengths = lengths
        super.init(overlay: polyline)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let pointCount = polyline.pointCount
        guard opacity > 0, pointCount >= 2, let totalLength = cumulativeLengths.last, totalLength > 0 else { return }

        // 맵 포인트 단위 간격. 화면에서는 항상 arrowSpacing(pt) 간격으로 보인다.
        let spacing = Double(Self.arrowSpacing / zoomScale)
        guard totalLength >= spacing * Self.minimumArrowCount else { return }

        // 화면 pt로 정한 크기를 맵 포인트 단위로 바꾼다.
        let strokeWidth = max(1.5, routeLineWidth * 0.45) / zoomScale
        let outlineWidth = strokeWidth + 1.5 / zoomScale
        let arm = Double(max(4, routeLineWidth * 1.2) / zoomScale)
        let margin = arm * 2
        let clipRect = mapRect.insetBy(dx: -margin, dy: -margin)
        let points = polyline.points()

        let path = CGMutablePath()
        for index in 0..<(pointCount - 1) {
            let start = points[index]
            let end = points[index + 1]
            let segmentRect = MKMapRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            )
            guard segmentRect.intersects(clipRect) else { continue }

            let startLength = cumulativeLengths[index]
            let segmentLength = cumulativeLengths[index + 1] - startLength
            guard segmentLength > 0 else { continue }

            let dx = (end.x - start.x) / segmentLength
            let dy = (end.y - start.y) / segmentLength

            // 경로 전체 기준 간격 위치를 사용해 타일 경계에서도 화살표가 어긋나지 않게 한다.
            var arrowLength = (startLength / spacing).rounded(.up) * spacing
            if arrowLength == 0 { arrowLength = spacing }
            while arrowLength < startLength + segmentLength {
                guard arrowLength < totalLength - spacing * 0.5 else { break }
                // 화살표 가운데가 간격 위치에 오도록 끝점을 반 팔 길이만큼 앞에 둔다.
                let offset = arrowLength - startLength + arm * 0.5
                let tip = MKMapPoint(x: start.x + dx * offset, y: start.y + dy * offset)
                // 진행 방향 벡터(dx, dy)와 수직 벡터(-dy, dx)로 › 모양을 만든다.
                let back = MKMapPoint(x: tip.x - dx * arm, y: tip.y - dy * arm)
                path.move(to: point(for: MKMapPoint(x: back.x - dy * arm, y: back.y + dx * arm)))
                path.addLine(to: point(for: tip))
                path.addLine(to: point(for: MKMapPoint(x: back.x + dy * arm, y: back.y - dx * arm)))
                arrowLength += spacing
            }
        }

        guard !path.isEmpty else { return }
        context.setAlpha(opacity)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // 밝은 선이나 지도 위에서도 보이도록 어두운 테두리를 먼저 긋는다.
        context.addPath(path)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(outlineWidth)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(strokeWidth)
        context.strokePath()
    }
}
