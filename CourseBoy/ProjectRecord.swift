import Foundation
import Combine
import CourseBoyKit

// MARK: - CourseRoutePoint

/// 사용자가 맵 클릭으로 추가한 경유지 (RoutePoint). 섹션(`CourseSection`)에 속한다.
/// 이웃한 두 RoutePoint 사이의 실제 경로는 고른 라우팅 엔진(`CourseRouter`)으로 구해
/// 같은 섹션의 `legs`에 담는다. `legs[i]`가 `routePoints[i]`와 `routePoints[i + 1]`을 잇는다.
struct CourseRoutePoint: Codable, Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    var lat: Double
    var lon: Double
}

// MARK: - CourseCuePoint

/// 큐시트 항목. 경로 위의 특정 지점에 이름/타입/메모를 달아놓는 포인트.
struct CourseCuePoint: Codable, Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    var lat: Double
    var lon: Double
    var name: String = ""
    /// TCX CoursePoint PointType 값 (e.g. "Straight", "Left", "Right", "Summit" …)
    var pointType: String = "Straight"
    var notes: String = ""
    /// 속한 섹션 시작 기준 누적 거리 (미터). 코스 전체 기준 거리는 `ProjectRecord.cuePoints`가 앞 섹션 길이를 더해 만든다.
    var distanceMeters: Double = 0
    init(id: UUID = UUID(), lat: Double, lon: Double, name: String = "", pointType: String = "Straight",
         notes: String = "", distanceMeters: Double = 0) {
        self.id = id; self.lat = lat; self.lon = lon; self.name = name
        self.pointType = pointType; self.notes = notes; self.distanceMeters = distanceMeters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        lat = try c.decode(Double.self, forKey: .lat)
        lon = try c.decode(Double.self, forKey: .lon)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pointType = try c.decodeIfPresent(String.self, forKey: .pointType) ?? "Straight"
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters) ?? 0
    }
}

// MARK: - CourseSegmentSnapshot

/// 코스를 만들 때 선택한 Strava 구간의 복사용 메타데이터 스냅샷.
/// 좌표/고도 스트림은 제외해 CSB 파일 크기가 불필요하게 커지지 않도록 한다.
struct CourseSegmentSnapshot: Codable, Identifiable, Sendable, Equatable {
    var segmentID: String
    var title: String
    var distanceMeters: Double?
    var averageGradePercent: Double?
    var classification: String

    var id: String { segmentID }

    init(
        segmentID: String,
        title: String,
        distanceMeters: Double?,
        averageGradePercent: Double?,
        classification: String
    ) {
        self.segmentID = segmentID
        self.title = title
        self.distanceMeters = distanceMeters
        self.averageGradePercent = averageGradePercent
        self.classification = classification
    }

    init(segment: SegmentInfo) {
        segmentID = segment.segmentID
        let trimmedTitle = segment.name.trimmingCharacters(in: .whitespacesAndNewlines)
        title = trimmedTitle.isEmpty ? "Segment" : trimmedTitle
        distanceMeters = segment.distanceMeters
            ?? segment.distanceKm.map { $0 * 1_000 }
            ?? Self.parseDistanceMeters(segment.distanceText)
        averageGradePercent = Self.firstNumber(in: segment.avgGrade)

        if let category = Classification.normalizeClimbCategory(segment.climbCategory) {
            classification = category == "HC" ? "HC" : "Cat \(category)"
        } else {
            switch Classification.gradeClass(segment.avgGrade) {
            case .up: classification = "오르막"
            case .flat: classification = "평지"
            case .down: classification = "내리막"
            }
        }
    }

    var clipboardText: String {
        let distance = distanceMeters.map { Self.formatDecimal(max(0, $0) / 1_000, maximumFractionDigits: 2) } ?? "-"
        let grade = averageGradePercent.map {
            String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), $0)
        } ?? "-"
        return "\(title)(\(classification))\n\(distance)km, \(grade)%\nhttps://www.strava.com/segments/\(segmentID)"
    }

    private static func parseDistanceMeters(_ text: String?) -> Double? {
        guard let text, let value = firstNumber(in: text) else { return nil }
        return text.lowercased().contains("km") ? value * 1_000 : value
    }

    private static func firstNumber(in text: String?) -> Double? {
        guard let text,
              let range = text.range(of: #"-?\d+(?:\.\d+)?"#, options: .regularExpression)
        else { return nil }
        return Double(text[range])
    }

    private static func formatDecimal(_ value: Double, maximumFractionDigits: Int) -> String {
        var result = String(
            format: "%.*f",
            locale: Locale(identifier: "en_US_POSIX"),
            maximumFractionDigits,
            value
        )
        while result.last == "0" { result.removeLast() }
        if result.last == "." { result.removeLast() }
        return result
    }
}

// MARK: - TrackPointCodable

/// TrackPoint(Sendable, non-Codable)를 저장하기 위한 경량 Codable 래퍼. 시간은 갖지 않는다.
struct TrackPointCodable: Codable, Sendable, Equatable {
    var lat: Double
    var lon: Double
    var ele: Double?
    var cumKm: Double

    init(lat: Double, lon: Double, ele: Double?, cumKm: Double) {
        self.lat = lat
        self.lon = lon
        self.ele = ele
        self.cumKm = cumKm
    }

    /// 시간은 저장하지 않는다. GPX/TCX로 내보낼 때 필요하면 누적거리로 만든다.
    init(_ tp: TrackPoint) {
        lat = tp.lat; lon = tp.lon; ele = tp.ele; cumKm = tp.cumKm
    }

    var asTrackPoint: TrackPoint { TrackPoint(lat: lat, lon: lon, ele: ele, time: nil, cumKm: cumKm) }
}

// MARK: - CourseSection

/// 두 RoutePoint 사이를 잇는 실제 경로 형상.
/// `straight`는 섹션 합치기에서 경로를 찾지 않고 이을 때 생긴다. 경유지를 옮기거나 지워도 경로 엔진으로 다시 구하지 않고 직선으로 둔다.
struct CourseLeg: Codable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case routed
        case straight
    }

    var id: UUID = UUID()
    var kind: Kind = .routed
    var trackPoints: [TrackPointCodable]
}

/// 섹션을 합칠 때 두 섹션 사이(`from` → `to`)를 직선 대신 잇는, 라우팅 엔진이 찾은 경로.
struct CourseMergeBridge: Sendable, Equatable {
    var from: CourseRoutePoint
    var to: CourseRoutePoint
    var trackPoints: [TrackPointCodable]
}

/// 독립적으로 편집할 수 있는 코스의 경로 단위.
/// 섹션 사이에는 암묵적인 연결이 없으며, 합치기할 때만 그 사이를 잇는 leg(직선 또는 찾은 경로)가 생긴다.
struct CourseSection: Codable, Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    var routePoints: [CourseRoutePoint] = []
    var legs: [CourseLeg] = []
    var cuePoints: [CourseCuePoint] = []

    /// 사용자가 붙인 이름. 비어 있으면 화면에서 "섹션 N"으로 보인다.
    var name: String = ""
    /// 맵에 그릴 색(`SectionPalette`의 hex). nil이면 편집을 시작할 때 자동으로 배정한다.
    var colorHex: String?
    /// 선을 칠하는 방식. 단일색상이면 `colorHex`로, 경사도면 경사 색으로 칠한다. CSB에 저장한다.
    var colorMode: RouteColorMode = .solid
    /// 가린 섹션은 맵에 그리지 않는다. 가리면 코스에서도 빠진다(`isCourse`는 꺼진다). CSB에는 그대로 저장한다.
    var isHidden: Bool = false {
        didSet { if isHidden { isCourse = false } }
    }
    /// 코스에 넣는 섹션인지. 켜진 섹션만 고도 차트·총 거리·큐시트·내보내기에 들어간다.
    /// 가린 섹션은 켤 수 없다(켜면 함께 보이게 한다). CSB에는 꺼졌을 때만 `course="false"`로 저장한다.
    var isCourse: Bool = true {
        didSet { if isCourse { isHidden = false } }
    }
    /// 맵에 그릴 선의 불투명도(`opacityRange`). CSB에 저장한다.
    var opacity: Double = 1

    static let opacityRange: ClosedRange<Double> = 0.1 ... 1

    init(
        id: UUID = UUID(),
        routePoints: [CourseRoutePoint] = [],
        legs: [CourseLeg] = [],
        cuePoints: [CourseCuePoint] = [],
        name: String = "",
        colorHex: String? = nil,
        colorMode: RouteColorMode = .solid,
        isHidden: Bool = false,
        isCourse: Bool = true,
        opacity: Double = 1
    ) {
        self.id = id
        self.routePoints = routePoints
        self.legs = legs
        self.cuePoints = cuePoints
        self.name = name
        self.colorHex = colorHex
        self.colorMode = colorMode
        self.isHidden = isHidden
        self.isCourse = isCourse && !isHidden
        self.opacity = Self.clampedOpacity(opacity)
    }

    static func clampedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, opacityRange.lowerBound), opacityRange.upperBound)
    }

    private enum CodingKeys: String, CodingKey {
        case id, routePoints, legs, cuePoints, name, colorHex, colorMode, isHidden, isCourse, opacity
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        routePoints = try container.decode([CourseRoutePoint].self, forKey: .routePoints)
        legs = try container.decode([CourseLeg].self, forKey: .legs)
        cuePoints = try container.decode([CourseCuePoint].self, forKey: .cuePoints)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        // 예전 데이터에는 값이 없다. 알 수 없는 값도 단일색상으로 읽는다.
        colorMode = (try? container.decodeIfPresent(RouteColorMode.self, forKey: .colorMode)) ?? .solid
        isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        // 예전 데이터에는 값이 없다. 그때 가린 섹션은 코스에서도 빠졌으므로 가림 여부로 정한다.
        let isCourse = try container.decodeIfPresent(Bool.self, forKey: .isCourse) ?? !isHidden
        self.isCourse = isCourse && !isHidden
        opacity = Self.clampedOpacity(try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1)
    }

    /// 화면에 보이는 이름. `index`는 코스 안에서의 0-기반 위치.
    func displayName(at index: Int) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "섹션 \(index + 1)" : trimmed
    }

    /// 섹션 내부 트랙포인트. leg 이음새의 중복점은 제거하고 거리를 다시 계산한다.
    var trackPoints: [TrackPoint] {
        var raw: [TrackPointCodable] = []
        for (legIndex, leg) in legs.enumerated() {
            raw.append(contentsOf: legIndex == 0 ? leg.trackPoints : Array(leg.trackPoints.dropFirst()))
        }

        var result: [TrackPoint] = []
        result.reserveCapacity(raw.count)
        var cumKm = 0.0
        for (index, point) in raw.enumerated() {
            if index > 0 {
                let previous = raw[index - 1]
                cumKm += Geo.haversineKm(previous.lat, previous.lon, point.lat, point.lon)
            }
            result.append(TrackPoint(
                lat: point.lat,
                lon: point.lon,
                ele: point.ele,
                time: nil,
                cumKm: cumKm
            ))
        }
        return result
    }

    var distanceKm: Double { trackPoints.last?.cumKm ?? 0 }

    /// straight leg의 양 끝 고도 차이는 실제 지형을 알 수 없으므로 획득고도에서 제외한다.
    var elevationGainM: Double {
        elevationChange.gain
    }

    var elevationLossM: Double {
        elevationChange.loss
    }

    private var elevationChange: (gain: Double, loss: Double) {
        var gain = 0.0
        var loss = 0.0
        for leg in legs where leg.kind != .straight {
            let points = leg.trackPoints
            guard points.count > 1 else { continue }
            for index in 1 ..< points.count {
                guard let previous = points[index - 1].ele, let current = points[index].ele else { continue }
                let difference = current - previous
                gain += max(0, difference)
                loss += max(0, -difference)
            }
        }
        return (gain, loss)
    }
}

/// 섹션에 지정할 수 있는 색 팔레트. 파일에는 hex 문자열로 저장한다.
enum SectionPalette {
    struct Entry: Identifiable, Sendable {
        let name: String
        let hex: String
        var id: String { hex }
    }

    static let entries: [Entry] = [
        Entry(name: "파랑", hex: "#007AFF"),
        Entry(name: "빨강", hex: "#FF3B30"),
        Entry(name: "초록", hex: "#28A745"),
        Entry(name: "주황", hex: "#FF9500"),
        Entry(name: "보라", hex: "#AF52DE"),
        Entry(name: "청록", hex: "#00A3A3"),
        Entry(name: "분홍", hex: "#FF2D8A"),
        Entry(name: "갈색", hex: "#A2704B"),
    ]

    static let defaultHex = entries[0].hex

    /// 이미 쓰인 색을 피해 가장 덜 쓰인 팔레트 색을 고른다(동률이면 팔레트 순서).
    static func nextHex(avoiding used: [String]) -> String {
        let counts = Dictionary(grouping: used.map { $0.uppercased() }, by: { $0 }).mapValues(\.count)
        return entries.min { (counts[$0.hex] ?? 0) < (counts[$1.hex] ?? 0) }?.hex ?? defaultHex
    }

    /// "#RRGGBB" → (r, g, b) 0...1. 형식이 틀리면 nil.
    static func rgb(fromHex hex: String?) -> (red: Double, green: Double, blue: Double)? {
        guard var text = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }
}

struct CourseSectionTrack: Identifiable, Sendable {
    let id: UUID
    let points: [TrackPoint]
    let courseStartKm: Double
}

// MARK: - ProjectCourse

/// 프로젝트 안의 코스 하나. 같은 섹션·이미지를 다른 순서와 구성으로 묶은 것이다.
/// 섹션의 경로·큐·이름·색은 프로젝트가 함께 쓰고, 코스는 레이어 순서와 섹션의 코스 포함 여부, 레이어의 가림만 따로 가진다.
/// 지금 고른 코스의 구성은 `ProjectRecord`의 `sections`·`imageLayers`·`layerOrder`에 풀어져 있어, 화면·내보내기는 그 값만 읽으면 된다.
struct ProjectCourse: Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// 레이어 순서(앞쪽일수록 지도에서 위). 섹션끼리의 순서가 이 코스의 주행 순서다.
    /// 여기에 없는 레이어(이 코스를 고르지 않은 동안 새로 생긴 것)는 가린 채 맨 뒤에 둔다.
    var layerOrder: [UUID] = []
    /// 코스에 넣은 섹션.
    var includedSectionIDs: Set<UUID> = []
    /// 가린 섹션·이미지.
    var hiddenLayerIDs: Set<UUID> = []

    static func defaultName(at index: Int) -> String { "코스 \(index + 1)" }

    /// 지금 화면에 풀어져 있는 구성을 코스로 담는다.
    static func capture(
        id: UUID, name: String,
        sections: [CourseSection], imageLayers: [CourseImageLayer], layerOrder: [UUID]
    ) -> ProjectCourse {
        ProjectCourse(
            id: id,
            name: name,
            layerOrder: ProjectRecord.normalizedLayerOrder(
                layerOrder, sectionIDs: sections.map(\.id), imageIDs: imageLayers.map(\.id)
            ),
            includedSectionIDs: Set(sections.filter(\.isCourse).map(\.id)),
            hiddenLayerIDs: Set(sections.filter(\.isHidden).map(\.id))
                .union(imageLayers.filter { !$0.isVisible }.map(\.id))
        )
    }

    /// 이 코스의 구성을 섹션·이미지에 입히고 레이어 순서를 돌려준다. 섹션 배열은 이 코스의 주행 순서로 다시 놓인다.
    func apply(to sections: inout [CourseSection], imageLayers: inout [CourseImageLayer]) -> [UUID] {
        let known = Set(layerOrder)
        let rank = Dictionary(layerOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // 순서에 없는 섹션은 지금 순서대로 맨 뒤에 둔다.
        sections = sections.enumerated()
            .sorted { lhs, rhs in
                let l = rank[lhs.element.id] ?? Int.max
                let r = rank[rhs.element.id] ?? Int.max
                return l != r ? l < r : lhs.offset < rhs.offset
            }
            .map(\.element)
        for index in sections.indices {
            let id = sections[index].id
            let hidden = !known.contains(id) || hiddenLayerIDs.contains(id)
            sections[index].isHidden = hidden
            sections[index].isCourse = !hidden && includedSectionIDs.contains(id)
        }
        for index in imageLayers.indices {
            let id = imageLayers[index].id
            imageLayers[index].isVisible = known.contains(id) && !hiddenLayerIDs.contains(id)
        }
        return ProjectRecord.normalizedLayerOrder(
            layerOrder, sectionIDs: sections.map(\.id), imageIDs: imageLayers.map(\.id)
        )
    }
}

// MARK: - ProjectRecord

/// CSB 문서 하나에 담기는 프로젝트. 직접 만들거나 RouteRecord에서 만든다.
final class ProjectRecord: ObservableObject, Identifiable {
    @Published var id: UUID = UUID()
    @Published var createdAt: Date = Date()

    /// 순서가 곧 코스 진행 순서다. 섹션끼리의 레이어 순서도 이를 따른다(앞쪽 섹션일수록 맵에서 위에 그려진다. 이미지와 섞인 순서는 `layerOrder`). 빈 코스도 편집을 위해 빈 섹션 하나를 유지한다.
    @Published var sections: [CourseSection] = [CourseSection()]

    /// "프로젝트로 만들기" 출처 RouteRecord.routeID. 직접 생성이면 nil.
    @Published var sourceRouteID: String?

    /// TCX·GPX 가져오기로 만든 경우 원본 파일 경로. 직접 만들었거나 파일을 문서로 바로 열었거나 Strava 경로에서 만들었으면 nil.
    @Published var sourceFilePath: String?

    /// "프로젝트 만들기"에서 선택한 Strava 구간 정보. CSB 저장 및 클립보드 복사에 사용한다.
    @Published var segmentSnapshots: [CourseSegmentSnapshot] = []

    /// 지도에 깔아 보는 외부 이미지들. 앞쪽일수록 위에 그린다(섹션과 섞인 순서는 `layerOrder`). CSB에는 파일 경로·북마크와 배치만 저장한다.
    @Published var imageLayers: [CourseImageLayer] = []

    /// 섹션과 이미지를 섞은 레이어 목록의 순서(id). 앞쪽일수록 지도에서 위에 그린다.
    /// 섹션끼리의 순서는 언제나 `sections` 순서(주행 순서)와 같다. 읽을 때는 `orderedLayerIDs`를 쓴다.
    /// 프로젝트 창에서는 `ProjectEditorDraft`가 이 값을 고친다.
    @Published var layerOrder: [UUID] = []

    /// 프로젝트의 코스들. 지금 고른 코스(`currentCourseID`)의 구성은 위의 `sections`·`imageLayers`·`layerOrder`에 풀어져 있고,
    /// 여기 든 그 코스의 값은 낡았을 수 있다. 저장할 때는 `resolvedCourses`를 쓴다.
    /// 언제나 하나 이상이다. 코스 정보가 없던 파일(예전 CSB, TCX·GPX)은 파일의 제목을 이름으로 한 코스 하나로 읽는다.
    @Published var courses: [ProjectCourse] = []
    @Published var currentCourseID: UUID?

    /// 지금 고른 코스의 이름. 내보내는 파일과 공유 이미지의 제목으로 쓴다.
    var currentCourseName: String {
        courses.first { $0.id == currentCourseID }?.name ?? courses.first?.name ?? ""
    }

    /// 지금 고른 코스를 화면에 풀어져 있는 구성으로 새로 담은 코스 목록.
    var resolvedCourses: [ProjectCourse] {
        courses.map { course in
            guard course.id == currentCourseID else { return course }
            return ProjectCourse.capture(
                id: course.id, name: course.name,
                sections: sections, imageLayers: imageLayers, layerOrder: layerOrder
            )
        }
    }

    /// `layerOrder`를 지금의 섹션·이미지에 맞춰 정리한 순서.
    var orderedLayerIDs: [UUID] {
        Self.normalizedLayerOrder(
            layerOrder,
            sectionIDs: sections.map(\.id),
            imageIDs: imageLayers.map(\.id)
        )
    }

    /// 레이어 순서를 섹션·이미지 목록에 맞춘다.
    /// - 없는 id와 겹친 id는 뺀다.
    /// - 섹션 자리는 그대로 두고 그 자리에 `sectionIDs`를 차례로 채운다. 섹션끼리의 순서는 `sectionIDs`가 정한다.
    /// - 순서에 없던 섹션은 `sectionIDs`에서 바로 앞 섹션의 자리 뒤에(첫 섹션이면 첫 섹션 자리 앞에) 끼운다.
    ///   나누거나 복제한 섹션이 원래 섹션 바로 아래에 오게 하려는 것이다.
    /// - 순서에 없던 이미지는 맨 뒤(지도에서 맨 아래)에 붙인다.
    ///   순서가 비어 있으면(예전 파일) 섹션 다음에 이미지가 오므로 이미지가 모든 섹션 밑에 깔린다.
    static func normalizedLayerOrder(_ order: [UUID], sectionIDs: [UUID], imageIDs: [UUID]) -> [UUID] {
        let sectionSet = Set(sectionIDs)
        let imageSet = Set(imageIDs)
        var seen: Set<UUID> = []
        var slots: [UUID] = order.filter { id in
            (sectionSet.contains(id) || imageSet.contains(id)) && seen.insert(id).inserted
        }

        for (index, id) in sectionIDs.enumerated() where !seen.contains(id) {
            let insertAt: Int
            if index > 0, let previous = slots.firstIndex(of: sectionIDs[index - 1]) {
                insertAt = previous + 1
            } else {
                insertAt = slots.firstIndex { sectionSet.contains($0) } ?? 0
            }
            slots.insert(id, at: insertAt)
            seen.insert(id)
        }

        // 섹션 자리를 `sectionIDs` 순서로 다시 채워 섹션끼리의 순서를 맞춘다.
        var nextSection = sectionIDs.makeIterator()
        for index in slots.indices where sectionSet.contains(slots[index]) {
            if let id = nextSection.next() { slots[index] = id }
        }

        slots.append(contentsOf: imageIDs.filter { !seen.contains($0) })
        return slots
    }

    /// - Parameter courseName: 첫 코스의 이름. 프로젝트에는 따로 제목이 없고, 내보내기·공유에는 코스 이름을 쓴다.
    init(courseName: String, sourceRouteID: String? = nil, sourceFilePath: String? = nil) {
        let trimmed = courseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let course = ProjectCourse(name: trimmed.isEmpty ? ProjectCourse.defaultName(at: 0) : trimmed)
        courses = [course]
        currentCourseID = course.id
        self.sourceRouteID = sourceRouteID
        self.sourceFilePath = sourceFilePath
    }

    // MARK: - 편의 계산

    /// 기존 단일 섹션 생성 코드를 위한 호환 접근자.
    /// 다중 섹션 편집은 반드시 `sections`를 직접 변경한다.
    var routePoints: [CourseRoutePoint] {
        get { sections.flatMap(\.routePoints) }
        set {
            ensureLegacySection()
            sections[0].routePoints = newValue
        }
    }

    var trackSegments: [[TrackPointCodable]] {
        get { sections.flatMap { $0.legs.map(\.trackPoints) } }
        set {
            ensureLegacySection()
            sections[0].legs = newValue.map { CourseLeg(kind: .routed, trackPoints: $0) }
        }
    }

    /// 표시/내보내기용 코스 누적 거리 큐 목록.
    var cuePoints: [CourseCuePoint] {
        get {
            var offsetMeters = 0.0
            var result: [CourseCuePoint] = []
            for section in courseSections {
                result.append(contentsOf: section.cuePoints.map { cue in
                    var copy = cue
                    copy.distanceMeters += offsetMeters
                    return copy
                })
                offsetMeters += section.distanceKm * 1000
            }
            return result.sorted { $0.distanceMeters < $1.distanceMeters }
        }
        set {
            ensureLegacySection()
            sections[0].cuePoints = newValue.sorted { $0.distanceMeters < $1.distanceMeters }
        }
    }

    /// 코스에 넣은 섹션. 총 거리·트랙·큐·내보내기는 이 섹션들만으로 만든다.
    var courseSections: [CourseSection] {
        sections.filter(\.isCourse)
    }

    private func ensureLegacySection() {
        if sections.count != 1 {
            sections = [CourseSection()]
        }
    }

    var sectionTracks: [CourseSectionTrack] {
        var offset = 0.0
        return courseSections.map { section in
            let track = CourseSectionTrack(id: section.id, points: section.trackPoints, courseStartKm: offset)
            offset += section.distanceKm
            return track
        }
    }

    /// `sectionTracks`·`adjustedSectionTrackPoints`와 같은 순서의 섹션 색.
    /// 색이 아직 없는 섹션(편집한 적 없는 파일)은 프로젝트 화면과 같은 규칙으로 팔레트에서 배정한다.
    var courseSectionColorHexes: [String?] {
        zip(sections, resolvedSectionColorHexes)
            .filter { $0.0.isCourse }
            .map { Optional($0.1) }
    }

    /// `courseSectionColorHexes`와 같은 순서의 섹션 색 방식.
    var courseSectionColorModes: [RouteColorMode] {
        courseSections.map(\.colorMode)
    }

    /// 모든 섹션의 색(`sections`와 같은 순서). 색이 없는 섹션은 팔레트에서 배정한다.
    var resolvedSectionColorHexes: [String] {
        var assigned = sections.map(\.colorHex)
        for index in assigned.indices where SectionPalette.rgb(fromHex: assigned[index]) == nil {
            assigned[index] = SectionPalette.nextHex(avoiding: assigned.compactMap { $0 })
        }
        return assigned.map { $0 ?? SectionPalette.defaultHex }
    }

    var adjustedSectionTrackPoints: [[TrackPoint]] {
        sectionTracks.map { track in
            track.points.map { point in
                TrackPoint(
                    lat: point.lat, lon: point.lon, ele: point.ele, time: point.time,
                    cumKm: track.courseStartKm + point.cumKm
                )
            }
        }
    }

    /// 표시/내보내기 호환용 평탄 트랙. 섹션 사이 공간 거리는 더하지 않는다.
    var allTrackPoints: [TrackPoint] {
        var result: [TrackPoint] = []
        var offset = 0.0
        for section in courseSections {
            for point in section.trackPoints {
                result.append(TrackPoint(
                    lat: point.lat,
                    lon: point.lon,
                    ele: point.ele,
                    time: point.time,
                    cumKm: offset + point.cumKm
                ))
            }
            offset += section.distanceKm
        }
        return result
    }

    /// 총 거리 (km).
    var totalDistanceKm: Double {
        courseSections.reduce(0) { $0 + $1.distanceKm }
    }

    /// 획득고도 (m). 고도 데이터가 없으면 0.
    var totalElevationGainM: Double {
        courseSections.reduce(0) { $0 + $1.elevationGainM }
    }

    var totalElevationLossM: Double {
        courseSections.reduce(0) { $0 + $1.elevationLossM }
    }

    var segmentClipboardText: String {
        segmentSnapshots.map(\.clipboardText).joined(separator: "\n\n")
    }
}
