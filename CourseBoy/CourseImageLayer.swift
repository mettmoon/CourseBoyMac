import AppKit
import CourseBoyMapFile
import ImageIO
import MapKit
import UniformTypeIdentifiers

// MARK: - CourseImageLayer

/// 코스 지도 밑에 깔아 보는 외부 이미지 한 장(대회 안내 지도, 스캔한 지도 등).
/// 땅 위의 자리(가운데 좌표·가로 길이·회전)에 붙어 있어 지도를 확대하면 함께 커진다.
/// 이미지 파일은 복사하지 않고 경로와 북마크만 CSB에 저장한다.
struct CourseImageLayer: Identifiable, Equatable, Sendable {
    var id = UUID()
    /// 이미지 파일의 경로. 목록 이름과 다시 연결할 때의 안내에 쓴다.
    var filePath: String
    /// 샌드박스에서 다음 실행 때도 파일을 읽기 위한 보안 범위 북마크.
    var bookmark: Data?
    var name: String
    var centerLat = 0.0
    var centerLon = 0.0
    /// 이미지 가로변의 실제 길이(m). 0이면 아직 자리를 잡지 않은 것으로, 지도가 보이는 화면에 맞춰 놓는다.
    var widthMeters = 0.0
    /// 세로 ÷ 가로. 크기를 바꿔도 유지한다.
    var aspect = 1.0
    /// 시계 방향 회전(도).
    var rotationDegrees = 0.0
    /// 불투명도(0.05...1).
    var opacity = 0.6
    var isVisible = true

    static let widthRange: ClosedRange<Double> = 10...5_000_000
    static let opacityRange: ClosedRange<Double> = 0.05...1

    var isPlaced: Bool { widthMeters > 0 }

    var center: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon)
    }

    var centerMapPoint: MKMapPoint { MKMapPoint(center) }

    /// 지도 좌표(MKMapPoint) 단위의 가로·세로.
    var mapSize: (width: Double, height: Double) {
        let width = widthMeters * MKMapPointsPerMeterAtLatitude(centerLat)
        return (width, width * aspect)
    }

    var rotationRadians: Double { rotationDegrees * .pi / 180 }

    /// 회전까지 입힌 네 모서리. 왼쪽 위에서 시계 방향 순서다.
    var cornerMapPoints: [MKMapPoint] {
        let size = mapSize
        let center = centerMapPoint
        let (sinT, cosT) = (sin(rotationRadians), cos(rotationRadians))
        let halves: [(Double, Double)] = [
            (-size.width / 2, -size.height / 2), (size.width / 2, -size.height / 2),
            (size.width / 2, size.height / 2), (-size.width / 2, size.height / 2),
        ]
        // 지도 좌표는 y가 남쪽으로 커지므로 이 회전은 화면에서 시계 방향이다.
        return halves.map { x, y in
            MKMapPoint(x: center.x + x * cosT - y * sinT, y: center.y + x * sinT + y * cosT)
        }
    }

    var boundingMapRect: MKMapRect {
        let corners = cornerMapPoints
        let xs = corners.map(\.x), ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func contains(_ point: MKMapPoint) -> Bool {
        let size = mapSize
        let center = centerMapPoint
        let (dx, dy) = (point.x - center.x, point.y - center.y)
        let (sinT, cosT) = (sin(rotationRadians), cos(rotationRadians))
        // 회전을 되돌려 이미지 기준 좌표로 본다.
        let localX = dx * cosT + dy * sinT
        let localY = -dx * sinT + dy * cosT
        return abs(localX) <= size.width / 2 && abs(localY) <= size.height / 2
    }

    /// 보이는 화면 가운데에, 화면의 70% 안에 들어가는 크기로 놓은 레이어. 회전은 그대로 둔다.
    func placed(in visible: MKMapRect) -> CourseImageLayer {
        var result = self
        let center = MKMapPoint(x: visible.midX, y: visible.midY).coordinate
        result.centerLat = center.latitude
        result.centerLon = center.longitude
        var width = visible.width * 0.7
        if width * aspect > visible.height * 0.7 {
            width = visible.height * 0.7 / max(aspect, 0.0001)
        }
        let meters = width / MKMapPointsPerMeterAtLatitude(center.latitude)
        result.widthMeters = min(max(meters, Self.widthRange.lowerBound), Self.widthRange.upperBound)
        return result
    }

    /// 이미지 파일로 새 레이어를 만든다. 읽을 수 없는 파일이면 nil. 자리는 지도가 잡는다.
    static func make(from url: URL) -> CourseImageLayer? {
        guard let image = CourseImageLayerStore.loadImage(at: url) else { return nil }
        let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let layer = CourseImageLayer(
            filePath: url.standardizedFileURL.path,
            bookmark: bookmark,
            name: url.deletingPathExtension().lastPathComponent,
            aspect: Double(image.height) / Double(max(image.width, 1))
        )
        CourseImageLayerStore.shared.store(image, for: layer)
        return layer
    }

    /// 파일 이름으로 보아 이미지인지.
    static func isImageFile(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .image) ?? false
    }
}

// MARK: - CourseImageLayerStore

/// 이미지 레이어의 그림을 읽어 기억해 둔다. 메인 스레드에서만 쓴다.
final class CourseImageLayerStore {
    static let shared = CourseImageLayerStore()

    /// 지도에 그릴 때의 가장 긴 변(px). 더 큰 이미지는 줄여 읽는다.
    private static let maxPixelSize = 4096

    private var images: [String: CGImage] = [:]
    private var failedKeys: Set<String> = []

    /// 파일을 다시 연결하면 경로가 바뀌므로 경로까지 열쇠에 넣는다.
    private func key(for layer: CourseImageLayer) -> String {
        "\(layer.id.uuidString)|\(layer.filePath)"
    }

    func store(_ image: CGImage, for layer: CourseImageLayer) {
        images[key(for: layer)] = image
        failedKeys.remove(key(for: layer))
    }

    /// 레이어의 그림. 파일을 찾을 수 없거나 읽을 수 없으면 nil.
    func image(for layer: CourseImageLayer) -> CGImage? {
        let key = key(for: layer)
        if let image = images[key] { return image }
        if failedKeys.contains(key) { return nil }

        var image: CGImage?
        var isStale = false
        if let bookmark = layer.bookmark,
           let url = try? URL(
               resolvingBookmarkData: bookmark,
               options: [.withSecurityScope],
               relativeTo: nil,
               bookmarkDataIsStale: &isStale
           ) {
            let scoped = url.startAccessingSecurityScopedResource()
            image = Self.loadImage(at: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        if image == nil {
            image = Self.loadImage(at: URL(fileURLWithPath: layer.filePath))
        }

        if let image {
            images[key] = image
        } else {
            failedKeys.insert(key)
        }
        return image
    }

    func isMissing(_ layer: CourseImageLayer) -> Bool {
        image(for: layer) == nil
    }

    static func loadImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // 사진의 방향 정보(EXIF)를 반영한다.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - 지도 오버레이

/// 이미지 레이어 한 장의 지도 오버레이.
/// 자리를 옮길 때마다 지도에서 뺐다 넣지 않도록 범위는 전 세계로 두고, 그릴 때 실제 자리를 따진다.
final class CourseImageOverlay: NSObject, MKOverlay {
    let image: CGImage
    private let lock = NSLock()
    private var storedLayer: CourseImageLayer

    init(layer: CourseImageLayer, image: CGImage) {
        self.storedLayer = layer
        self.image = image
    }

    /// 렌더러는 다른 스레드에서 읽는다.
    var layer: CourseImageLayer {
        get { lock.withLock { storedLayer } }
        set { lock.withLock { storedLayer = newValue } }
    }

    var coordinate: CLLocationCoordinate2D { layer.center }
    var boundingMapRect: MKMapRect { .world }
}

final class CourseImageOverlayRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? CourseImageOverlay else { return }
        let layer = overlay.layer
        guard layer.isPlaced, layer.boundingMapRect.intersects(mapRect) else { return }

        let size = layer.mapSize
        let center = point(for: layer.centerMapPoint)
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: layer.rotationRadians)
        // 렌더러 좌표는 y가 아래로 커지므로 그림을 뒤집어 그린다.
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .medium
        context.draw(
            overlay.image,
            in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        )
        context.restoreGState()
    }
}

extension MKMapView {
    var imageLayerOverlays: [CourseImageOverlay] {
        overlays.compactMap { $0 as? CourseImageOverlay }
    }

    /// 이미지 레이어를 기본 지도(와 사용자 지도 파일) 바로 위에 깐다.
    /// 목록 위쪽 레이어가 위에 온다. 코스 화면은 그린 뒤 섹션 선과 섞어 다시 쌓는다(`arrangeLayers`). `live`는 지도에서 끌고 있는 레이어로, 끄는 동안의 자리를 그대로 둔다.
    /// 아직 자리를 잡지 않은 레이어는 `onPlace`가 있으면 보이는 화면에 맞춰 놓고 알린다.
    func syncImageLayers(
        _ layers: [CourseImageLayer],
        live: CourseImageLayer? = nil,
        onPlace: ((CourseImageLayer) -> Void)? = nil
    ) {
        var drawable: [(layer: CourseImageLayer, image: CGImage)] = []
        for var layer in layers where layer.isVisible {
            if let live, live.id == layer.id { layer = live }
            guard let image = CourseImageLayerStore.shared.image(for: layer) else { continue }
            if !layer.isPlaced {
                guard let onPlace, bounds.width > 1, bounds.height > 1 else { continue }
                layer = layer.placed(in: visibleMapRect)
                let placed = layer
                // 화면 갱신 도중에 상태를 바꾸지 않도록 한 박자 늦춘다.
                DispatchQueue.main.async { onPlace(placed) }
            }
            drawable.append((layer, image))
        }

        let current = imageLayerOverlays
        let sameSet = current.count == drawable.count
            // 지도의 오버레이는 아래에서 위 순서라 목록(위에서 아래)과 거꾸로다.
            && zip(current, drawable.reversed()).allSatisfy { $0.layer.id == $1.layer.id && $0.image === $1.image }
        if sameSet {
            for (overlay, item) in zip(current, drawable.reversed()) where overlay.layer != item.layer {
                let old = overlay.layer
                overlay.layer = item.layer
                guard let renderer = renderer(for: overlay) else { continue }
                renderer.alpha = CGFloat(item.layer.opacity)
                var geometryOld = old, geometryNew = item.layer
                geometryOld.opacity = 1; geometryNew.opacity = 1
                if geometryOld != geometryNew { renderer.setNeedsDisplay() }
            }
            return
        }

        removeOverlays(current)
        // 사용자 지도 파일 오버레이 바로 위에 끼운다. 같은 자리에 차례로 넣으면 먼저 넣은 것이 위로 밀린다.
        let index = overlays(in: .aboveRoads).filter { $0 is GarminTileOverlay }.count
        for item in drawable {
            insertOverlay(CourseImageOverlay(layer: item.layer, image: item.image), at: index, level: .aboveRoads)
        }
    }

    func makeImageLayerRenderer(for overlay: CourseImageOverlay) -> MKOverlayRenderer {
        let renderer = CourseImageOverlayRenderer(overlay: overlay)
        renderer.alpha = CGFloat(overlay.layer.opacity)
        return renderer
    }
}

// MARK: - 지도에서 직접 조절

/// 고른 이미지 레이어의 테두리와 손잡이를 지도 위에 그린다. 마우스는 받지 않고 지도로 넘긴다.
final class CourseImageHandlesView: NSView {
    struct Geometry {
        /// 화면 좌표의 네 모서리(왼쪽 위에서 시계 방향).
        var corners: [CGPoint]
        /// 회전 손잡이.
        var knob: CGPoint
        var topMiddle: CGPoint
    }

    static let cornerSize: CGFloat = 10
    static let knobRadius: CGFloat = 6

    var geometry: Geometry? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let geometry, geometry.corners.count == 4 else { return }
        let accent = NSColor.controlAccentColor

        let outline = NSBezierPath()
        outline.move(to: geometry.corners[0])
        geometry.corners.dropFirst().forEach { outline.line(to: $0) }
        outline.close()
        outline.lineWidth = 3
        NSColor.white.withAlphaComponent(0.9).setStroke()
        outline.stroke()
        outline.lineWidth = 1.5
        accent.setStroke()
        outline.stroke()

        let stem = NSBezierPath()
        stem.move(to: geometry.topMiddle)
        stem.line(to: geometry.knob)
        stem.lineWidth = 1.5
        stem.stroke()

        for corner in geometry.corners {
            let size = Self.cornerSize
            let handle = NSBezierPath(
                rect: NSRect(x: corner.x - size / 2, y: corner.y - size / 2, width: size, height: size)
            )
            NSColor.white.setFill()
            handle.fill()
            handle.lineWidth = 1.5
            handle.stroke()
        }

        let radius = Self.knobRadius
        let knob = NSBezierPath(ovalIn: NSRect(
            x: geometry.knob.x - radius, y: geometry.knob.y - radius, width: radius * 2, height: radius * 2
        ))
        accent.setFill()
        knob.fill()
        NSColor.white.setStroke()
        knob.lineWidth = 1.5
        knob.stroke()
    }
}

/// 고른 이미지 레이어를 지도에서 끌어 옮기고(안쪽), 크기를 바꾸고(모서리), 돌리는(위 손잡이) 조작.
/// 끄는 동안에는 오버레이만 바로 고치고, 손을 떼면 `onCommit`으로 한 번 알린다.
final class CourseImageLayerManipulator {
    private enum Mode { case move, resize, rotate }

    private struct Drag {
        var mode: Mode
        var start: CourseImageLayer
        var origin: MKMapPoint
    }

    weak var map: MKMapView?
    let handlesView = CourseImageHandlesView()
    var onCommit: ((CourseImageLayer) -> Void)?
    /// true를 돌려주면 그 자리(지도 뷰 좌표)에서 누른 것은 이미지 조작으로 받지 않고 지도에 넘긴다.
    /// 코스 화면에서 RoutePoint 끌기·화면 이동·줌 드래그와 겹치지 않게 하는 데 쓴다.
    var shouldIgnore: ((CGPoint) -> Bool)?

    /// 지금 고른 레이어. 끄는 동안에는 끌고 있는 자리다.
    private(set) var layer: CourseImageLayer?
    private var drag: Drag?
    private var scrollWasEnabled = true

    /// 회전 손잡이가 윗변에서 떨어진 거리(pt).
    private static let knobDistance: CGFloat = 24
    private static let hitRadius: CGFloat = 9

    /// 끌고 있는 레이어. 끄는 도중 화면이 갱신돼도 자리가 되돌아가지 않게 하는 데 쓴다.
    var liveLayer: CourseImageLayer? { drag == nil ? nil : layer }

    func attach(to map: MKMapView) {
        self.map = map
        handlesView.frame = map.bounds
        handlesView.autoresizingMask = [.width, .height]
        map.addSubview(handlesView)
    }

    func detach() {
        handlesView.removeFromSuperview()
        onCommit = nil
        shouldIgnore = nil
        map = nil
    }

    /// 고른 레이어를 맞춘다. 끄는 도중에는 끄는 쪽이 우선이다.
    func select(_ layer: CourseImageLayer?) {
        guard drag == nil else { return }
        let usable = layer.flatMap { $0.isVisible && $0.isPlaced ? $0 : nil }
        guard usable != self.layer else { return }
        self.layer = usable
        refreshHandles()
    }

    func refreshHandles() {
        handlesView.geometry = geometry()
    }

    private func geometry() -> CourseImageHandlesView.Geometry? {
        guard let map, let layer else { return nil }
        let corners = layer.cornerMapPoints.map { map.convert($0.coordinate, toPointTo: handlesView) }
        let center = map.convert(layer.center, toPointTo: handlesView)
        let topMiddle = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
        let (dx, dy) = (topMiddle.x - center.x, topMiddle.y - center.y)
        let length = max(hypot(dx, dy), 0.001)
        let knob = CGPoint(
            x: topMiddle.x + dx / length * Self.knobDistance,
            y: topMiddle.y + dy / length * Self.knobDistance
        )
        return .init(corners: corners, knob: knob, topMiddle: topMiddle)
    }

    private func mapPoint(at point: CGPoint) -> MKMapPoint? {
        guard let map else { return nil }
        return MKMapPoint(map.convert(point, toCoordinateFrom: map))
    }

    /// 지도 뷰 좌표의 `point`에서 누른 것이 이미지 조작이면 시작하고 true를 돌려준다.
    func mouseDown(at point: CGPoint) -> Bool {
        guard let map, let layer, let geometry = geometry(), let origin = mapPoint(at: point) else { return false }
        if shouldIgnore?(point) == true { return false }
        let local = handlesView.convert(point, from: map)
        func hits(_ target: CGPoint) -> Bool {
            hypot(target.x - local.x, target.y - local.y) <= Self.hitRadius
        }

        let mode: Mode
        if hits(geometry.knob) {
            mode = .rotate
        } else if geometry.corners.contains(where: hits) {
            mode = .resize
        } else if layer.contains(origin) {
            mode = .move
        } else {
            return false
        }
        drag = Drag(mode: mode, start: layer, origin: origin)
        // 끄는 동안 지도가 따라 움직이지 않게 한다.
        scrollWasEnabled = map.isScrollEnabled
        map.isScrollEnabled = false
        return true
    }

    /// `snaps`(shift)면 회전을 15° 단위로 맞춘다.
    func mouseDragged(to point: CGPoint, snaps: Bool) {
        guard let drag, let current = mapPoint(at: point) else { return }
        var updated = drag.start
        let center = drag.start.centerMapPoint
        switch drag.mode {
        case .move:
            let moved = MKMapPoint(
                x: center.x + current.x - drag.origin.x,
                y: center.y + current.y - drag.origin.y
            ).coordinate
            updated.centerLat = min(max(moved.latitude, -85), 85)
            updated.centerLon = moved.longitude
        case .resize:
            let startDistance = hypot(drag.origin.x - center.x, drag.origin.y - center.y)
            guard startDistance > 0 else { return }
            let scale = hypot(current.x - center.x, current.y - center.y) / startDistance
            updated.widthMeters = min(
                max(drag.start.widthMeters * scale, CourseImageLayer.widthRange.lowerBound),
                CourseImageLayer.widthRange.upperBound
            )
        case .rotate:
            let startAngle = atan2(drag.origin.y - center.y, drag.origin.x - center.x)
            let angle = atan2(current.y - center.y, current.x - center.x)
            var degrees = drag.start.rotationDegrees + (angle - startAngle) * 180 / .pi
            if snaps { degrees = (degrees / 15).rounded() * 15 }
            updated.rotationDegrees = Self.normalizedDegrees(degrees)
        }
        apply(updated)
    }

    func mouseUp() {
        guard let drag else { return }
        self.drag = nil
        map?.isScrollEnabled = scrollWasEnabled
        if let layer, layer != drag.start {
            onCommit?(layer)
        }
    }

    private func apply(_ updated: CourseImageLayer) {
        layer = updated
        refreshHandles()
        guard let map, let overlay = map.imageLayerOverlays.first(where: { $0.layer.id == updated.id }) else { return }
        overlay.layer = updated
        map.renderer(for: overlay)?.setNeedsDisplay()
    }

    /// -180...180 범위로 맞춘 각도.
    static func normalizedDegrees(_ degrees: Double) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value
    }
}
