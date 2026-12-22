import AppKit
import MapKit
import os

/// 코스에서 뺀 섹션의 선. 엇갈린 점선을 긋고, 비포장 구간에서는 색 토막 사이 빈칸에 흰 토막을 넣는다.
///
/// 무늬 한 주기는 [섹션마다 색 토막 한 칸씩][빈칸]이고, 흰 토막은 빈칸 가운데에 놓인다.
/// 흰 토막 양옆에 틈을 남겨 색 토막과 이어진 실선처럼 보이지 않게 한다.
/// 자리가 어긋나지 않도록 색 토막과 흰 토막을 한 렌더러가 선 처음부터의 길이를 기준으로 함께 긋는다.
final class ReferenceRouteRenderer: MKPolylineRenderer {
    /// 색 토막 뒤 빈칸의 화면 길이(pt).
    private static let gapLength: CGFloat = 11
    /// 빈칸 가운데에 놓는 흰 토막의 화면 길이(pt).
    private static let unpavedLength: CGFloat = 3
    /// 밝은 지도에서도 흰 토막이 보이게 두르는 테두리의 두께(pt).
    private static let unpavedOutline: CGFloat = 0.5

    /// 색 토막의 화면 길이(pt).
    private let dash: CGFloat
    /// 한 주기에서 이 섹션의 색 토막이 시작하는 자리(pt).
    private let dashStart: CGFloat
    /// 한 주기에서 빈칸이 시작하는 자리(pt).
    private let gapStart: CGFloat
    private var period: CGFloat { gapStart + Self.gapLength }
    private let cumulativeLengths: [Double]
    /// 비포장 구간의 점 번호. 그리는 스레드와 메인 스레드가 함께 쓴다.
    private let unpavedRanges: OSAllocatedUnfairLock<[ClosedRange<Int>]>

    init(polyline: MKPolyline, dash: CGFloat, slot: Int, slotCount: Int, unpavedRanges: [ClosedRange<Int>]) {
        self.dash = dash
        dashStart = dash * CGFloat(slot)
        gapStart = dash * CGFloat(slotCount)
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
        let whole = 0...(polyline.pointCount - 1)
        strokeDashes(whole, start: dashStart, length: dash, clip: clip, zoomScale: zoomScale, in: context)

        let ranges = unpavedRanges.withLock { $0 }
        guard !ranges.isEmpty else { return }
        let start = gapStart + (Self.gapLength - Self.unpavedLength) / 2
        let outline = Self.unpavedOutline
        // 테두리를 조금 더 길고 굵게 먼저 긋고 그 위에 흰 토막을 얹는다.
        for (strokeColor, margin) in [(NSColor.black.withAlphaComponent(0.55), outline), (.white, 0)] {
            context.setStrokeColor(strokeColor.withAlphaComponent(strokeColor.alphaComponent * color.alphaComponent).cgColor)
            context.setLineWidth((lineWidth - outline * 2 + margin * 2) / zoomScale)
            for range in ranges {
                strokeDashes(
                    range.clamped(to: whole),
                    start: start - margin,
                    length: Self.unpavedLength + margin * 2,
                    clip: clip, zoomScale: zoomScale, in: context
                )
            }
        }
    }

    /// 화면 조각에 걸치는 부분만 긋는다. 어디서 시작하든 점선 무늬는 선 처음부터 이어진 것과 같다.
    /// - Parameters:
    ///   - start: 한 주기에서 토막이 시작하는 자리(pt).
    ///   - length: 토막의 길이(pt).
    private func strokeDashes(
        _ range: ClosedRange<Int>, start dashStart: CGFloat, length: CGFloat,
        clip: MKMapRect, zoomScale: MKZoomScale, in context: CGContext
    ) {
        let points = polyline.points()
        let scaledPeriod = period / zoomScale
        let lengths = [length / zoomScale, (period - length) / zoomScale]
        var isDrawing = false
        for index in range.lowerBound..<range.upperBound {
            let start = points[index], end = points[index + 1]
            let isVisible = min(start.x, end.x) <= clip.maxX && max(start.x, end.x) >= clip.minX
                && min(start.y, end.y) <= clip.maxY && max(start.y, end.y) >= clip.minY
            if isVisible {
                if !isDrawing {
                    isDrawing = true
                    let phase = ((period - dashStart) / zoomScale + CGFloat(cumulativeLengths[index]))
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
