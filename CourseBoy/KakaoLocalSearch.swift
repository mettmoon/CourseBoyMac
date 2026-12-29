import Foundation
import MapKit
import OSLog
import CourseBoyKit

// MARK: - KakaoLocalResult

struct KakaoLocalResult: Identifiable, Sendable {
    let id: String
    let name: String
    let category: String
    let address: String
    let lat: Double
    let lon: Double
}

// MARK: - KakaoLocalSearch

enum KakaoLocalSearch {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CourseBoy", category: "KakaoLocalSearch")

    private static var apiKey: String {
        Bundle.main.infoDictionary?["KakaoLocalAPIKey"] as? String ?? ""
    }

    /// 키워드로 카카오 로컬 검색. rect는 화면에 보이는 MKMapRect를 그대로 사용 — 카카오 API의 `rect`
    /// 파라미터(좌하단·우상단)로 전달해 화면 사각형 안에서만 검색한다.
    static func search(query: String, in rect: MKMapRect) async throws -> [KakaoLocalResult] {
        guard !apiKey.isEmpty, apiKey != "YOUR_KAKAO_REST_API_KEY" else {
            throw SearchError.noAPIKey
        }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }

        // MKMapRect는 y축이 반전(minY=북, maxY=남)이므로
        // 좌하단(SW) = (minX, maxY), 우상단(NE) = (maxX, minY)
        let sw = MKMapPoint(x: rect.minX, y: rect.maxY).coordinate
        let ne = MKMapPoint(x: rect.maxX, y: rect.minY).coordinate
        let rectParam = "\(sw.longitude),\(sw.latitude),\(ne.longitude),\(ne.latitude)"

        var comps = URLComponents(string: "https://dapi.kakao.com/v2/local/search/keyword.json")!
        comps.queryItems = [
            .init(name: "query", value: query),
            .init(name: "rect",  value: rectParam),
            .init(name: "size",  value: "15"),
        ]
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let headers: [String: String] = [
            "Authorization": "KakaoAK \(apiKey)",
            "KA": "sdk/1.0 os/macos-\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion) lang/ko",
        ]
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = headers
        let session = URLSession(configuration: config)

        let req = URLRequest(url: comps.url!)
        logger.debug("Kakao local search started queryLength=\(query.count, privacy: .public)")

        let (data, resp) = try await session.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
        logger.debug("Kakao local search finished status=\(statusCode, privacy: .public)")
        guard statusCode == 200 else {
            throw SearchError.httpError(statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = json["documents"] as? [[String: Any]] else { return [] }

        return docs.compactMap { d -> KakaoLocalResult? in
            guard let id   = d["id"] as? String,
                  let name = d["place_name"] as? String,
                  let xStr = d["x"] as? String, let lon = Double(xStr),
                  let yStr = d["y"] as? String, let lat = Double(yStr) else { return nil }
            let category = d["category_name"] as? String ?? ""
            let address  = (d["road_address_name"] as? String)
                        ?? (d["address_name"] as? String) ?? ""
            return KakaoLocalResult(id: id, name: name, category: category,
                                    address: address, lat: lat, lon: lon)
        }
    }

    /// 카카오맵 웹 URL (해당 좌표 중심)
    static func webURL(lat: Double, lon: Double) -> URL {
        URL(string: "https://map.kakao.com/link/map/\(lat),\(lon)")!
    }

    /// 카카오맵 로드뷰 URL
    static func roadviewURL(lat: Double, lon: Double) -> URL {
        URL(string: "https://map.kakao.com/link/roadview/\(lat),\(lon)")!
    }

    enum SearchError: LocalizedError {
        case noAPIKey
        case httpError(Int)
        var errorDescription: String? {
            switch self {
            case .noAPIKey:        return "카카오 API 키가 설정되지 않았습니다."
            case .httpError(let c): return "카카오 API 오류 (\(c))"
            }
        }
    }
}

// MARK: - GoogleMapsLink

enum GoogleMapsLink {
    /// 구글 맵 웹 URL (해당 좌표 검색/표시)
    static func webURL(lat: Double, lon: Double) -> URL {
        var comps = URLComponents(string: "https://www.google.com/maps/search/")!
        comps.queryItems = [
            .init(name: "api", value: "1"),
            .init(name: "query", value: "\(lat),\(lon)"),
        ]
        return comps.url!
    }

    /// 구글 맵 로드뷰(Street View) URL
    static func roadviewURL(lat: Double, lon: Double) -> URL {
        var comps = URLComponents(string: "https://www.google.com/maps/@")!
        comps.queryItems = [
            .init(name: "api", value: "1"),
            .init(name: "map_action", value: "pano"),
            .init(name: "viewpoint", value: "\(lat),\(lon)"),
        ]
        return comps.url!
    }
}

// MARK: - NaverMapLink

enum NaverMapLink {
    /// 네이버지도 웹 URL. 좌표 검색으로 핀을 찍고, `c`로 지도 중심(경도,위도,줌)도 함께 넘긴다.
    /// 네이버는 이 형식을 공식 문서로 내놓지 않았다.
    static func webURL(lat: Double, lon: Double) -> URL {
        URL(string: "https://map.naver.com/p/search/\(lat),\(lon)?c=\(lon),\(lat),16,0,0,0,dh")!
    }

    #if DEBUG
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CourseBoy",
                                       category: "NaverMapLink")

    /// 네이버지도 거리뷰를 연다. (디버그 빌드 전용)
    ///
    /// 거리뷰 URL은 좌표가 아니라 파노라마 ID가 필요한데, 좌표로 ID를 찾는 공식 API가 없다.
    /// 네이버지도 웹이 내부적으로 쓰는 비공식 조회를 빌려 쓰므로 언제든 막힐 수 있어
    /// 릴리스 빌드에는 넣지 않는다. 조회에 실패하면 일반 지도를 연다.
    @MainActor
    static func openRoadview(lat: Double, lon: Double) async {
        let url: URL
        if let panoID = await nearbyPanoramaID(lat: lat, lon: lon) {
            var comps = URLComponents(string: "https://map.naver.com/p")!
            comps.queryItems = [
                .init(name: "c", value: "\(lon),\(lat),16,0,0,0,adh"),
                .init(name: "p", value: "\(panoID),0,10,80,Float"),
            ]
            url = comps.url!
        } else {
            logger.warning("네이버 파노라마 ID를 찾지 못해 일반 지도를 엽니다. lat=\(lat) lon=\(lon)")
            url = webURL(lat: lat, lon: lon)
        }
        NSWorkspace.shared.open(url)
    }

    private static func nearbyPanoramaID(lat: Double, lon: Double) async -> String? {
        guard let url = URL(string: "https://map.naver.com/p/api/panorama/nearby/\(lon)/\(lat)/3") else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("https://map.naver.com/", forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                logger.warning("네이버 파노라마 조회 HTTP \(status)")
                return nil
            }
            let id = firstPanoramaID(in: try JSONSerialization.jsonObject(with: data))
            if id == nil {
                logger.warning("네이버 파노라마 응답에서 ID를 찾지 못함: \(String(decoding: data.prefix(500), as: UTF8.self))")
            }
            return id
        } catch {
            logger.warning("네이버 파노라마 조회 실패: \(error.localizedDescription)")
            return nil
        }
    }

    /// 응답 구조가 문서화되어 있지 않아, `features[].properties.id`를 먼저 보고
    /// 없으면 처음 나오는 `id` 값을 깊이 우선으로 찾는다.
    private static func firstPanoramaID(in json: Any) -> String? {
        func string(_ value: Any?) -> String? {
            if let s = value as? String, !s.isEmpty { return s }
            if let n = value as? NSNumber { return n.stringValue }
            return nil
        }
        if let dict = json as? [String: Any] {
            if let features = dict["features"] as? [[String: Any]] {
                for feature in features {
                    if let id = string((feature["properties"] as? [String: Any])?["id"]) { return id }
                }
            }
            if let id = string(dict["id"]) { return id }
            for value in dict.values {
                if let id = firstPanoramaID(in: value) { return id }
            }
        } else if let array = json as? [Any] {
            for value in array {
                if let id = firstPanoramaID(in: value) { return id }
            }
        }
        return nil
    }
    #endif
}
