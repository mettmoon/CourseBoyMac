import Foundation
import CourseBoyKit
import CourseBoyMapFile

/// 고도를 다시 받아 올 수 있는 소스. '프로젝트 > 고도 새로고침' 메뉴에 나온다.
enum ElevationSource: Identifiable, Equatable, Sendable {
    /// 설정에서 추가한 지도 파일의 수치표고모델(DEM). 네트워크 없이 읽고, 고른 세기로 평활화한다.
    case mapFile(MapFile, smoothing: ElevationSmoothing.Level)
    /// Open-Meteo Elevation API(Copernicus DEM GLO-90).
    case openMeteo

    var id: String {
        switch self {
        case .mapFile(let file, let smoothing): return "mapFile-\(file.id.uuidString)-\(smoothing.rawValue)"
        case .openMeteo: return "openMeteo"
        }
    }

    var menuTitle: String {
        switch self {
        case .mapFile(_, let smoothing): return smoothing.menuTitle
        case .openMeteo: return "Open-Meteo (약 90m 격자)"
        }
    }

    /// 실패했을 때 잠시 뒤 다시 해 볼 만한지. 조회 한도가 있는 온라인 소스만 그렇다.
    var retriesAfterFailure: Bool {
        switch self {
        case .mapFile: return false
        case .openMeteo: return true
        }
    }

    /// 고도를 읽을 수 있는 지도 파일들. 메뉴에서 온라인 소스보다 앞에 둔다.
    @MainActor static var mapFiles: [MapFile] {
        MapFileStore.shared.elevationFiles
    }
}

/// 고도가 없는 트랙포인트에 수치표고모델(DEM) 고도를 채운다.
///
/// OSRM·오프라인 지도 경로와 직선 구간에는 고도가 없어서 코스 그리기로 만든 그런 구간은 고도 그래프가 비어 있다.
/// Open-Meteo Elevation API(Copernicus DEM GLO-90, 약 90m 해상도)로 일정 간격의 표본점만
/// 조회하고, 나머지 점은 거리 비례로 보간한다. 조회 결과는 약 11m 격자 단위로 메모리에 둔다.
actor ElevationService {
    static let shared = ElevationService()

    /// 한 요청에 넣을 수 있는 최대 좌표 수(Open-Meteo 제한).
    private let batchSize = 100
    /// 표본점 간격. DEM 해상도(90m)보다 촘촘하면 같은 셀을 반복 조회할 뿐이고,
    /// Open-Meteo 무료 한도는 좌표 1개를 호출 1번으로 세어 분당 약 600개라 아껴 써야 한다.
    private let sampleSpacingKm = 0.09

    private var cache: [GridKey: Double] = [:]

    /// 위경도 1e-4도(약 11m) 격자.
    private struct GridKey: Hashable {
        let lat: Int32
        let lon: Int32

        init(lat: Double, lon: Double) {
            self.lat = Int32((lat * 10_000).rounded())
            self.lon = Int32((lon * 10_000).rounded())
        }

        var latitude: Double { Double(lat) / 10_000 }
        var longitude: Double { Double(lon) / 10_000 }
    }

    /// 각 구간에서 `ele`가 nil인 점만 채운다. 이미 있는 고도는 건드리지 않는다.
    /// 조회에 실패한 구간은 nil을 돌려준다. 한도에 걸려도 앞 구간부터 채워지도록 순서대로 조회한다.
    func fillMissingElevations(_ segments: [[TrackPointCodable]]) async -> [[TrackPointCodable]?] {
        await resolve(segments, overwrite: false)
    }

    /// 각 구간의 고도를 `source`에서 다시 받아 모두 덮어쓴다. 조회에 실패한 구간은 nil을 돌려준다.
    func refreshElevations(
        _ segments: [[TrackPointCodable]],
        from source: ElevationSource
    ) async -> [[TrackPointCodable]?] {
        switch source {
        case .mapFile(let file, let smoothing):
            return await readElevations(segments, from: file, smoothing: smoothing)
        case .openMeteo: return await resolve(segments, overwrite: true)
        }
    }

    /// 지도 파일의 DEM에서 모든 점의 고도를 읽는다. 파일 안에서 읽으므로 표본을 고르지 않는다.
    /// DEM이 덮지 않는 점이 하나라도 있는 구간은 nil을 돌려준다.
    /// DEM이 1m 단위라 생기는 잔 계단은 이어진 구간끼리 묶어 경로 거리 기준으로 고르게 편다.
    private func readElevations(
        _ segments: [[TrackPointCodable]],
        from file: MapFile,
        smoothing: ElevationSmoothing.Level
    ) async -> [[TrackPointCodable]?] {
        let points = segments.flatMap { $0.map { GeoPoint(lat: $0.lat, lon: $0.lon) } }
        guard let elevations = await MapFileStore.shared.elevations(for: points, from: file) else {
            return segments.map { _ in nil }
        }
        var results: [[TrackPointCodable]?] = segments.map { _ in nil }
        // 끝점과 다음 시작점이 맞닿은 구간은 한 줄로 이어서 평활화한다. 이음매에서 값이 어긋나지 않는다.
        var chain: [(segment: Int, offset: Int)] = []
        var offset = 0
        func flush() {
            defer { chain = [] }
            var raw: [Double] = []
            var km: [Double] = []
            var distance = 0.0
            var previous: TrackPointCodable?
            for entry in chain {
                for (index, point) in segments[entry.segment].enumerated() {
                    guard let elevation = elevations[entry.offset + index] else { return }
                    if let previous {
                        distance += Geo.haversineKm(previous.lat, previous.lon, point.lat, point.lon)
                    }
                    raw.append(elevation)
                    km.append(distance)
                    previous = point
                }
            }
            let smoothed = ElevationSmoothing.smoothed(raw, km: km, halfWidthKm: smoothing.halfWidthKm)
            var cursor = 0
            for entry in chain {
                var points = segments[entry.segment]
                for index in points.indices {
                    // 다른 소스의 값과 자릿수를 맞춰 0.1m까지만 둔다.
                    points[index].ele = (smoothed[cursor] * 10).rounded() / 10
                    cursor += 1
                }
                results[entry.segment] = points
            }
        }
        for (index, segment) in segments.enumerated() {
            if let last = chain.last.flatMap({ segments[$0.segment].last }), let first = segment.first,
               Geo.haversineKm(last.lat, last.lon, first.lat, first.lon) > 0.001 {
                flush()
            }
            chain.append((index, offset))
            offset += segment.count
        }
        flush()
        return results
    }

    // MARK: - Private

    /// - Parameter overwrite: false면 `ele`가 nil인 점만 채우고, true면 모든 점의 고도를 바꾼다.
    private func resolve(_ segments: [[TrackPointCodable]], overwrite: Bool) async -> [[TrackPointCodable]?] {
        var results: [[TrackPointCodable]?] = []
        var failed = false
        for points in segments {
            let plan = samplePlan(for: points, overwrite: overwrite)
            if plan.isEmpty {
                results.append(points)
                continue
            }
            if !failed {
                var missing: [GridKey] = []
                var seen = Set<GridKey>()
                for sample in plan where cache[sample.key] == nil && seen.insert(sample.key).inserted {
                    missing.append(sample.key)
                }
                failed = !(await fetch(missing))
            }
            var samples: [(km: Double, ele: Double)] = []
            samples.reserveCapacity(plan.count)
            for sample in plan {
                guard let ele = cache[sample.key] else { break }
                samples.append((sample.km, ele))
            }
            results.append(samples.count == plan.count ? Self.interpolate(points, samples: samples, overwrite: overwrite) : nil)
        }
        return results
    }

    private struct Sample {
        let km: Double
        let key: GridKey
    }

    /// 고도를 채울 점이 있으면 처음·끝과 `sampleSpacingKm` 간격 표본을 고른다.
    private func samplePlan(for points: [TrackPointCodable], overwrite: Bool) -> [Sample] {
        guard overwrite || points.contains(where: { $0.ele == nil }) else { return [] }
        var result: [Sample] = []
        var km = 0.0
        var lastSampleKm = -Double.infinity
        for (index, point) in points.enumerated() {
            if index > 0 {
                let prev = points[index - 1]
                km += Geo.haversineKm(prev.lat, prev.lon, point.lat, point.lon)
            }
            let isEdge = index == 0 || index == points.count - 1
            if isEdge || km - lastSampleKm >= sampleSpacingKm {
                result.append(Sample(km: km, key: GridKey(lat: point.lat, lon: point.lon)))
                lastSampleKm = km
            }
        }
        return result
    }

    /// 표본 고도를 거리 비례로 보간해 nil인 점만(`overwrite`면 모든 점을) 채운다.
    private static func interpolate(
        _ points: [TrackPointCodable],
        samples: [(km: Double, ele: Double)],
        overwrite: Bool
    ) -> [TrackPointCodable] {
        guard !samples.isEmpty else { return points }
        var result = points
        var km = 0.0
        var cursor = 0
        for index in result.indices {
            if index > 0 {
                let prev = points[index - 1]
                km += Geo.haversineKm(prev.lat, prev.lon, points[index].lat, points[index].lon)
            }
            guard overwrite || result[index].ele == nil else { continue }
            while cursor + 1 < samples.count && samples[cursor + 1].km < km {
                cursor += 1
            }
            let a = samples[cursor]
            guard cursor + 1 < samples.count else {
                result[index].ele = a.ele
                continue
            }
            let b = samples[cursor + 1]
            let span = b.km - a.km
            let t = span > 0 ? min(max((km - a.km) / span, 0), 1) : 0
            result[index].ele = a.ele + (b.ele - a.ele) * t
        }
        return result
    }

    /// 모두 받아 오면 true. 실패하면 그때까지 받은 것만 캐시에 남긴다.
    private func fetch(_ pending: [GridKey]) async -> Bool {
        for start in stride(from: 0, to: pending.count, by: batchSize) {
            if Task.isCancelled { return false }
            let batch = Array(pending[start..<min(start + batchSize, pending.count)])
            guard let elevations = await request(batch) else { return false }
            for (key, ele) in zip(batch, elevations) {
                cache[key] = ele
            }
        }
        return true
    }

    private func request(_ keys: [GridKey]) async -> [Double]? {
        let latitudes = keys.map { String(format: "%.4f", $0.latitude) }.joined(separator: ",")
        let longitudes = keys.map { String(format: "%.4f", $0.longitude) }.joined(separator: ",")
        var components = URLComponents(string: "https://api.open-meteo.com/v1/elevation")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: latitudes),
            URLQueryItem(name: "longitude", value: longitudes),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            // 바다 등 DEM이 없는 곳은 NaN 대신 null이 올 수 있어 0m로 둔다.
            let elevations = decoded.elevation.map { $0 ?? 0 }
            return elevations.count == keys.count ? elevations : nil
        } catch {
            return nil
        }
    }

    private struct Response: Decodable {
        let elevation: [Double?]
    }
}

/// 프로젝트 화면 고도 그래프 위에 띄우는 고도 채우기 상태.
enum ElevationFillStatus: Equatable {
    case loading
    /// 조회 한도 등으로 실패해 잠시 뒤 다시 시도한다.
    case failed
    /// 재시도도 실패했다. 경로를 다시 고치면 새로 시도한다.
    case gaveUp

    var message: String {
        switch self {
        case .loading: return "고도 불러오는 중…"
        case .failed: return "고도 조회 한도에 걸려 잠시 후 다시 시도합니다"
        case .gaveUp: return "고도를 불러오지 못했습니다"
        }
    }

    var symbol: String {
        switch self {
        case .loading: return "mountain.2"
        case .failed: return "clock.arrow.circlepath"
        case .gaveUp: return "exclamationmark.triangle"
        }
    }
}
