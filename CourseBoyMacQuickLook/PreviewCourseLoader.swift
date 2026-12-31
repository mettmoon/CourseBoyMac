import CoursePreviewCore
import Foundation

/// 미리보기에 보여 줄 코스들과 처음 고를 코스.
struct PreviewCourses {
    var courses: [LoadedCourse]
    var initialIndex: Int
}

/// 파일을 코스 단위로 읽는다.
/// CSB 프로젝트는 코스마다 섹션의 순서와 포함 여부가 달라서, 코스별로 그 코스에 넣은 섹션만 그 순서로 이어 붙인다.
/// 코스 정보가 없는 CSB는 섹션 속성(가림·코스 포함)으로 코스 하나를 만든다.
/// TCX·GPX와 읽지 못한 CSB는 `RouteFileLoader`가 읽은 코스 하나를 그대로 쓴다.
enum PreviewCourseLoader {
    static func load(from url: URL) throws -> PreviewCourses {
        if url.pathExtension.lowercased() == "csb", let courses = loadProject(from: url) {
            return courses
        }
        return PreviewCourses(courses: [try RouteFileLoader.load(from: url)], initialIndex: 0)
    }

    // MARK: - CSB 프로젝트

    private struct Section {
        var id: UUID?
        var isHidden: Bool
        var isCourse: Bool
        var points: [(lat: Double, lon: Double, ele: Double?)]
        var cues: [CourseCuePoint]
    }

    private static func loadProject(from url: URL) -> PreviewCourses? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
              let document = try? XMLDocument(data: data),
              let root = document.rootElement(), root.localName == "CoursePlan",
              // v1에는 섹션이 없다. 그런 파일은 `RouteFileLoader`에 맡긴다.
              let sectionsElement = child(of: root, named: "Sections") else { return nil }

        let sections = children(of: sectionsElement, named: "Section").map(parseSection)
        let fileTitle = text(of: child(of: child(of: root, named: "Metadata"), named: "Title"))
            ?? url.deletingPathExtension().lastPathComponent

        let coursesElement = child(of: root, named: "Courses")
        let courseElements = children(of: coursesElement, named: "Course")
        guard !courseElements.isEmpty else {
            // 코스 정보가 없는 파일: 파일 순서대로, 코스에 넣은 섹션만 잇는다.
            let course = makeCourse(title: fileTitle, sections: sections.filter(\.isCourse), sourceURL: url)
            return course.trackPoints.isEmpty ? nil : PreviewCourses(courses: [course], initialIndex: 0)
        }

        let sectionsByID = Dictionary(
            sections.compactMap { section in section.id.map { ($0, section) } },
            uniquingKeysWith: { first, _ in first }
        )
        let currentID = coursesElement?.attribute(forName: "current")?.stringValue
        var initialIndex = 0
        let courses = courseElements.enumerated().map { index, element in
            if let currentID, element.attribute(forName: "id")?.stringValue == currentID { initialIndex = index }
            // 코스의 레이어 순서에서 코스에 넣은 섹션만 고른다. 섹션끼리의 순서가 주행 순서다.
            let included = children(of: element, named: "Layer").compactMap { layer -> Section? in
                guard layer.attribute(forName: "course")?.stringValue == "true",
                      layer.attribute(forName: "hidden")?.stringValue != "true",
                      let id = layer.attribute(forName: "ref")?.stringValue.flatMap(UUID.init(uuidString:)) else { return nil }
                return sectionsByID[id]
            }
            let name = element.attribute(forName: "name")?.stringValue ?? ""
            return makeCourse(title: name.isEmpty ? "코스 \(index + 1)" : name, sections: included, sourceURL: url)
        }
        // 어느 코스에도 경로가 없으면 예전 방식으로 읽어 본다.
        guard courses.contains(where: { !$0.trackPoints.isEmpty }) else { return nil }
        return PreviewCourses(courses: courses, initialIndex: initialIndex)
    }

    /// 섹션들을 순서대로 이어 코스 하나로 만든다. 거리는 코스 처음부터 누적하고, 섹션 사이의 빈 곳은 거리에 넣지 않는다.
    private static func makeCourse(title: String, sections: [Section], sourceURL: URL) -> LoadedCourse {
        var trackPoints: [TrackPoint] = []
        var cuePoints: [CourseCuePoint] = []
        var offsetKm = 0.0
        for (sectionIndex, section) in sections.enumerated() {
            var km = 0.0
            for (index, point) in section.points.enumerated() {
                if index > 0 {
                    let previous = section.points[index - 1]
                    km += Geo.haversineKm(previous.lat, previous.lon, point.lat, point.lon)
                }
                // 섹션이 바뀌는 곳에서 지도의 선이 끊기도록 섹션 번호를 붙인다.
                trackPoints.append(TrackPoint(
                    lat: point.lat, lon: point.lon, ele: point.ele, time: nil,
                    cumKm: offsetKm + km, sectionIndex: sectionIndex
                ))
            }
            cuePoints.append(contentsOf: section.cues.map { cue in
                var copy = cue
                copy.distanceMeters += offsetKm * 1000
                return copy
            })
            offsetKm += km
        }

        var endpoints: [CourseRoutePoint] = []
        if let first = trackPoints.first, let last = trackPoints.last {
            endpoints = [
                CourseRoutePoint(lat: first.lat, lon: first.lon),
                CourseRoutePoint(lat: last.lat, lon: last.lon),
            ]
        }
        return LoadedCourse(
            title: title,
            sourceURL: sourceURL,
            fileKind: .csb,
            routePoints: endpoints,
            trackPoints: trackPoints,
            cuePoints: cuePoints
        )
    }

    private static func parseSection(_ element: XMLElement) -> Section {
        let isHidden = element.attribute(forName: "hidden")?.stringValue == "true"
        let isCourse = element.attribute(forName: "course")?.stringValue.map { $0 != "false" } ?? !isHidden

        // leg 이음새의 겹친 점은 뒤쪽 leg의 첫 점을 빼서 없앤다.
        var points: [(lat: Double, lon: Double, ele: Double?)] = []
        let legs = children(of: child(of: element, named: "Legs"), named: "Leg")
        for (legIndex, leg) in legs.enumerated() {
            let legPoints = children(of: leg, named: "TrackPoint").compactMap { point -> (lat: Double, lon: Double, ele: Double?)? in
                guard let lat = double(point, "lat"), let lon = double(point, "lon") else { return nil }
                return (lat, lon, double(point, "ele"))
            }
            points.append(contentsOf: legIndex == 0 ? legPoints : Array(legPoints.dropFirst()))
        }

        let cues = children(of: child(of: element, named: "CuePoints"), named: "CuePoint").compactMap { cue -> CourseCuePoint? in
            guard let lat = double(cue, "lat"), let lon = double(cue, "lon") else { return nil }
            return CourseCuePoint(
                lat: lat,
                lon: lon,
                name: text(of: child(of: cue, named: "Name")) ?? "",
                pointType: cue.attribute(forName: "pointType")?.stringValue ?? "Generic",
                notes: text(of: child(of: cue, named: "Notes")) ?? "",
                distanceMeters: double(cue, "distanceMeters") ?? 0
            )
        }

        return Section(
            id: element.attribute(forName: "id")?.stringValue.flatMap(UUID.init(uuidString:)),
            isHidden: isHidden,
            isCourse: isCourse && !isHidden,
            points: points,
            cues: cues
        )
    }

    // MARK: - XML

    private static func child(of element: XMLElement?, named name: String) -> XMLElement? {
        children(of: element, named: name).first
    }

    private static func children(of element: XMLElement?, named name: String) -> [XMLElement] {
        (element?.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == name }
    }

    private static func text(of element: XMLElement?) -> String? {
        let trimmed = element?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func double(_ element: XMLElement, _ name: String) -> Double? {
        element.attribute(forName: name)?.stringValue.flatMap(Double.init)
    }
}
