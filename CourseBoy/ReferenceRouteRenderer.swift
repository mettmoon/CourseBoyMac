import AppKit
import MapKit
import os

/// 코스에서 뺀 섹션의 선. 엇갈린 점선을 긋고, 비포장 구간에서는 점선 토막 한가운데에 흰 심을 넣는다.
///
/// 흰 심을 다른 오버레이로 얹으면 점선의 시작 위치가 달라 토막 사이 빈칸에 찍힌다.
/// 그래서 색 점선과 흰 심을 한 렌더러가 선 처음부터의 길이를 기준으로 함께 긋는다.
final class ReferenceRouteRenderer: MKPolylineRenderer {
    /// 점선 토막의 화면 길이(pt).
    private let dash: CGFloat
    /// 토막과 빈칸을 합친 화면 길이(pt).
    private let period: CGFloat
    /// 선 시작점이 점선 무늬에서 놓이는 자리(pt).
    private let basePhase: CGFloat
    private let cumulativeLengths: [Double]
    /// 비포장 구간의 점 번호. 그리는 스레드와 메인 스레드가 함께 쓴다.
    private let unpavedRanges: OSAllocatedUnfairLock<[ClosedRange<Int>]>

    init(polyline: MKPolyline, dash: CGFloat, period: CGFloat, phase: CGFloat, unpavedRanges: [ClosedRange<Int>]) {
        self.dash = dash
        self.period = period
        basePhase = phase
        self.unpavedRanges = OSAllocatedUnfairLock(initialState: unpavedRanges)
        var lengths = [Double](repeating: 0, count: polyline.pointCount)
        let points = polyline.points()
        for index in stride(from: 1, to: polyline.pointCount, by: 1) {
            lengths[index] = lengths[index - 1]
                + hypot(points[index].x - points[index - 1].x, points[index].y - points[index - 1].y)
        }
        cumulativeLengths = lengths
        super.init(overlay: polyline)
    }

    func setUnpavedRanges(_ ranges: [ClosedRange<Int>]) {
        unpavedRanges.withLock { $0 = ranges }
        setNeedsDisplay()
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard polyline.pointCount >= 2, let color = strokeColor else { return }
        let width = lineWidth / zoomScale
        let clip = mapRect.insetBy(dx: -Double(width), dy: -Double(width))
        context.setLineCap(.butt)
        context.setLineJoin(.round)

        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        strokeDashes(0...(polyline.pointCount - 1), clip: clip, zoomScale: zoomScale, in: context)

        let ranges = unpavedRanges.withLock { $0 }
        guard !ranges.isEmpty else { return }
        context.setStrokeColor(NSColor.white.withAlphaComponent(color.alphaComponent).cgColor)
        context.setLineWidth(max(1.5, lineWidth * 0.36) / zoomScale)
        for range in ranges {
            strokeDashes(range.clamped(to: 0...(polyline.pointCount - 1)), clip: clip, zoomScale: zoomScale, in: context)
        }
    }

    /// 화면 조각에 걸치는 부분만 긋는다. 어디서 시작하든 점선 무늬는 선 처음부터 이어진 것과 같다.
    private func strokeDashes(_ range: ClosedRange<Int>, clip: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let points = polyline.points()
        let scaledPeriod = period / zoomScale
        let lengths = [dash / zoomScale, (period - dash) / zoomScale]
        var isDrawing = false
        for index in range.lowerBound..<range.upperBound {
            let start = points[index], end = points[index + 1]
            let isVisible = min(start.x, end.x) <= clip.maxX && max(start.x, end.x) >= clip.minX
                && min(start.y, end.y) <= clip.maxY && max(start.y, end.y) >= clip.minY
            if isVisible {
                if !isDrawing {
                    isDrawing = true
                    let phase = (basePhase / zoomScale + CGFloat(cumulativeLengths[index]))
                        .truncatingRemainder(dividingBy: scaledPeriod)
                    context.setLineDash(phase: phase, lengths: lengths)
                    context.move(to: point(for: start))
                }
                context.addLine(to: point(for: end))
            } else if isDrawing {
                isDrawing = false
                context.strokePath()
            }
        }
        if isDrawing { context.strokePath() }
    }
}
