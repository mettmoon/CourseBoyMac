import Foundation
import CourseBoyKit

/// 내보낼 때 트랙 포인트를 얼마나 덜어낼지.
enum CourseExportDensity: String, CaseIterable, Sendable {
    case original
    case fine
    case standard
    case coarse

    var label: String {
        switch self {
        case .original: return "원본"
        case .fine: return "세밀"
        case .standard: return "표준"
        case .coarse: return "옅게"
        }
    }

    /// 원본이면 nil. 하나도 덜어내지 않는다.
    var tolerance: CourseTrackSimplifier.Tolerance? {
        switch self {
        case .original: return nil
        case .fine: return .init(horizontalMeters: 1, elevationMeters: 0.5, maxGapMeters: 200)
        case .standard: return .init(horizontalMeters: 2, elevationMeters: 1, maxGapMeters: 300)
        case .coarse: return .init(horizontalMeters: 5, elevationMeters: 2, maxGapMeters: 500)
        }
    }
}

/// 저장 패널에서 고른 포인트 밀도.
struct CourseExportSimplification: Equatable, Sendable {
    var density: CourseExportDensity = .standard
    /// 비포장 구간에만 따로 쓸 밀도. nil이면 `density`를 그대로 쓴다.
    var unpavedDensity: CourseExportDensity?

    static let original = CourseExportSimplification(density: .original, unpavedDensity: nil)
}

/// 직선에 가까운 구간의 점은 덜어내고 굽거나 경사가 바뀌는 곳의 점은 남긴다(Douglas–Peucker).
/// 남긴 점의 좌표·고도·누적거리는 원본 그대로여서 TCX의 코스 길이는 변하지 않는다.
enum CourseTrackSimplifier {
    struct Tolerance: Equatable, Sendable {
        /// 덜어낸 점이 남은 선에서 옆으로 벗어나도 되는 거리.
        var horizontalMeters: Double
        /// 덜어낸 점의 고도가 남은 두 점을 이은 경사에서 벗어나도 되는 높이.
        var elevationMeters: Double
        /// 곧은 길에서도 이 거리마다 점을 하나는 남긴다.
        var maxGapMeters: Double
    }

    /// - Parameters:
    ///   - tracks: 섹션별 트랙. `cumKm`은 코스 처음부터의 누적거리다.
    ///   - cuePoints: 큐가 놓인 트랙 포인트는 항상 남긴다.
    ///   - unpavedRangesKm: 비포장 구간(코스 누적거리). 노면 정보가 없으면 비운다.
    static func simplify(
        tracks: [[TrackPoint]],
        cuePoints: [CourseCuePoint],
        unpavedRangesKm: [ClosedRange<Double>] = [],
        options: CourseExportSimplification
    ) -> [[TrackPoint]] {
        let paved = options.density.tolerance
        let unpaved = unpavedRangesKm.isEmpty ? paved : (options.unpavedDensity ?? options.density).tolerance
        guard paved != nil || unpaved != nil else { return tracks }

        // 큐는 내보낼 때와 같은 방법으로 이어 붙인 트랙에서 찾아 섹션 안 번호로 바꾼다.
        let flat = tracks.flatMap { $0 }
        let cueIndices = Set(cuePoints.compactMap { cueTrackIndex($0, in: flat) })
        let ranges = unpavedRangesKm.sorted { $0.lowerBound < $1.lowerBound }

        var result: [[TrackPoint]] = []
        result.reserveCapacity(tracks.count)
        var offset = 0
        for points in tracks {
            defer { offset += points.count }
            guard points.count > 2 else {
                result.append(points)
                continue
            }
            let isUnpaved = unpavedFlags(for: points, in: ranges)
            var anchors: Set<Int> = [0, points.count - 1]
            for index in points.indices {
                if cueIndices.contains(offset + index) { anchors.insert(index) }
                // 노면이 바뀌는 점. 구간마다 다른 허용 오차를 쓰므로 경계는 남긴다.
                if index > 0, isUnpaved[index] != isUnpaved[index - 1] { anchors.insert(index) }
            }

            let projected = project(points)
            var keep = [Bool](repeating: false, count: points.count)
            let sortedAnchors = anchors.sorted()
            for index in sortedAnchors { keep[index] = true }
            for (start, end) in zip(sortedAnchors, sortedAnchors.dropFirst()) {
                guard let tolerance = isUnpaved[start] ? unpaved : paved else {
                    for index in start...end { keep[index] = true }
                    continue
                }
                markKept(in: points, projected: projected, from: start, to: end, tolerance: tolerance, keep: &keep)
            }
            result.append(points.indices.filter { keep[$0] }.map { points[$0] })
        }
        return result
    }

    // MARK: - 내부

    private static func unpavedFlags(for points: [TrackPoint], in ranges: [ClosedRange<Double>]) -> [Bool] {
        guard !ranges.isEmpty else { return [Bool](repeating: false, count: points.count) }
        var rangeIndex = 0
        return points.map { point in
            while rangeIndex < ranges.count, ranges[rangeIndex].upperBound < point.cumKm { rangeIndex += 1 }
            return rangeIndex < ranges.count && ranges[rangeIndex].contains(point.cumKm)
        }
    }

    /// 섹션 첫 점을 원점으로 한 평면 좌표(m). 섹션 하나의 범위에서는 왜곡이 허용 오차보다 훨씬 작다.
    private static func project(_ points: [TrackPoint]) -> [(x: Double, y: Double)] {
        let earthRadius = 6_371_000.0
        let originLat = points[0].lat * .pi / 180
        let originLon = points[0].lon * .pi / 180
        let scale = cos(originLat)
        return points.map { point in
            (
                x: (point.lon * .pi / 180 - originLon) * scale * earthRadius,
                y: (point.lat * .pi / 180 - originLat) * earthRadius
            )
        }
    }

    private static func markKept(
        in points: [TrackPoint],
        projected: [(x: Double, y: Double)],
        from start: Int,
        to end: Int,
        tolerance: Tolerance,
        keep: inout [Bool]
    ) {
        var stack = [(start, end)]
        while let (a, b) = stack.popLast() {
            guard b - a >= 2 else { continue }
            let (ax, ay) = projected[a]
            let dx = projected[b].x - ax
            let dy = projected[b].y - ay
            let lengthSquared = dx * dx + dy * dy
            let spanMeters = (points[b].cumKm - points[a].cumKm) * 1000

            var worstScore = 0.0
            var worstIndex = -1
            for index in (a + 1)..<b {
                let px = projected[index].x - ax
                let py = projected[index].y - ay
                let horizontal: Double
                if lengthSquared > 0 {
                    let t = min(1, max(0, (px * dx + py * dy) / lengthSquared))
                    horizontal = hypot(px - t * dx, py - t * dy)
                } else {
                    horizontal = hypot(px, py)
                }
                var score = horizontal / tolerance.horizontalMeters
                if let ele = points[index].ele, let startEle = points[a].ele, let endEle = points[b].ele {
                    let fraction = spanMeters > 0 ? (points[index].cumKm - points[a].cumKm) * 1000 / spanMeters : 0
                    let vertical = abs(ele - (startEle + fraction * (endEle - startEle)))
                    score = max(score, vertical / tolerance.elevationMeters)
                } else if points[index].ele != nil {
                    // 양 끝에 고도가 없으면 고도가 있는 점을 덜어낼 근거가 없다.
                    score = .infinity
                }
                if score > worstScore {
                    worstScore = score
                    worstIndex = index
                }
            }

            var split: Int?
            if worstScore > 1 {
                split = worstIndex
            } else if spanMeters > tolerance.maxGapMeters {
                // 다 덜어내도 되는 곧은 길: 거리로 가운데에 가장 가까운 점을 남긴다.
                let middleKm = (points[a].cumKm + points[b].cumKm) / 2
                split = ((a + 1)..<b).min { abs(points[$0].cumKm - middleKm) < abs(points[$1].cumKm - middleKm) }
            }
            if let split {
                keep[split] = true
                stack.append((a, split))
                stack.append((split, b))
            }
        }
    }
}
