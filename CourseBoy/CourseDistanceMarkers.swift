import AppKit
import Combine
import CourseBoyKit
import MapKit

/// 코스를 따라 일정한 간격으로 놓는 거리 표시. 큐가 아니라 화면에만 그리며 저장·내보내기에 들어가지 않는다.
final class DistanceMarkerAnnotation: MKPointAnnotation {
    let distanceKm: Double

    init(distanceKm: Double, coordinate: CLLocationCoordinate2D) {
        self.distanceKm = distanceKm
        super.init()
        self.coordinate = coordinate
    }
}

/// 거리 표시의 크기. 설정에서 바꾸며 글자와 테두리가 함께 커지고 작아진다.
enum DistanceMarkerStyle {
    static let scaleStorageKey = "distanceMarker.scale"
    static let defaultScale = 1.0
    static let scaleRange = 0.6 ... 2.0

    static var scale: Double {
        let stored = UserDefaults.standard.object(forKey: scaleStorageKey) as? Double ?? defaultScale
        return min(max(stored, scaleRange.lowerBound), scaleRange.upperBound)
    }
}

/// 지도 배율에 맞는 간격으로 거리 표시를 놓는다. 확대하면 촘촘하게, 축소하면 큰 단위로 바꾼다.
@MainActor
final class DistanceMarkerController {
    private static let intervalsKm: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500]
    /// 이웃한 표시가 경로를 따라 최소한 이만큼(pt) 떨어지는 간격을 고른다.
    private static let minimumSpacing = 80.0

    typealias Position = (km: Double, coordinate: CLLocationCoordinate2D)

    private var trackPoints: [TrackPoint] = []
    private var markers: [DistanceMarkerAnnotation] = []
    private var intervalKm: Double?
    /// 지금 간격으로 놓을 코스 전체의 지점들.
    private var positions: [Position] = []
    /// 표시를 만들어 둔 범위. 화면이 이 안에서 움직이는 동안에는 다시 만들지 않는다.
    private var loadedRect = MKMapRect.null
    /// 지금 놓인 표시를 그린 크기.
    private var scale = DistanceMarkerStyle.scale
    private weak var map: MKMapView?
    private var settingsObserver: AnyCancellable?

    init() {
        // 설정에서 크기를 바꾸면 지도를 움직이지 않아도 바로 다시 그린다.
        settingsObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let map = self.map, self.scale != DistanceMarkerStyle.scale else { return }
                    self.update(in: map)
                }
            }
    }

    /// 표시가 커지면 겹치지 않게 간격도 넓힌다. 작게 해도 더 촘촘해지지는 않는다.
    static func intervalKm(pointsPerKm: Double, scale: Double = 1) -> Double {
        let spacing = minimumSpacing * max(1, scale)
        return intervalsKm.first { $0 * pointsPerKm >= spacing } ?? intervalsKm[intervalsKm.count - 1]
    }

    /// 코스 누적 거리가 `intervalKm`의 배수인 지점들. 시작점과 종료점은 S·F 핀이 있으므로 뺀다.
    static func positions(
        in trackPoints: [TrackPoint], intervalKm: Double
    ) -> [Position] {
        guard intervalKm > 0, let totalKm = trackPoints.last?.cumKm else { return [] }
        var result: [Position] = []
        var step = 1
        for (a, b) in zip(trackPoints, trackPoints.dropFirst()) {
            // 섹션이 바뀌는 곳은 두 점의 누적 거리가 같아 건너뛴다.
            while b.cumKm > a.cumKm, Double(step) * intervalKm <= b.cumKm {
                let km = Double(step) * intervalKm
                guard km < totalKm else { return result }
                let t = max(0, (km - a.cumKm) / (b.cumKm - a.cumKm))
                result.append((km, CLLocationCoordinate2D(
                    latitude: a.lat + (b.lat - a.lat) * t,
                    longitude: a.lon + (b.lon - a.lon) * t
                )))
                step += 1
            }
        }
        return result
    }

    /// 되돌아오거나 굽이진 길에서 앞선 표시와 겹치는 지점을 뺀다.
    /// 실제 거리로 판단하므로 같은 간격에서는 화면을 움직여도 남는 표시가 바뀌지 않는다.
    static func thinned(_ positions: [Position], intervalKm: Double) -> [Position] {
        struct Cell: Hashable { var x: Int; var y: Int }
        guard let first = positions.first else { return [] }
        let minimumGap = intervalKm * 1000 * 0.5 * MKMapPointsPerMeterAtLatitude(first.coordinate.latitude)
        var grid: [Cell: [MKMapPoint]] = [:]
        return positions.filter { position in
            let point = MKMapPoint(position.coordinate)
            let cell = Cell(x: Int(point.x / minimumGap), y: Int(point.y / minimumGap))
            for x in cell.x - 1 ... cell.x + 1 {
                for y in cell.y - 1 ... cell.y + 1 {
                    let near = grid[Cell(x: x, y: y)] ?? []
                    if near.contains(where: { hypot($0.x - point.x, $0.y - point.y) < minimumGap }) { return false }
                }
            }
            grid[cell, default: []].append(point)
            return true
        }
    }

    /// 코스가 바뀌면 모두 새로 놓는다.
    func setTrack(_ trackPoints: [TrackPoint], in map: MKMapView) {
        self.trackPoints = trackPoints
        map.removeAnnotations(markers)
        markers = []
        intervalKm = nil
        update(in: map)
    }

    /// 지도가 움직이거나 배율이 바뀔 때마다 부른다. 간격과 범위가 그대로면 아무것도 하지 않는다.
    func update(in map: MKMapView) {
        self.map = map
        guard trackPoints.count >= 2, let pointsPerKm = Self.pointsPerKm(in: map) else { return }
        let newScale = DistanceMarkerStyle.scale
        if newScale != scale {
            scale = newScale
            // 남는 표시는 뷰가 그대로라 그림만 바꿔 준다.
            for marker in markers {
                map.view(for: marker)?.image = makeDistanceMarkerImage(
                    text: formatDistanceTick(marker.distanceKm), scale: newScale
                )
            }
        }
        let interval = Self.intervalKm(pointsPerKm: pointsPerKm, scale: scale)
        let visible = map.visibleMapRect
        guard interval != intervalKm || !loadedRect.contains(visible) else { return }

        if interval != intervalKm {
            intervalKm = interval
            positions = Self.thinned(
                Self.positions(in: trackPoints, intervalKm: interval), intervalKm: interval
            )
        }
        loadedRect = visible.insetBy(dx: -visible.width / 2, dy: -visible.height / 2)

        // 간격이 바뀌어도 자리가 같은 표시는 남겨 깜빡이지 않게 한다.
        var stale = Dictionary(uniqueKeysWithValues: markers.map { (Self.key($0.distanceKm), $0) })
        var kept: [DistanceMarkerAnnotation] = []
        var added: [DistanceMarkerAnnotation] = []
        for position in positions where loadedRect.contains(MKMapPoint(position.coordinate)) {
            if let marker = stale.removeValue(forKey: Self.key(position.km)) {
                kept.append(marker)
            } else {
                added.append(DistanceMarkerAnnotation(distanceKm: position.km, coordinate: position.coordinate))
            }
        }
        map.removeAnnotations(Array(stale.values))
        map.addAnnotations(added)
        markers = kept + added
    }

    private static func key(_ km: Double) -> Int { Int((km * 1000).rounded()) }

    /// 화면 가운데에서 잰 1km의 길이(pt). 지도를 돌려도 맞도록 화면 좌표로 잰다.
    private static func pointsPerKm(in map: MKMapView) -> Double? {
        guard map.bounds.width > 50, map.bounds.height > 50 else { return nil }
        let center = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
        let from = map.convert(center, toCoordinateFrom: map)
        let to = map.convert(CGPoint(x: center.x + 20, y: center.y), toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(from), CLLocationCoordinate2DIsValid(to) else { return nil }
        let km = MKMapPoint(from).distance(to: MKMapPoint(to)) / 1000
        return km > 0 ? 20 / km : nil
    }
}

/// 거리 표시의 뷰. 거리 표시가 아닌 annotation이면 nil.
func distanceMarkerAnnotationView(for annotation: MKAnnotation, in map: MKMapView) -> MKAnnotationView? {
    guard let marker = annotation as? DistanceMarkerAnnotation else { return nil }
    let identifier = "distanceMarker"
    let view = map.dequeueReusableAnnotationView(withIdentifier: identifier)
        ?? ClickThroughAnnotationView(annotation: annotation, reuseIdentifier: identifier)
    view.annotation = annotation
    view.image = makeDistanceMarkerImage(
        text: formatDistanceTick(marker.distanceKm), scale: DistanceMarkerStyle.scale
    )
    view.centerOffset = .zero
    view.canShowCallout = false
    view.isEnabled = false
    // MapKit이 겹친다고 숨긴 표시는 배율이 바뀐 뒤에도 돌아오지 않을 때가 있어 자동 숨김을 쓰지 않는다.
    // 거리 표시끼리는 `thinned`가 솎아 내고, 큐·경유지·S·F 핀은 거리 표시 위에 그린다.
    view.displayPriority = .required
    view.zPriority = .min
    return view
}

func makeDistanceMarkerImage(text: String, scale: Double) -> NSImage {
    let scale = CGFloat(scale)
    let string = NSAttributedString(string: text, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10 * scale, weight: .semibold),
        .foregroundColor: NSColor.black.withAlphaComponent(0.8),
    ])
    let textSize = string.size()
    let size = NSSize(width: ceil(textSize.width + 10 * scale), height: ceil(textSize.height + 4 * scale))
    return NSImage(size: size, flipped: false) { rect in
        let path = NSBezierPath(
            roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
            xRadius: (rect.height - 1) / 2, yRadius: (rect.height - 1) / 2
        )
        NSColor.white.withAlphaComponent(0.92).setFill()
        path.fill()
        NSColor.black.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1
        path.stroke()
        string.draw(at: CGPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2))
        return true
    }
}
