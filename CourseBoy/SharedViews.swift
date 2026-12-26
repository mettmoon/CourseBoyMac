import SwiftUI
import AppKit
import Combine
import MapKit
import CourseBoyKit

// MARK: - 지도 좌표계 최근접 투영

/// 지도 위 화면 좌표(`screenPoint`)에서 트랙 폴리라인에 가장 가까운 점을 찾아
/// 세그먼트 시작 인덱스, 세그먼트 내 비율(0..1), 화면 거리(pt)를 리턴한다.
/// `breakAfter`에 든 인덱스 `i`의 점과 다음 점 사이(섹션 경계)는 이어진 선으로 보지 않는다.
func nearestProjectionOnMap(
    _ map: MKMapView,
    pts: [TrackPoint],
    to screenPoint: CGPoint,
    breakAfter: Set<Int> = []
) -> (segmentStartIndex: Int, fraction: Double, screenDistance: CGFloat)? {
    guard pts.count >= 2 else { return nil }
    var best: (segmentStartIndex: Int, fraction: Double, screenDistance: CGFloat)?

    for i in 0..<(pts.count - 1) {
        if breakAfter.contains(i) { continue }
        let a = pts[i]
        let b = pts[i + 1]
        let p1 = map.convert(CLLocationCoordinate2D(latitude: a.lat, longitude: a.lon), toPointTo: map)
        let p2 = map.convert(CLLocationCoordinate2D(latitude: b.lat, longitude: b.lon), toPointTo: map)

        let dx = p2.x - p1.x
        let dy = p2.y - p1.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { continue }

        let rawT = ((screenPoint.x - p1.x) * dx + (screenPoint.y - p1.y) * dy) / len2
        let t = min(max(rawT, 0), 1)
        let projected = CGPoint(x: p1.x + dx * t, y: p1.y + dy * t)
        let distance = hypot(screenPoint.x - projected.x, screenPoint.y - projected.y)

        if best == nil || distance < best!.screenDistance {
            best = (i, Double(t), distance)
        }
    }

    return best
}

/// 마우스 이벤트를 밑의 지도·annotation으로 그대로 흘려보내는 annotation view.
final class ClickThroughAnnotationView: MKAnnotationView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 지도 마커 이미지 (Hover / Pinned)

func makeHoverDotImage() -> NSImage {
    let size = NSSize(width: 12, height: 12)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.black.withAlphaComponent(0.28).setFill()
    NSBezierPath(ovalIn: NSRect(x: 1, y: 0, width: 10, height: 10)).fill()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 8, height: 8)).fill()
    NSColor.systemOrange.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 8, height: 8))
    ring.lineWidth = 1
    ring.stroke()
    image.unlockFocus()
    return image
}

/// 시작(S)·종료(F)·둘이 겹친 곳에 쓰는, 레이싱 체크 패턴 배경의 핀. 아래 꼭짓점이 좌표를 가리킨다.
/// - Parameter text: 무늬 위에 얹을 글자. nil이면 글자 없이 체크 무늬만 그린다(시작·종료가 겹친 곳).
func makeEndpointBadgeImage(text: String?) -> NSImage {
    let cell: CGFloat = 4
    let rows = 4
    let pointerHeight: CGFloat = 5
    let pointerHalfWidth: CGFloat = 4
    let font = NSFont.systemFont(ofSize: 10, weight: .black)
    let textSize = text.map { ($0 as NSString).size(withAttributes: [.font: font]) } ?? .zero
    // 체크 칸이 잘리지 않게 몸통 크기를 칸의 배수로 맞춘다.
    let bodyWidth = max(CGFloat(rows), ceil((textSize.width + 8) / cell)) * cell
    let bodyHeight = cell * CGFloat(rows)
    let size = NSSize(width: bodyWidth + 4, height: bodyHeight + pointerHeight + 3)

    return NSImage(size: size, flipped: false) { _ in
        let body = NSRect(x: 2, y: pointerHeight + 1, width: bodyWidth, height: bodyHeight)

        let pointer = NSBezierPath()
        pointer.move(to: NSPoint(x: body.midX, y: 0))
        pointer.line(to: NSPoint(x: body.midX - pointerHalfWidth, y: body.minY))
        pointer.line(to: NSPoint(x: body.midX + pointerHalfWidth, y: body.minY))
        pointer.close()
        NSColor.black.setFill()
        pointer.fill()

        let outline = NSBezierPath(roundedRect: body, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        NSColor.white.setFill()
        body.fill()
        NSColor.black.setFill()
        for row in 0..<rows {
            for column in 0..<Int(bodyWidth / cell) where (row + column).isMultiple(of: 2) {
                NSRect(x: body.minX + CGFloat(column) * cell, y: body.minY + CGFloat(row) * cell,
                       width: cell, height: cell).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.setStroke()
        outline.lineWidth = 1.5
        outline.stroke()

        guard let text else { return true }
        // 흑백 칸 위에서도 읽히도록 흰 테두리를 먼저 두르고 그 위에 빨간 글자를 얹는다.
        let origin = NSPoint(x: body.midX - textSize.width / 2, y: body.midY - textSize.height / 2)
        let halo: [NSAttributedString.Key: Any] = [
            .font: font, .strokeColor: NSColor.white, .strokeWidth: 22,
        ]
        (text as NSString).draw(at: origin, withAttributes: halo)
        (text as NSString).draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.systemRed])
        return true
    }
}

func makePinnedDotImage() -> NSImage {
    let size = NSSize(width: 18, height: 18)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.black.withAlphaComponent(0.32).setFill()
    NSBezierPath(ovalIn: NSRect(x: 1, y: 0, width: 16, height: 16)).fill()
    NSColor.systemYellow.withAlphaComponent(0.35).setFill()
    NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 16, height: 16)).fill()
    NSColor.systemYellow.setFill()
    NSBezierPath(ovalIn: NSRect(x: 5, y: 5, width: 8, height: 8)).fill()
    NSColor.black.withAlphaComponent(0.75).setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 5, y: 5, width: 8, height: 8))
    ring.lineWidth = 1.3
    ring.stroke()
    image.unlockFocus()
    return image
}

// MARK: - 공통 헬퍼

/// 큐시트 좌표와 저장된 코스 누적거리를 함께 사용한다.
/// 왕복 경로에서 같은 좌표가 여러 번 나와도 올바른 통과 지점을 유지한다.
func cueTrackIndex(_ cue: CourseCuePoint, in trackPoints: [TrackPoint]) -> Int? {
    guard let first = trackPoints.first else { return nil }
    if cue.distanceMeters > 0 {
        return Geo.nearestIndex(
            trackPoints,
            lat: cue.lat,
            lon: cue.lon,
            distanceKm: cue.distanceMeters / 1_000
        )
    }

    // 이전 CSB처럼 누적거리가 없던 데이터는 좌표를 호환 경로로 사용한다.
    let firstPointError = Geo.haversineKm(first.lat, first.lon, cue.lat, cue.lon)
    if cue.distanceMeters == 0, firstPointError <= 0.05 { return 0 }
    return Geo.nearestIndex(trackPoints, lat: cue.lat, lon: cue.lon)
}

func categoryLabel(_ cat: String?) -> String {
    guard let cat else { return "—" }
    return cat == "HC" ? "HC" : "Cat \(cat)"
}

func trackPoints(for segment: SegmentInfo) -> [TrackPoint] {
    guard let coords = segment.coordinates, !coords.isEmpty else { return [] }
    let elevs = segment.elevations
    let dists = segment.distances
    return coords.enumerated().map { i, c in
        let lat  = c.count >= 1 ? c[0] : 0
        let lon  = c.count >= 2 ? c[1] : 0
        let ele  = (elevs != nil && i < elevs!.count) ? elevs![i] : nil
        let cumKm = (dists != nil && i < dists!.count) ? dists![i] / 1000.0 : 0
        return TrackPoint(lat: lat, lon: lon, ele: ele, time: nil, cumKm: cumKm)
    }
}

// MARK: - Inspector Controls

struct InspectorToggleButton: View {
    @Binding var isPresented: Bool

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label("인스펙터", systemImage: "sidebar.trailing")
                .symbolVariant(isPresented ? .fill : .none)
        }
        .help(isPresented ? "우측 패널 숨기기" : "우측 패널 보기")
        .keyboardShortcut("0", modifiers: [.command, .option])
    }
}

// MARK: - 경로 hover 정보

struct RouteHoverInfo: Equatable, Sendable {
    var trackIndex: Int
    var lat: Double
    var lon: Double
    var distanceKm: Double
    var elevationMeters: Double?
    var gradePercent: Double?
    var directionDegrees: Double
    var directionLabel: String
}

func routeHoverInfo(
    trackPoints: [TrackPoint],
    segmentStartIndex: Int,
    fraction: Double
) -> RouteHoverInfo? {
    guard trackPoints.count >= 2 else { return nil }
    let startIndex = min(max(segmentStartIndex, 0), trackPoints.count - 2)
    let endIndex = startIndex + 1
    let a = trackPoints[startIndex]
    let b = trackPoints[endIndex]
    let t = min(max(fraction, 0), 1)
    let lat = a.lat + (b.lat - a.lat) * t
    let lon = a.lon + (b.lon - a.lon) * t
    let distanceKm = a.cumKm + (b.cumKm - a.cumKm) * t
    let elevation: Double?
    if let ae = a.ele, let be = b.ele {
        elevation = ae + (be - ae) * t
    } else {
        elevation = a.ele ?? b.ele
    }
    let grade: Double?
    if let ae = a.ele, let be = b.ele {
        let distanceMeters = abs(b.cumKm - a.cumKm) * 1000
        grade = distanceMeters > 0 ? (be - ae) / distanceMeters * 100 : nil
    } else {
        grade = nil
    }
    let degrees = bearingDegrees(from: a, to: b)
    return RouteHoverInfo(
        trackIndex: t < 0.5 ? startIndex : endIndex,
        lat: lat,
        lon: lon,
        distanceKm: distanceKm,
        elevationMeters: elevation,
        gradePercent: grade,
        directionDegrees: degrees,
        directionLabel: directionLabel(for: degrees)
    )
}

func routeHoverInfo(trackPoints: [TrackPoint], nearestToDistanceKm km: Double) -> RouteHoverInfo? {
    guard trackPoints.count >= 2 else { return nil }
    let firstKm = trackPoints.first!.cumKm
    let lastKm = trackPoints.last!.cumKm
    let clampedKm = min(max(km, firstKm), lastKm)

    // trackPoints 는 cumKm 오름차순이므로 binary search 로 구간을 찾는다.
    // 예전에는 hover 이벤트마다 O(n) 선형 탐색이라 5k+ 포인트에서 CPU 를
    // 태웠다.
    var lo = 0
    var hi = trackPoints.count - 1
    while lo + 1 < hi {
        let mid = (lo + hi) / 2
        if trackPoints[mid].cumKm <= clampedKm {
            lo = mid
        } else {
            hi = mid
        }
    }
    let a = trackPoints[lo]
    let b = trackPoints[hi]
    let span = b.cumKm - a.cumKm
    let fraction = span == 0 ? 0 : (clampedKm - a.cumKm) / span
    return routeHoverInfo(trackPoints: trackPoints, segmentStartIndex: lo, fraction: fraction)
}

/// 거리 표시의 공통 형식. 1km 미만은 `850 m`, 그 이상은 `12.34 km`.
func formatRouteDistance(_ km: Double) -> String {
    // 반올림하면 1000 m가 되는 값은 km로 적는다.
    let meters = (km * 1000).rounded()
    return meters < 1000 ? String(format: "%.0f m", meters) : String(format: "%.2f km", km)
}

/// 일정한 간격으로 놓는 눈금의 거리. `500 m`, `1.5 km`, `20 km`처럼 필요 없는 소수점은 뺀다.
func formatDistanceTick(_ km: Double) -> String {
    let meters = (km * 1000).rounded()
    if meters < 1000 { return String(format: "%.0f m", meters) }
    let tenths = (km * 10).rounded()
    return tenths.truncatingRemainder(dividingBy: 10) == 0
        ? String(format: "%.0f km", tenths / 10)
        : String(format: "%.1f km", tenths / 10)
}

// MARK: - 구간 선택

/// 고도 그래프나 큐시트에서 선택한 누적 거리 구간(km).
/// `startKm` ≤ `endKm` 으로 정규화해 사용한다.
struct ChartRangeSelection: Equatable, Sendable {
    var startKm: Double
    var endKm: Double
    /// 사용자가 드래그를 끝냈는지 여부. 드래그 중에는 false.
    var isDragging: Bool

    var lowerKm: Double { min(startKm, endKm) }
    var upperKm: Double { max(startKm, endKm) }
    var lengthKm: Double { upperKm - lowerKm }
}

/// 선택 구간의 통계 (거리/고도/경사).
struct RouteRangeStats: Equatable {
    var startKm: Double
    var endKm: Double
    var lengthKm: Double
    var startEle: Double?
    var endEle: Double?
    var minEle: Double?
    var maxEle: Double?
    var ascentMeters: Double
    var descentMeters: Double
    var averageGradePercent: Double?
}

struct RouteElevationProgressStats: Equatable {
    var ascentFromStart: Double
    var descentFromStart: Double
    var ascentToEnd: Double
    var descentToEnd: Double
}

/// 트랙 전체의 상승/하강 누적값을 한 번 계산해 임의 지점의 시작/잔여 고도를 빠르게 조회한다.
struct RouteElevationProgress: Equatable {
    private var cumulativeAscent: [Double]
    private var cumulativeDescent: [Double]
    private var elevationPairCounts: [Int]

    init(trackPoints pts: [TrackPoint]) {
        guard !pts.isEmpty else {
            cumulativeAscent = []
            cumulativeDescent = []
            elevationPairCounts = []
            return
        }

        cumulativeAscent = Array(repeating: 0, count: pts.count)
        cumulativeDescent = Array(repeating: 0, count: pts.count)
        elevationPairCounts = Array(repeating: 0, count: pts.count)

        guard pts.count > 1 else { return }
        for i in 1..<pts.count {
            cumulativeAscent[i] = cumulativeAscent[i - 1]
            cumulativeDescent[i] = cumulativeDescent[i - 1]
            elevationPairCounts[i] = elevationPairCounts[i - 1]

            guard let prevEle = pts[i - 1].ele, let currEle = pts[i].ele else { continue }
            elevationPairCounts[i] += 1
            let diff = currEle - prevEle
            if diff > 0 {
                cumulativeAscent[i] += diff
            } else {
                cumulativeDescent[i] += -diff
            }
        }
    }

    var hasElevationData: Bool {
        (elevationPairCounts.last ?? 0) > 0
    }

    func stats(at index: Int?) -> RouteElevationProgressStats? {
        guard hasElevationData, let index, !cumulativeAscent.isEmpty else { return nil }
        let i = min(max(index, 0), cumulativeAscent.count - 1)
        let totalAscent = cumulativeAscent.last ?? 0
        let totalDescent = cumulativeDescent.last ?? 0
        return RouteElevationProgressStats(
            ascentFromStart: cumulativeAscent[i],
            descentFromStart: cumulativeDescent[i],
            ascentToEnd: max(0, totalAscent - cumulativeAscent[i]),
            descentToEnd: max(0, totalDescent - cumulativeDescent[i])
        )
    }
}

func routeRangeStats(trackPoints pts: [TrackPoint], range: ChartRangeSelection) -> RouteRangeStats? {
    guard pts.count >= 2 else { return nil }
    let lo = range.lowerKm
    let hi = range.upperKm
    guard hi > lo else { return nil }

    let startInfo = routeHoverInfo(trackPoints: pts, nearestToDistanceKm: lo)
    let endInfo = routeHoverInfo(trackPoints: pts, nearestToDistanceKm: hi)
    let startEle = startInfo?.elevationMeters
    let endEle = endInfo?.elevationMeters

    var minEle: Double? = startEle
    var maxEle: Double? = startEle
    var ascent: Double = 0
    var descent: Double = 0

    var prevEle: Double? = startEle
    if let s = startEle {
        minEle = s
        maxEle = s
    }

    for tp in pts where tp.cumKm >= lo && tp.cumKm <= hi {
        if let e = tp.ele {
            if let mn = minEle { minEle = min(mn, e) } else { minEle = e }
            if let mx = maxEle { maxEle = max(mx, e) } else { maxEle = e }
            if let p = prevEle {
                let d = e - p
                if d > 0 { ascent += d } else { descent += -d }
            }
            prevEle = e
        }
    }
    if let e = endEle {
        if let mn = minEle { minEle = min(mn, e) } else { minEle = e }
        if let mx = maxEle { maxEle = max(mx, e) } else { maxEle = e }
        if let p = prevEle {
            let d = e - p
            if d > 0 { ascent += d } else { descent += -d }
        }
    }

    let length = hi - lo
    let avgGrade: Double? = {
        guard let s = startEle, let e = endEle, length > 0 else { return nil }
        return (e - s) / (length * 1000) * 100
    }()

    return RouteRangeStats(
        startKm: lo,
        endKm: hi,
        lengthKm: length,
        startEle: startEle,
        endEle: endEle,
        minEle: minEle,
        maxEle: maxEle,
        ascentMeters: ascent,
        descentMeters: descent,
        averageGradePercent: avgGrade
    )
}

/// 트랙포인트에서 누적 거리(km)에 해당하는 좌표를 보간으로 계산.
func interpolateTrackPoint(in pts: [TrackPoint], atDistanceKm km: Double) -> (lat: Double, lon: Double, ele: Double?)? {
    guard let info = routeHoverInfo(trackPoints: pts, nearestToDistanceKm: km) else { return nil }
    return (info.lat, info.lon, info.elevationMeters)
}

/// 드래그 구간에 해당하는 트랙포인트 부분 배열(시작/끝은 보간점 포함).
func trackPointsInRange(_ pts: [TrackPoint], range: ChartRangeSelection) -> [TrackPoint] {
    guard pts.count >= 2 else { return [] }
    let lo = range.lowerKm
    let hi = range.upperKm
    guard hi > lo else { return [] }

    var result: [TrackPoint] = []
    if let s = interpolateTrackPoint(in: pts, atDistanceKm: lo) {
        result.append(TrackPoint(lat: s.lat, lon: s.lon, ele: s.ele, time: nil, cumKm: lo))
    }
    for tp in pts where tp.cumKm > lo && tp.cumKm < hi {
        result.append(tp)
    }
    if let e = interpolateTrackPoint(in: pts, atDistanceKm: hi) {
        result.append(TrackPoint(lat: e.lat, lon: e.lon, ele: e.ele, time: nil, cumKm: hi))
    }
    return result
}

func formatRouteElevation(_ meters: Double?) -> String {
    guard let meters else { return "—" }
    return String(format: "%.0f m", meters)
}

func formatRouteGrade(_ percent: Double?) -> String {
    guard let percent else { return "—" }
    return String(format: "%+.1f%%", percent)
}

func formatRouteDirection(_ info: RouteHoverInfo) -> String {
    "\(info.directionLabel) \(Int(info.directionDegrees.rounded()) % 360)°"
}

private func bearingDegrees(from a: TrackPoint, to b: TrackPoint) -> Double {
    let lat1 = a.lat * .pi / 180
    let lat2 = b.lat * .pi / 180
    let lonDelta = (b.lon - a.lon) * .pi / 180
    let y = sin(lonDelta) * cos(lat2)
    let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(lonDelta)
    return fmod(atan2(y, x) * 180 / .pi + 360, 360)
}

private func directionLabel(for degrees: Double) -> String {
    let labels = ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"]
    let index = Int((degrees + 22.5) / 45.0) % labels.count
    return labels[index]
}

// MARK: - ESC 키 처리

extension View {
    /// 윈도우 안에서 ESC 키를 눌렀을 때 `action`을 실행한다.
    /// `isEnabled`가 false면 단축키가 비활성화되어 ESC가 다른 뷰(시트·텍스트 필드 등)로 그대로 전달된다.
    func onEscapeKey(isEnabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        background {
            Button("", action: action)
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!isEnabled)
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - 큐시트 표시

/// 지도와 고도 그래프에 큐시트 표시를 그릴지 정하는 앱 설정. 코스 화면이 쓰며, 둘을 따로 켜고 끈다.
enum CuesheetDisplay {
    static let showsOnMapStorageKey = "cuesheet.showsOnMap"
    static let showsOnElevationStorageKey = "cuesheet.showsOnElevation"

    /// 지도 위 큐 마커의 크기. 설정에서 바꾼다.
    static let markerScaleStorageKey = "cuesheet.markerScale"
    static let defaultMarkerScale = 1.0
    static let markerScaleRange = 0.6 ... 2.0

    static var markerScale: Double {
        let stored = UserDefaults.standard.object(forKey: markerScaleStorageKey) as? Double ?? defaultMarkerScale
        return min(max(stored, markerScaleRange.lowerBound), markerScaleRange.upperBound)
    }
}

/// 설정의 크기에 맞춰 키우거나 줄이는 큐 마커. 핀 끝이 가리키는 자리는 그대로 두고 풍선만 바꾼다.
/// 마커 아래의 이름은 지도가 따로 그리므로 크기가 바뀌지 않는다.
final class CueMarkerAnnotationView: MKMarkerAnnotationView {
    private var settingsObserver: AnyCancellable?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        // 설정에서 크기를 바꾸면 바로 다시 맞춘다.
        settingsObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.needsLayout = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let scale = CGFloat(CuesheetDisplay.markerScale)
        // 좌표가 놓이는 점(핀 끝)을 중심으로 풍선을 키운다.
        let anchor = CGPoint(x: bounds.midX - centerOffset.x, y: bounds.midY - centerOffset.y)
        var transform = CATransform3DMakeTranslation(anchor.x, anchor.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -anchor.x, -anchor.y, 0)
        layer?.sublayerTransform = transform
    }
}

/// 큐시트 표시를 켜고 끄는 버튼. 지도 위와 고도 그래프 툴바에 하나씩 둔다. 큐시트 목록은 그대로 둔다.
struct CuesheetVisibilityButton: View {
    enum Target {
        case map, elevation

        var storageKey: String {
            switch self {
            case .map: CuesheetDisplay.showsOnMapStorageKey
            case .elevation: CuesheetDisplay.showsOnElevationStorageKey
            }
        }

        var name: String {
            switch self {
            case .map: "지도"
            case .elevation: "고도 그래프"
            }
        }
    }

    let target: Target
    @AppStorage private var showsCuesheet: Bool

    init(target: Target) {
        self.target = target
        _showsCuesheet = AppStorage(wrappedValue: true, target.storageKey)
    }

    var body: some View {
        let helpText = showsCuesheet ? "\(target.name)에서 큐시트 가리기" : "\(target.name)에 큐시트 보이기"
        switch target {
        case .map:
            // 옆의 지도 종류 버튼과 같은 모양으로 둔다.
            Button {
                showsCuesheet.toggle()
            } label: {
                Image(systemName: showsCuesheet ? "mappin" : "mappin.slash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(showsCuesheet ? .primary : .secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )
            .help(helpText)
            .accessibilityLabel(helpText)
        case .elevation:
            Button {
                showsCuesheet.toggle()
            } label: {
                Image(systemName: showsCuesheet ? "mappin" : "mappin.slash")
                    .foregroundStyle(showsCuesheet ? .secondary : .tertiary)
            }
            .help(helpText)
            .accessibilityLabel(helpText)
        }
    }
}
