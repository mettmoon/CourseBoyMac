import SwiftUI
import MapKit
import ImageIO

// OpenStreetMap 공식 타일 서버에서 지도 그림을 받아 쓰는 것들.
// 화면 지도의 기본 지도와 공유 이미지의 배경이 같은 로더와 캐시를 쓴다.
// 이용 정책(operations.osmfoundation.org/policies/tiles)이 요구하는 대로 앱을 밝히는
// User-Agent를 보내고, 서버가 알려 준 기간만큼 타일을 캐시에 두며, 저작권 표시를 화면에 띄운다.

enum OpenStreetMapTiles {
    static let attribution = "© OpenStreetMap contributors"
    static let copyrightURL = URL(string: "https://www.openstreetmap.org/copyright")!
    /// 공식 타일 서버가 주는 가장 자세한 확대 단계.
    static let maximumZ = 19

    enum LoadError: Error {
        case badResponse
    }

    /// 타일 전용 세션. 다시 볼 때 서버에 또 묻지 않도록 디스크 캐시를 넉넉히 둔다.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        configuration.httpAdditionalHeaders = ["User-Agent": "CourseBoy/\(version) (macOS)"]
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 4
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStreetMapTiles", isDirectory: true)
        configuration.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            directory: directory
        )
        return URLSession(configuration: configuration)
    }()

    static func url(z: Int, x: Int, y: Int) -> URL? {
        URL(string: "https://tile.openstreetmap.org/\(z)/\(x)/\(y).png")
    }

    /// 타일 한 장의 PNG 데이터. 잠깐의 실패는 몇 번 다시 받아 보고, 같은 타일을 동시에 두 번 받지 않는다.
    static func data(z: Int, x: Int, y: Int) async throws -> Data {
        guard let url = url(z: z, x: x, y: y) else { throw LoadError.badResponse }
        return try await loader.data(from: url)
    }

    private static let loader = Loader()

    /// 타일 요청을 줄 세워 받는 곳.
    /// 지도를 빠르게 확대·축소하면 요청이 한꺼번에 몰리는데, 세션에 그대로 다 넘기면 뒤에 선 요청이
    /// 기다리다 시간 초과로 실패해 빈 타일이 된다. 그래서 동시에 받는 수를 여기서 세고,
    /// 기다리는 것 가운데 가장 나중에 온(지금 화면에 보일) 요청부터 보낸다.
    private actor Loader {
        private static let maxConcurrent = 4
        private static let maxAttempts = 3

        private var inFlight: [URL: Task<Data, any Error>] = [:]
        private var running = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func data(from url: URL) async throws -> Data {
            if let task = inFlight[url] { return try await task.value }
            let task = Task { try await self.load(url) }
            inFlight[url] = task
            defer { inFlight[url] = nil }
            return try await task.value
        }

        private func load(_ url: URL) async throws -> Data {
            await acquire()
            defer { release() }
            var attempt = 1
            while true {
                do {
                    return try await fetch(url)
                } catch let failure as Failure {
                    guard failure.retryable, attempt < Self.maxAttempts else { throw failure.error }
                    let delay = failure.retryAfter ?? 0.5 * Double(attempt * attempt)
                    try? await Task.sleep(for: .seconds(min(delay, 5)))
                    attempt += 1
                }
            }
        }

        private struct Failure: Error {
            let error: any Error
            let retryable: Bool
            var retryAfter: Double?
        }

        private func fetch(_ url: URL) async throws -> Data {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await OpenStreetMapTiles.session.data(from: url)
            } catch {
                throw Failure(error: error, retryable: (error as? URLError)?.code != .cancelled)
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 200, !data.isEmpty { return data }
            // 너무 잦은 요청(429)과 서버 쪽 문제(5xx), 빈 응답은 잠깐 뒤 다시 받아 본다.
            let retryable = status == 429 || status >= 500 || status == 200
            let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            throw Failure(error: LoadError.badResponse, retryable: retryable, retryAfter: retryAfter)
        }

        private func acquire() async {
            if running < Self.maxConcurrent {
                running += 1
                return
            }
            await withCheckedContinuation { waiters.append($0) }
        }

        private func release() {
            if let next = waiters.popLast() {
                next.resume()
            } else {
                running -= 1
            }
        }
    }
}

/// Apple 지도 대신 까는 OpenStreetMap 기본 지도.
final class OpenStreetMapTileOverlay: MKTileOverlay {
    init() {
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
        maximumZ = OpenStreetMapTiles.maximumZ
    }

    func makeRenderer() -> MKOverlayRenderer {
        OpenStreetMapTileRenderer(overlay: self)
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        Task {
            do {
                result(try await OpenStreetMapTiles.data(z: path.z, x: path.x, y: path.y), nil)
            } catch {
                result(nil, error)
            }
        }
    }
}

/// OpenStreetMap 타일을 직접 그리는 렌더러.
/// `MKTileOverlayRenderer`는 확대 단계가 바뀌면 새 타일이 올 때까지 그 자리를 비워 두고,
/// 받지 못한 타일은 다시 받지 않는다. 여기서는 새 타일이 오기 전까지 이미 받아 둔
/// 다른 단계의 타일(덜 자세한 윗단계, 더 자세한 아랫단계)을 늘이거나 줄여 그 자리에 그린다.
private final class OpenStreetMapTileRenderer: MKOverlayRenderer {
    private struct Tile: Hashable {
        let z: Int
        let x: Int
        let y: Int

        var key: NSString { "\(z)/\(x)/\(y)" as NSString }

        var mapRect: MKMapRect {
            let side = MKMapSize.world.width / Double(1 << z)
            return MKMapRect(x: Double(x) * side, y: Double(y) * side, width: side, height: side)
        }

        func ancestor(_ levels: Int) -> Tile {
            Tile(z: z - levels, x: x >> levels, y: y >> levels)
        }

        var children: [Tile] {
            [(0, 0), (1, 0), (0, 1), (1, 1)].map { Tile(z: z + 1, x: x * 2 + $0.0, y: y * 2 + $0.1) }
        }
    }

    private struct Failure {
        var count: Int
        var retryAt: Date
    }

    /// 풀어 둔 타일 그림. 지도 화면들이 함께 쓰고, 지도 종류를 바꿨다 돌아와도 남는다.
    private static let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 384
        return cache
    }()
    /// 대신 그릴 윗단계를 몇 단계까지 찾을지, 아랫단계를 몇 단계까지 찾을지.
    private static let ancestorLevels = 6
    private static let descendantLevels = 2
    /// 못 받은 타일을 다시 받아 보기까지 두는 틈. 끊긴 망에서 끝없이 되묻지 않게 점점 늘린다.
    private static let retryDelays: [TimeInterval] = [2, 5, 10, 30]

    private let lock = NSLock()
    private var loading: Set<Tile> = []
    private var failures: [Tile: Failure] = [:]

    override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool {
        true
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        // 타일 한 장(256pt)이 화면에서 제 크기로 보이는 단계. 지도 좌표의 세계 폭은 256 × 2^20 이다.
        let wanted = Int(log2(Double(zoomScale)).rounded()) + 20
        let z = min(max(wanted, 0), OpenStreetMapTiles.maximumZ)
        let count = 1 << z
        let side = MKMapSize.world.width / Double(count)
        let minX = max(Int(floor(mapRect.minX / side)), 0)
        let maxX = min(Int(ceil(mapRect.maxX / side)) - 1, count - 1)
        let minY = max(Int(floor(mapRect.minY / side)), 0)
        let maxY = min(Int(ceil(mapRect.maxY / side)) - 1, count - 1)
        guard minX <= maxX, minY <= maxY else { return }

        for y in minY...maxY {
            for x in minX...maxX {
                let tile = Tile(z: z, x: x, y: y)
                if let image = Self.images.object(forKey: tile.key) {
                    draw(image, of: tile, in: context)
                } else {
                    request(tile)
                    context.saveGState()
                    context.clip(to: rect(for: tile.mapRect))
                    drawAncestor(of: tile, in: context)
                    drawDescendants(of: tile, levels: Self.descendantLevels, in: context)
                    context.restoreGState()
                }
            }
        }
    }

    /// 이 타일을 덮는 윗단계 타일 가운데 가장 자세한 것을 그린다. 그리는 범위는 부른 쪽이 잘라 둔다.
    private func drawAncestor(of tile: Tile, in context: CGContext) {
        guard tile.z > 0 else { return }
        for levels in 1...min(Self.ancestorLevels, tile.z) {
            let ancestor = tile.ancestor(levels)
            if let image = Self.images.object(forKey: ancestor.key) {
                draw(image, of: ancestor, in: context)
                return
            }
        }
    }

    /// 이 타일 안에 드는 아랫단계 타일 가운데 받아 둔 것을 그린다.
    private func drawDescendants(of tile: Tile, levels: Int, in context: CGContext) {
        guard levels > 0, tile.z < OpenStreetMapTiles.maximumZ else { return }
        for child in tile.children {
            if let image = Self.images.object(forKey: child.key) {
                draw(image, of: child, in: context)
            } else {
                drawDescendants(of: child, levels: levels - 1, in: context)
            }
        }
    }

    private func draw(_ image: CGImage, of tile: Tile, in context: CGContext) {
        // 지도 좌표는 아래로 갈수록 커지므로 그림을 뒤집어 그린다.
        let rect = rect(for: tile.mapRect)
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func request(_ tile: Tile) {
        lock.lock()
        let blocked = loading.contains(tile) || (failures[tile].map { $0.retryAt > Date() } ?? false)
        if !blocked { loading.insert(tile) }
        lock.unlock()
        if blocked { return }

        Task { [weak self] in
            var image: CGImage?
            if let data = try? await OpenStreetMapTiles.data(z: tile.z, x: tile.x, y: tile.y),
               let source = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            if let image {
                Self.images.setObject(image, forKey: tile.key)
            }
            await self?.finish(tile, loaded: image != nil)
        }
    }

    private func finish(_ tile: Tile, loaded: Bool) async {
        var delay: TimeInterval?
        lock.withLock {
            loading.remove(tile)
            if loaded {
                failures[tile] = nil
            } else {
                let count = (failures[tile]?.count ?? 0) + 1
                let wait = Self.retryDelays[min(count, Self.retryDelays.count) - 1]
                failures[tile] = Failure(count: count, retryAt: Date().addingTimeInterval(wait))
                // 처음 몇 번은 스스로 다시 그려 또 받아 본다. 그 뒤로는 지도가 다시 그릴 때 받는다.
                if count < Self.retryDelays.count { delay = wait }
            }
        }
        if !loaded {
            guard let delay else { return }
            try? await Task.sleep(for: .seconds(delay + 0.1))
        }
        await MainActor.run { setNeedsDisplay(tile.mapRect) }
    }
}

extension MKMapView {
    /// OpenStreetMap 기본 지도를 맨 아래에 깔거나 걷는다. 이미 맞게 되어 있으면 그대로 둔다.
    func syncOpenStreetMapOverlay(_ shown: Bool) {
        let current = overlays.compactMap { $0 as? OpenStreetMapTileOverlay }
        if current.isEmpty != shown { return }
        if shown {
            insertOverlay(OpenStreetMapTileOverlay(), at: 0, level: .aboveRoads)
        } else {
            removeOverlays(current)
        }
    }

    /// 깔려 있는 OpenStreetMap 기본 지도의 수(0 또는 1). 그 위에 올릴 오버레이의 자리를 셀 때 쓴다.
    var openStreetMapOverlayCount: Int {
        overlays(in: .aboveRoads).filter { $0 is OpenStreetMapTileOverlay }.count
    }
}

extension MKMapView {
    private static let compassBottomConstraintID = "CourseBoy.compassBottom"

    /// 나침반을 지도 오른쪽 아래에 직접 놓는다. 기본 나침반은 자리를 옮길 수 없어 같은 구석에 띄우는
    /// OpenStreetMap 저작권 표시와 겹치므로, 그 표시가 보이는 동안에는 나침반을 그 위로 올린다.
    func placeCompass(aboveAttribution: Bool) {
        // 저작권 표시는 아래에서 24pt 띄운 16pt 높이라 40pt까지 차지한다. 평소에는 Apple의 '법적 고지'만 피한다.
        let bottomInset: CGFloat = aboveAttribution ? 46 : 24
        if let existing = constraints.first(where: { $0.identifier == Self.compassBottomConstraintID }) {
            existing.constant = -bottomInset
            return
        }
        showsCompass = false
        let compass = MKCompassButton(mapView: self)
        compass.compassVisibility = .adaptive
        compass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(compass)
        let bottom = compass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -bottomInset)
        bottom.identifier = Self.compassBottomConstraintID
        NSLayoutConstraint.activate([
            compass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            bottom
        ])
    }
}

extension View {
    /// OpenStreetMap을 기본 지도로 쓰는 동안 지도 오른쪽 아래에 저작권 표시를 띄운다.
    func openStreetMapAttribution(shown: Bool) -> some View {
        overlay(alignment: .bottomTrailing) {
            if shown {
                Link(OpenStreetMapTiles.attribution, destination: OpenStreetMapTiles.copyrightURL)
                    .font(.system(size: 10))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .padding(.trailing, 8)
                    .padding(.bottom, 24)
                    .help("OpenStreetMap 저작권 안내 열기")
            }
        }
    }
}
