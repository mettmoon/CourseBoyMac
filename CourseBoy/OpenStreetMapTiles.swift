import SwiftUI
import MapKit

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

    /// 타일 한 장의 PNG 데이터.
    static func data(z: Int, x: Int, y: Int) async throws -> Data {
        guard let url = url(z: z, x: x, y: y) else { throw LoadError.badResponse }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
            throw LoadError.badResponse
        }
        return data
    }
}

/// Apple 지도 대신 까는 OpenStreetMap 기본 지도.
final class OpenStreetMapTileOverlay: MKTileOverlay {
    init() {
        super.init(urlTemplate: nil)
        canReplaceMapContent = true
        maximumZ = OpenStreetMapTiles.maximumZ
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
