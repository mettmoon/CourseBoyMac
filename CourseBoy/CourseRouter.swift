import Foundation
import CourseBoyKit

/// 경로를 계산하는 엔진.
enum RouteEngine: String, CaseIterable, Identifiable, Sendable {
    case osrm
    case brouter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .osrm: return "OSRM"
        case .brouter: return "BRouter"
        }
    }

    var detail: String {
        switch self {
        case .osrm: return "자동차 · 자전거 · 도보"
        case .brouter: return "자전거 · 로드 · MTB · 등산"
        }
    }

    static let defaultEngine: RouteEngine = .osrm
}

enum RouteEngineStorageKey {
    static let editor = "routeEngine.editor"
    /// BRouter에서 고른 프로필. OSRM 프로필은 `RouteProfileStorageKey.editor`에 따로 둔다.
    static let brouterProfile = "routeProfile.editor.brouter"
}

/// 엔진과 그 엔진의 프로필을 묶은 선택.
enum RouteRoutingChoice: Hashable, Sendable {
    case osrm(OSRMRouteProfile)
    case brouter(BRouterProfile)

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
        }
    }

    /// 모든 엔진의 캐시에서 구간을 지운다 (RoutePoint 이동/삭제 후 호출).
    static func invalidate(from start: CourseRoutePoint, to end: CourseRoutePoint) async {
        await OSRMRouter.shared.invalidate(from: start, to: end)
        await BRouterRouter.shared.invalidate(from: start, to: end)
    }
}
