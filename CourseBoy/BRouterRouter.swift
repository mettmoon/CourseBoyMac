import Foundation
import CourseBoyKit

/// BRouter 공개 서버의 profile 값.
enum BRouterProfile: String, CaseIterable, Identifiable, Sendable {
    case trekking
    case fastbike
    case mtb
    case hiking = "hiking-mountain"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .trekking: return "자전거"
        case .fastbike: return "로드"
        case .mtb: return "MTB"
        case .hiking: return "등산"
        }
    }

    var symbol: String {
        switch self {
        case .trekking: return "bicycle"
        case .fastbike: return "figure.outdoor.cycle"
        case .mtb: return "mountain.2.fill"
        case .hiking: return "figure.hiking"
        }
    }

    static let defaultProfile: BRouterProfile = .trekking
}

/// BRouter 공개 API로 두 지점 간 경로를 계산한다. 응답에 고도가 들어 있다.
/// 성공한 결과만 메모리 캐시에 저장한다.
actor BRouterRouter {
    static let shared = BRouterRouter()

    private var cache: [CacheKey: [TrackPointCodable]] = [:]

    private struct CacheKey: Hashable {
        let profile: BRouterProfile
        let lat1: Double; let lon1: Double
        let lat2: Double; let lon2: Double
    }

    /// (start) → (end) 구간의 트랙포인트 배열을 반환한다.
    /// API 실패 시 start-end 직선 두 점으로 fallback.
    func route(
        from start: CourseRoutePoint,
        to end: CourseRoutePoint,
        profile: BRouterProfile = .defaultProfile
    ) async -> [TrackPointCodable] {
        let key = CacheKey(profile: profile, lat1: start.lat, lon1: start.lon, lat2: end.lat, lon2: end.lon)
        if let cached = cache[key] { return cached }

        guard let url = Self.requestURL(lat1: start.lat, lon1: start.lon, lat2: end.lat, lon2: end.lon, profile: profile),
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 30)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let result = Self.parse(data: data) else {
            return Self.fallback(lat1: start.lat, lon1: start.lon, lat2: end.lat, lon2: end.lon)
        }
        cache[key] = result
        return result
    }

    /// 캐시에서 특정 구간 제거 (RoutePoint 이동/삭제 후 호출).
    func invalidate(from start: CourseRoutePoint, to end: CourseRoutePoint) {
        let staleKeys = cache.keys.filter {
            $0.lat1 == start.lat && $0.lon1 == start.lon && $0.lat2 == end.lat && $0.lon2 == end.lon
        }
        for key in staleKeys {
            cache.removeValue(forKey: key)
        }
    }

    // MARK: - 요청과 해석

    /// BRouter API: /brouter?lonlats={lon1},{lat1}|{lon2},{lat2}&profile={profile}&alternativeidx=0&format=geojson
    static func requestURL(lat1: Double, lon1: Double, lat2: Double, lon2: Double, profile: BRouterProfile) -> URL? {
        var components = URLComponents(string: "https://brouter.de/brouter")
        components?.queryItems = [
            URLQueryItem(name: "lonlats", value: "\(lon1),\(lat1)|\(lon2),\(lat2)"),
            URLQueryItem(name: "profile", value: profile.rawValue),
            URLQueryItem(name: "alternativeidx", value: "0"),
            URLQueryItem(name: "format", value: "geojson"),
        ]
        return components?.url
    }

    /// GeoJSON 응답의 첫 선(좌표는 [경도, 위도, 고도])을 트랙포인트로 바꾼다.
    static func parse(data: Data) -> [TrackPointCodable]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]],
              let geometry = features.first?["geometry"] as? [String: Any],
              let coords = geometry["coordinates"] as? [[Double]] else { return nil }

        var result: [TrackPointCodable] = []
        var cumKm: Double = 0
        var previous: (lat: Double, lon: Double)?
        for coord in coords where coord.count >= 2 {
            let lon = coord[0], lat = coord[1]
            if let previous {
                cumKm += Geo.haversineKm(previous.lat, previous.lon, lat, lon)
            }
            previous = (lat, lon)
            let ele: Double? = coord.count >= 3 ? coord[2] : nil
            result.append(TrackPointCodable(TrackPoint(lat: lat, lon: lon, ele: ele, time: nil, cumKm: cumKm)))
        }
        return result.count >= 2 ? result : nil
    }

    private static func fallback(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> [TrackPointCodable] {
        let dist = Geo.haversineKm(lat1, lon1, lat2, lon2)
        let p1 = TrackPoint(lat: lat1, lon: lon1, ele: nil, time: nil, cumKm: 0)
        let p2 = TrackPoint(lat: lat2, lon: lon2, ele: nil, time: nil, cumKm: dist)
        return [TrackPointCodable(p1), TrackPointCodable(p2)]
    }
}
