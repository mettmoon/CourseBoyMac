import Foundation
import CourseBoyKit
import CourseBoyMapFile

/// 경로를 계산하는 엔진.
enum RouteEngine: String, CaseIterable, Identifiable, Sendable {
    case osrm
    case brouter
    /// 설정에 넣은 지도 파일로 통신 없이 구한다.
    case offline

    var id: String { rawValue }

    var label: String {
        switch self {
        case .osrm: return "OSRM"
        case .brouter: return "BRouter"
        case .offline: return "오프라인 지도"
        }
    }

    var detail: String {
        switch self {
        case .osrm: return "자동차 · 자전거 · 도보"
        case .brouter: return "자전거 · 로드 · MTB · 등산"
        case .offline: return "자전거 · 로드 · MTB · 도보, 통신 없음"
        }
    }

    static let defaultEngine: RouteEngine = .osrm
}

enum RouteEngineStorageKey {
    static let editor = "routeEngine.editor"
    /// BRouter에서 고른 프로필. OSRM 프로필은 `RouteProfileStorageKey.editor`에 따로 둔다.
    static let brouterProfile = "routeProfile.editor.brouter"
    static let offlineProfile = "routeProfile.editor.offline"
}

extension MapRouteProfile {
    var label: String {
        switch self {
        case .bicycle: return "자전거"
        case .roadBike: return "로드"
        case .mountainBike: return "MTB"
        case .foot: return "도보"
        }
    }

    var symbol: String {
        switch self {
        case .bicycle: return "bicycle"
        case .roadBike: return "figure.outdoor.cycle"
        case .mountainBike: return "mountain.2.fill"
        case .foot: return "figure.hiking"
        }
    }

    static let defaultProfile: MapRouteProfile = .bicycle
}

/// 엔진과 그 엔진의 프로필을 묶은 선택.
enum RouteRoutingChoice: Hashable, Sendable {
    case osrm(OSRMRouteProfile)
    case brouter(BRouterProfile)
    case offline(MapRouteProfile)

    static let defaultChoice: RouteRoutingChoice = .osrm(.defaultProfile)
}

/// 고른 엔진으로 경로 계산을 넘긴다.
enum CourseRouter {
    static func route(
        from start: CourseRoutePoint,
        to end: CourseRoutePoint,
        profile: RouteRoutingChoice
    ) async -> [TrackPointCodable] {
        switch profile {
        case .osrm(let profile):
            return await OSRMRouter.shared.route(from: start, to: end, profile: profile)
        case .brouter(let profile):
            return await BRouterRouter.shared.route(from: start, to: end, profile: profile)
        case .offline(let profile):
            return await offlineRoute(from: start, to: end, profile: profile)
        }
    }

    /// 지도 파일로 구한다. 지도가 없거나 길이 이어지지 않으면 다른 엔진처럼 직선으로 잇는다.
    /// 그래프는 지도 쪽이 기억하므로 여기서 따로 캐시하지 않는다.
    private static func offlineRoute(
        from start: CourseRoutePoint,
        to end: CourseRoutePoint,
        profile: MapRouteProfile
    ) async -> [TrackPointCodable] {
        let route = await MapFileStore.shared.route(
            from: GeoPoint(lat: start.lat, lon: start.lon),
            to: GeoPoint(lat: end.lat, lon: end.lon),
            profile: profile
        )
        var points = route?.points ?? []
        if points.count < 2 {
            points = [GeoPoint(lat: start.lat, lon: start.lon), GeoPoint(lat: end.lat, lon: end.lon)]
        }
        var result: [TrackPointCodable] = []
        var cumKm: Double = 0
        for (index, point) in points.enumerated() {
            if index > 0 {
                cumKm += Geo.haversineKm(points[index - 1].lat, points[index - 1].lon, point.lat, point.lon)
            }
            result.append(TrackPointCodable(TrackPoint(lat: point.lat, lon: point.lon, ele: nil, time: nil, cumKm: cumKm)))
        }
        return result
    }

    /// 모든 엔진의 캐시에서 구간을 지운다 (RoutePoint 이동/삭제 후 호출).
    static func invalidate(from start: CourseRoutePoint, to end: CourseRoutePoint) async {
        await OSRMRouter.shared.invalidate(from: start, to: end)
        await BRouterRouter.shared.invalidate(from: start, to: end)
    }
}
