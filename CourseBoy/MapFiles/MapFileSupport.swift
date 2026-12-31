import SwiftUI
import MapKit
import CourseBoyKit
import CourseBoyMapFile

// 사용자 지도 파일(Garmin IMG)을 macOS 화면에 붙이는 데 쓰는 것들.
// 파일 읽기·노면 분석·타일 그리기는 CourseBoyMapFile 패키지에 있고, 여기는 화면 쪽만 둔다.
// 동작은 모바일 앱과 같다(CourseBoyMobile/docs/map-surface-info.md).

extension MapFileError {
    var message: String {
        switch self {
        case .notGarminImage: return "Garmin IMG 지도 파일이 아닙니다."
        case .locked: return "기기에 잠긴 지도라 읽을 수 없습니다."
        case .unreadable: return "지도 파일을 읽지 못했습니다."
        case .alreadyAdded: return "이미 추가한 지도 파일입니다."
        }
    }
}

extension CourseSurfacePoint {
    init(_ point: TrackPoint) {
        self.init(lat: point.lat, lon: point.lon, cumKm: point.cumKm)
    }
}

/// 프로젝트 화면이 그릴 노면 정보의 상태. 노면 소스를 고르지 않았으면 이 값 자체가 nil이다.
enum CourseSurfaceStatus: Equatable {
    case loading
    case ready(CourseSurfaceAnalysis)
    /// 지도 파일을 찾을 수 없거나 읽지 못했다.
    case unavailable

    var analysis: CourseSurfaceAnalysis? {
        if case .ready(let analysis) = self { return analysis }
        return nil
    }
}

/// 노면 분석을 다시 할지 가리는 값. 경로나 노면 소스가 바뀌면 달라진다.
struct CourseSurfaceTaskKey: Equatable {
    var sourceID: UUID?
    var sourceFingerprint: String?
    var count: Int
    var firstLat: Double
    var firstLon: Double
    var lastLat: Double
    var lastLon: Double
    var totalKm: Double

    @MainActor
    init(trackPoints: [TrackPoint]) {
        let store = MapFileStore.shared
        sourceID = store.surfaceSource?.id
        sourceFingerprint = store.surfaceSource?.fingerprint
        count = trackPoints.count
        firstLat = trackPoints.first?.lat ?? 0
        firstLon = trackPoints.first?.lon ?? 0
        lastLat = trackPoints.last?.lat ?? 0
        lastLon = trackPoints.last?.lon ?? 0
        totalKm = trackPoints.last?.cumKm ?? 0
    }
}

/// 코스에서 뺀 섹션들의 노면 분석을 다시 할지 가리는 값.
struct ReferenceSurfaceTaskKey: Equatable {
    var isEnabled: Bool
    var sections: [UUID: CourseSurfaceTaskKey]
}

/// 코스에서 뺀 섹션 하나의 비포장 구간과, 그것을 구한 경로.
struct ReferenceSectionSurface: Equatable {
    var key: CourseSurfaceTaskKey
    var unpavedRuns: [CourseSurfaceAnalysis.Run]
}

extension MapFileStore {
    /// 코스의 노면 상태를 구한다. 노면 소스가 없으면 nil.
    func surfaceStatus(for trackPoints: [TrackPoint]) async -> CourseSurfaceStatus? {
        guard surfaceSource != nil, trackPoints.count >= 2 else { return nil }
        switch await surfaceState(for: trackPoints.map(CourseSurfacePoint.init)) {
        case .ready(let analysis): return .ready(analysis)
        case .unavailable: return .unavailable
        case nil: return nil
        }
    }
}

// MARK: - 노면 표시

extension RoadSurface {
    var displayName: String {
        switch self {
        case .paved: return "포장"
        case .unpaved: return "비포장"
        case .unknown: return "정보 없음"
        }
    }

    /// 비율 막대의 색. 경로·섹션 색과 겹치지 않게 무채색과 흙색을 쓴다.
    var barColor: Color {
        switch self {
        case .paved: return Color(nsColor: .systemGray)
        case .unpaved: return Color(red: 0.72, green: 0.47, blue: 0.22)
        case .unknown: return Color(nsColor: .quaternaryLabelColor)
        }
    }
}

/// 포장·비포장·정보 없음의 비율을 한 줄 막대로 보여준다.
struct SurfaceShareBar: View {
    let analysis: CourseSurfaceAnalysis

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach([RoadSurface.paved, .unpaved, .unknown], id: \.self) { surface in
                    let share = analysis.totalKm > 0 ? analysis.distanceKm(of: surface) / analysis.totalKm : 0
                    if share > 0 {
                        surface.barColor
                            .frame(width: max(2, (proxy.size.width - 4) * share))
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// MARK: - 경로 색

/// 지도에서 코스 선을 칠하는 방식. 프로젝트 화면에서는 섹션(레이어)마다 따로 정해 프로젝트에 저장하고,
/// 섹션이 없는 경로·세그먼트 화면에서는 앱 설정 하나로 정한다.
/// 비포장 구간의 점선(노면 표시)은 방식과 따로 켜고 끈다.
enum RouteColorMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 순간 경사도에 따라 칠한다.
    case grade
    /// 한 가지 색으로 칠한다(기본). 프로젝트 화면에서는 섹션마다 고른 색이다.
    case solid

    var id: String { rawValue }

    var label: String {
        switch self {
        case .grade: return "경사도"
        case .solid: return "단일색상"
        }
    }

    /// 섹션이 없는 경로·세그먼트 화면의 경로 색 설정 키.
    static let storageKey = "routeColor.main"
    /// 비포장 구간에 흰 점선을 그을지 저장하는 키. 노면 정보가 있을 때만 긋는다.
    static let showsSurfaceStorageKey = "routeColor.showsSurface"

    /// 지금 저장된 노면 표시 여부.
    static var storedShowsSurface: Bool {
        UserDefaults.standard.bool(forKey: showsSurfaceStorageKey)
    }

    /// 예전 방식으로 저장된 설정을 옮긴다. `노면`은 단일색상 + 노면 표시로, `섹션 색`은 단일색상으로 바꾼다.
    static func migrateStoredValue(in defaults: UserDefaults = .standard) {
        guard let raw = defaults.string(forKey: storageKey), RouteColorMode(rawValue: raw) == nil else { return }
        if raw == "surface" {
            defaults.set(true, forKey: showsSurfaceStorageKey)
        }
        defaults.set(RouteColorMode.solid.rawValue, forKey: storageKey)
        defaults.removeObject(forKey: "routeColor.surfaceHex")
        defaults.removeObject(forKey: "routeColor.solidHex")
    }

    /// 색을 "#RRGGBB"로 바꾼다.
    static func hex(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        let part = { (v: CGFloat) in Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", part(c.redComponent), part(c.greenComponent), part(c.blueComponent))
    }

    /// 코스 선 두께. 비포장 점선을 그을 때는 점선이 들어가도록 더 굵게 긋는다.
    func lineWidth(drawsSurface: Bool) -> CGFloat {
        if drawsSurface { return 5 }
        switch self {
        case .grade: return 4
        case .solid: return 3
        }
    }
}

/// 비포장 구간들. 코스 선 한가운데에 흰 점선을 그어 비포장임을 표시한다.
final class CourseUnpavedMultiPolyline: MKMultiPolyline {
    /// 코스에서 뺀 섹션 하나의 비포장 구간이면 그 섹션. 코스 전체의 것이면 nil이다.
    var sectionID: UUID?
}

extension CourseUnpavedMultiPolyline {
    /// 비포장 구간을 선으로 만든다. 섹션 사이처럼 경로가 끊기는 곳에서는 선을 나눈다.
    /// - Parameter breakAfter: 이 번호의 점 다음에서 경로가 끊긴다.
    static func make(
        runs: [CourseSurfaceAnalysis.Run],
        trackPoints: [TrackPoint],
        breakAfter: Set<Int>
    ) -> CourseUnpavedMultiPolyline? {
        var lines: [MKPolyline] = []
        for run in runs where run.surface == .unpaved {
            guard run.startIndex >= 0, run.endIndex < trackPoints.count, run.startIndex < run.endIndex else { continue }
            var coordinates: [CLLocationCoordinate2D] = []
            for index in run.startIndex...run.endIndex {
                let point = trackPoints[index]
                coordinates.append(CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon))
                if breakAfter.contains(index) {
                    if coordinates.count >= 2 {
                        lines.append(MKPolyline(coordinates: coordinates, count: coordinates.count))
                    }
                    coordinates = []
                }
            }
            if coordinates.count >= 2 {
                lines.append(MKPolyline(coordinates: coordinates, count: coordinates.count))
            }
        }
        return lines.isEmpty ? nil : CourseUnpavedMultiPolyline(lines)
    }

    /// 코스 선(`routeWidth`) 한가운데의 흰 점선.
    static func renderer(for overlay: CourseUnpavedMultiPolyline, routeWidth: CGFloat) -> MKMultiPolylineRenderer {
        let renderer = MKMultiPolylineRenderer(multiPolyline: overlay)
        renderer.lineWidth = max(1.5, routeWidth * 0.36)
        renderer.lineCap = .butt
        renderer.lineJoin = .round
        renderer.lineDashPattern = [NSNumber(value: Double(routeWidth) * 0.9), NSNumber(value: Double(routeWidth) * 0.9)]
        renderer.strokeColor = .white
        return renderer
    }
}

// MARK: - 지도 위에 덮기

extension MKMapView {
    /// 사용자 지도 파일을 기본 지도 위, 코스 선 아래에 덮는다. 이미 덮은 것과 같으면 그대로 둔다.
    func syncMapFileOverlay(_ source: GarminTileSource?) {
        let current = overlays.compactMap { $0 as? GarminTileOverlay }
        if current.count == 1, current[0].source === source { return }
        if current.isEmpty, source == nil { return }
        removeOverlays(current)
        if let source {
            // OpenStreetMap 기본 지도를 깔았으면 그 위에 둔다.
            insertOverlay(GarminTileOverlay(source: source), at: openStreetMapOverlayCount, level: .aboveRoads)
        }
    }

    /// 기본 지도·사용자 지도 파일·이미지 레이어 오버레이를 뺀 오버레이. 경로를 다시 그릴 때 이것만 걷어 낸다.
    var routeOverlays: [MKOverlay] {
        overlays.filter {
            !($0 is OpenStreetMapTileOverlay) && !($0 is GarminTileOverlay) && !($0 is CourseImageOverlay)
        }
    }

    /// 코스 선과 이미지 레이어 밑에 까는 지도 오버레이(OpenStreetMap 기본 지도, 사용자 지도 파일)의 수.
    var mapUnderlayCount: Int {
        overlays(in: .aboveRoads).filter { $0 is OpenStreetMapTileOverlay || $0 is GarminTileOverlay }.count
    }
}

/// 덮은 지도 파일을 그리는 밝기. 기본 지도의 밝은·어두운과 따로 고른다.
enum MapOverlayTone: String, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "밝은"
        case .dark:  return "어두운"
        }
    }

    static let storageKey = "mapOverlay.tone"

    /// 지금 저장된 밝기. 고른 적이 없으면 밝은 것이다.
    static var stored: MapOverlayTone {
        UserDefaults.standard.string(forKey: storageKey).flatMap(MapOverlayTone.init) ?? .light
    }

    /// `GarminMapRenderer`는 넘겨받은 지도 뷰의 화면 모드를 따라 색을 고른다. 실제 지도 대신
    /// 화면에 붙이지 않은 이 뷰를 넘겨, 기본 지도의 화면 모드와 상관없이 밝기를 정한다.
    /// 이 뷰의 화면 모드를 바꾸면 그리던 렌더러들이 알아서 다시 그린다.
    @MainActor private static let appearanceSource = MKMapView(frame: .zero)

    /// 저장된 밝기를 지금 덮여 있는 지도 파일에 적용한다.
    @MainActor static func applyStored() {
        appearanceSource.appearance = NSAppearance(named: stored == .dark ? .darkAqua : .aqua)
    }

    /// 저장된 밝기로 지도 파일을 그리는 렌더러.
    @MainActor static func makeRenderer(for overlay: GarminTileOverlay) -> GarminMapRenderer {
        applyStored()
        return GarminMapRenderer(overlay: overlay, mapView: appearanceSource)
    }
}

/// 지도 종류 메뉴에서 바탕 지도 다음에 오는 섹션. 바탕 지도 위에 얹을 지도 파일과 그 밝기를 고른다.
/// 지도 파일은 바탕 지도를 대신하지 않고 그 위에 그려지므로, 바탕 지도와 따로 고른다.
/// '지도에서 보기'를 켠 파일이 없으면 보이지 않는다.
struct MapOverlayMenuSection: View {
    private var store: MapFileStore { .shared }
    @AppStorage(MapOverlayTone.storageKey) private var toneRaw: String = MapOverlayTone.light.rawValue

    var body: some View {
        if !store.displayableFiles.isEmpty {
            Section("위에 얹는 지도 파일") {
                // 한 번에 하나만 얹는다. 이미 고른 것을 다시 눌러도 꺼지지 않고, 끄려면 '없음'을 고른다.
                Toggle("없음", isOn: Binding(
                    get: { store.displayMap == nil },
                    set: { if $0 { store.displayMapID = nil } }
                ))
                ForEach(store.displayableFiles) { file in
                    Toggle(file.name, isOn: Binding(
                        get: { store.displayMapID == file.id },
                        set: { if $0 { store.displayMapID = file.id } }
                    ))
                }
            }
            // 얹은 지도 파일이 있을 때만 그 밝기를 고른다.
            if store.displayMap != nil {
                Section("지도 파일 밝기") {
                    ForEach(MapOverlayTone.allCases) { tone in
                        Toggle(tone.label, isOn: Binding(
                            get: { (MapOverlayTone(rawValue: toneRaw) ?? .light) == tone },
                            set: {
                                guard $0 else { return }
                                toneRaw = tone.rawValue
                                MapOverlayTone.applyStored()
                            }
                        ))
                    }
                }
            }
        }
    }
}
