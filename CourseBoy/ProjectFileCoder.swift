import Foundation

enum ProjectFileError: Error, LocalizedError {
    case missingRoot
    case unsupportedVersion(String)
    case missingRequiredField(String)

    var errorDescription: String? {
        switch self {
        case .missingRoot:
            return "CSB 파일의 루트 요소를 찾을 수 없습니다."
        case .unsupportedVersion(let version):
            return "지원하지 않는 CSB 형식입니다. version=\(version)"
        case .missingRequiredField(let field):
            return "CSB 파일에 필수 값이 없습니다: \(field)"
        }
    }
}

enum ProjectFileCoder {
    private static let currentVersion = "3"
    private static let supportedVersions: Set<String> = ["1", "2", "3"]

    static func makeRecord(from data: Data) throws -> ProjectRecord {
        let doc = try XMLDocument(data: data)
        guard let root = doc.rootElement(), root.localName == "CoursePlan" else {
            throw ProjectFileError.missingRoot
        }

        let version = root.attribute(forName: "version")?.stringValue ?? "1"
        guard supportedVersions.contains(version) else {
            throw ProjectFileError.unsupportedVersion(version)
        }

        let metadata = firstChild(of: root, named: "Metadata")
        let title = textChild(of: metadata, named: "Title") ?? "Course"
        let project = ProjectRecord(courseName: title)
        project.id = uuidChild(of: metadata, named: "ID") ?? UUID()
        project.createdAt = dateChild(of: metadata, named: "CreatedAt") ?? Date()
        project.sourceRouteID = nonEmpty(textChild(of: metadata, named: "SourceRouteID"))
        project.sourceFilePath = nonEmpty(textChild(of: metadata, named: "SourceFilePath"))
        project.segmentSnapshots = parseSegmentSnapshots(firstChild(of: root, named: "Segments"))

        if version != "1", let sections = firstChild(of: root, named: "Sections") {
            project.sections = children(of: sections, named: "Section").map(parseSection)
            if project.sections.isEmpty { project.sections = [CourseSection()] }
        } else {
            // v1은 코스 전체를 섹션 하나로 감싸서 읽는다.
            let routePoints = parseRoutePoints(firstChild(of: root, named: "RoutePoints"))
            let legs = children(of: firstChild(of: root, named: "TrackSegments"), named: "TrackSegment")
                .map { CourseLeg(kind: .routed, trackPoints: parseTrackPoints($0)) }
            let cuePoints = parseCuePoints(firstChild(of: root, named: "CuePoints"))
            project.sections = [CourseSection(routePoints: routePoints, legs: legs, cuePoints: cuePoints)]
        }
        project.imageLayers = parseImageLayers(firstChild(of: root, named: "ImageLayers"))
        // 레이어 순서는 선택 요소다. 없으면(예전 파일) 이미지를 모든 섹션 밑에 깐다.
        let storedOrder = children(of: firstChild(of: root, named: "LayerOrder"), named: "Layer")
            .compactMap { uuidAttribute(of: $0, named: "ref") }
        project.layerOrder = ProjectRecord.normalizedLayerOrder(
            storedOrder,
            sectionIDs: project.sections.map(\.id),
            imageIDs: project.imageLayers.map(\.id)
        )
        parseCourses(firstChild(of: root, named: "Courses"), into: project)

        return project
    }

    /// 코스 목록은 선택 요소다. 없으면(예전 파일) `Title`을 이름으로 한 코스 하나로 둔다.
    /// 지금 고른 코스의 구성은 섹션·이미지의 속성과 `LayerOrder`에 풀어 쓴 값을 그대로 믿는다.
    private static func parseCourses(_ element: XMLElement?, into project: ProjectRecord) {
        let layerIDs = Set(project.sections.map(\.id)).union(project.imageLayers.map(\.id))
        let courses: [ProjectCourse] = children(of: element, named: "Course").enumerated().map { index, course in
            var result = ProjectCourse(
                id: uuidAttribute(of: course, named: "id") ?? UUID(),
                name: nonEmpty(course.attribute(forName: "name")?.stringValue) ?? ProjectCourse.defaultName(at: index)
            )
            for layer in children(of: course, named: "Layer") {
                guard let id = uuidAttribute(of: layer, named: "ref"), layerIDs.contains(id),
                      !result.layerOrder.contains(id) else { continue }
                result.layerOrder.append(id)
                if layer.attribute(forName: "hidden")?.stringValue == "true" {
                    result.hiddenLayerIDs.insert(id)
                } else if layer.attribute(forName: "course")?.stringValue == "true" {
                    result.includedSectionIDs.insert(id)
                }
            }
            return result
        }
        guard !courses.isEmpty else { return }
        project.courses = courses
        let current = element.flatMap { uuidAttribute(of: $0, named: "current") }
        project.currentCourseID = courses.first { $0.id == current }?.id ?? courses[0].id
    }

    static func data(from project: ProjectRecord) throws -> Data {
        let root = XMLElement(name: "CoursePlan")
        root.addAttribute(attribute("version", currentVersion))

        let metadata = XMLElement(name: "Metadata")
        metadata.addChild(textElement("ID", project.id.uuidString))
        // 프로젝트에는 제목이 없다. 코스를 모르는 리더를 위해 지금 고른 코스의 이름을 제목으로 쓴다.
        metadata.addChild(textElement("Title", project.currentCourseName))
        metadata.addChild(textElement("CreatedAt", string(from: project.createdAt)))
        if let sourceRouteID = nonEmpty(project.sourceRouteID) {
            metadata.addChild(textElement("SourceRouteID", sourceRouteID))
        }
        if let sourceFilePath = nonEmpty(project.sourceFilePath) {
            metadata.addChild(textElement("SourceFilePath", sourceFilePath))
        }
        root.addChild(metadata)

        if !project.segmentSnapshots.isEmpty {
            let segments = XMLElement(name: "Segments")
            for segment in project.segmentSnapshots {
                let element = XMLElement(name: "Segment")
                element.addAttribute(attribute("id", segment.segmentID))
                element.addChild(textElement("Title", segment.title))
                if let distanceMeters = segment.distanceMeters {
                    element.addChild(textElement("DistanceMeters", decimal(distanceMeters, places: 6)))
                }
                if let averageGradePercent = segment.averageGradePercent {
                    element.addChild(textElement("AverageGradePercent", decimal(averageGradePercent, places: 6)))
                }
                element.addChild(textElement("Classification", segment.classification))
                segments.addChild(element)
            }
            root.addChild(segments)
        }

        let sections = XMLElement(name: "Sections")
        for section in project.sections {
            let sectionElement = XMLElement(name: "Section")
            sectionElement.addAttribute(attribute("id", section.id.uuidString))
            // 레이어 속성은 선택 속성이라 없어도 읽힌다(버전은 올리지 않는다).
            if let name = nonEmpty(section.name) {
                sectionElement.addAttribute(attribute("name", name))
            }
            if let colorHex = nonEmpty(section.colorHex) {
                sectionElement.addAttribute(attribute("color", colorHex))
            }
            // 기본(단일색상)이 아닐 때만 쓴다.
            if section.colorMode != .solid {
                sectionElement.addAttribute(attribute("colorMode", section.colorMode.rawValue))
            }
            if section.isHidden {
                sectionElement.addAttribute(attribute("hidden", "true"))
            }
            if !section.isCourse {
                sectionElement.addAttribute(attribute("course", "false"))
            }
            if section.opacity < 1 {
                sectionElement.addAttribute(attribute("opacity", decimal(section.opacity, places: 3)))
            }

            let routePoints = XMLElement(name: "RoutePoints")
            for point in section.routePoints {
                let element = XMLElement(name: "RoutePoint")
                element.addAttribute(attribute("id", point.id.uuidString))
                element.addAttribute(attribute("lat", decimal(point.lat, places: 7)))
                element.addAttribute(attribute("lon", decimal(point.lon, places: 7)))
                routePoints.addChild(element)
            }
            sectionElement.addChild(routePoints)

            let legs = XMLElement(name: "Legs")
            for leg in section.legs {
                let legElement = XMLElement(name: "Leg")
                legElement.addAttribute(attribute("id", leg.id.uuidString))
                legElement.addAttribute(attribute("kind", leg.kind.rawValue))
                appendTrackPoints(leg.trackPoints, to: legElement)
                legs.addChild(legElement)
            }
            sectionElement.addChild(legs)

            let cuePoints = XMLElement(name: "CuePoints")
            for cue in section.cuePoints {
                let element = XMLElement(name: "CuePoint")
                element.addAttribute(attribute("id", cue.id.uuidString))
                element.addAttribute(attribute("lat", decimal(cue.lat, places: 7)))
                element.addAttribute(attribute("lon", decimal(cue.lon, places: 7)))
                element.addAttribute(attribute("pointType", cue.pointType))
                element.addAttribute(attribute("distanceMeters", decimal(cue.distanceMeters, places: 2)))
                element.addChild(textElement("Name", cue.name))
                element.addChild(textElement("Notes", cue.notes))
                cuePoints.addChild(element)
            }
            sectionElement.addChild(cuePoints)
            sections.addChild(sectionElement)
        }
        root.addChild(sections)

        // 이미지 레이어는 선택 요소라 없어도 읽힌다(버전은 올리지 않는다).
        if !project.imageLayers.isEmpty {
            let imageLayers = XMLElement(name: "ImageLayers")
            for layer in project.imageLayers {
                let element = XMLElement(name: "ImageLayer")
                element.addAttribute(attribute("id", layer.id.uuidString))
                element.addAttribute(attribute("name", layer.name))
                element.addAttribute(attribute("path", layer.filePath))
                element.addAttribute(attribute("lat", decimal(layer.centerLat, places: 7)))
                element.addAttribute(attribute("lon", decimal(layer.centerLon, places: 7)))
                element.addAttribute(attribute("widthMeters", decimal(layer.widthMeters, places: 2)))
                element.addAttribute(attribute("aspect", decimal(layer.aspect, places: 6)))
                element.addAttribute(attribute("rotation", decimal(layer.rotationDegrees, places: 2)))
                element.addAttribute(attribute("opacity", decimal(layer.opacity, places: 3)))
                if !layer.isVisible {
                    element.addAttribute(attribute("hidden", "true"))
                }
                if let bookmark = layer.bookmark {
                    element.addChild(textElement("Bookmark", bookmark.base64EncodedString()))
                }
                imageLayers.addChild(element)
            }
            root.addChild(imageLayers)

            // 섹션과 이미지가 섞인 순서. 이미지가 없으면 섹션 순서만으로 충분해 쓰지 않는다.
            let layerOrder = XMLElement(name: "LayerOrder")
            for id in project.orderedLayerIDs {
                let element = XMLElement(name: "Layer")
                element.addAttribute(attribute("ref", id.uuidString))
                layerOrder.addChild(element)
            }
            root.addChild(layerOrder)
        }

        // 코스 목록은 선택 요소라 없어도 읽힌다(버전은 올리지 않는다). 섹션·이미지의 속성과 `LayerOrder`에는
        // 지금 고른 코스의 구성을 그대로 써서, 코스를 모르는 리더도 그 코스를 읽는다.
        let courses = project.resolvedCourses
        if !courses.isEmpty {
            let layerIDs = Set(project.sections.map(\.id)).union(project.imageLayers.map(\.id))
            let coursesElement = XMLElement(name: "Courses")
            if let current = project.currentCourseID {
                coursesElement.addAttribute(attribute("current", current.uuidString))
            }
            for course in courses {
                let courseElement = XMLElement(name: "Course")
                courseElement.addAttribute(attribute("id", course.id.uuidString))
                courseElement.addAttribute(attribute("name", course.name))
                for id in course.layerOrder where layerIDs.contains(id) {
                    let element = XMLElement(name: "Layer")
                    element.addAttribute(attribute("ref", id.uuidString))
                    if course.hiddenLayerIDs.contains(id) {
                        element.addAttribute(attribute("hidden", "true"))
                    } else if course.includedSectionIDs.contains(id) {
                        element.addAttribute(attribute("course", "true"))
                    }
                    courseElement.addChild(element)
                }
                coursesElement.addChild(courseElement)
            }
            root.addChild(coursesElement)
        }

        let doc = XMLDocument(rootElement: root)
        doc.characterEncoding = "UTF-8"
        doc.version = "1.0"
        return doc.xmlData(options: [.nodePrettyPrint])
    }

    private static func parseSection(_ element: XMLElement) -> CourseSection {
        let routePoints = parseRoutePoints(firstChild(of: element, named: "RoutePoints"))
        let legs = children(of: firstChild(of: element, named: "Legs"), named: "Leg").map { leg in
            CourseLeg(
                id: uuidAttribute(of: leg, named: "id") ?? UUID(),
                kind: CourseLeg.Kind(rawValue: leg.attribute(forName: "kind")?.stringValue ?? "") ?? .routed,
                trackPoints: parseTrackPoints(leg)
            )
        }
        let isHidden = element.attribute(forName: "hidden")?.stringValue == "true"
        // `course`가 없으면(예전 파일) 가린 섹션은 코스에서도 빠졌으므로 가림 여부로 정한다.
        // 가린 섹션은 코스에 넣을 수 없어 `course="true"`여도 끈다(CourseSection.init이 맞춘다).
        let isCourse = element.attribute(forName: "course")?.stringValue.map { $0 != "false" } ?? !isHidden
        return CourseSection(
            id: uuidAttribute(of: element, named: "id") ?? UUID(),
            routePoints: routePoints,
            legs: legs,
            cuePoints: parseCuePoints(firstChild(of: element, named: "CuePoints")),
            name: nonEmpty(element.attribute(forName: "name")?.stringValue) ?? "",
            colorHex: nonEmpty(element.attribute(forName: "color")?.stringValue),
            colorMode: element.attribute(forName: "colorMode")?.stringValue.flatMap(RouteColorMode.init(rawValue:)) ?? .solid,
            isHidden: isHidden,
            isCourse: isCourse,
            opacity: doubleAttribute(of: element, named: "opacity") ?? 1
        )
    }

    private static func parseImageLayers(_ element: XMLElement?) -> [CourseImageLayer] {
        children(of: element, named: "ImageLayer").compactMap { layer in
            guard let path = nonEmpty(layer.attribute(forName: "path")?.stringValue) else { return nil }
            let aspect = doubleAttribute(of: layer, named: "aspect") ?? 1
            let opacity = doubleAttribute(of: layer, named: "opacity") ?? 0.6
            return CourseImageLayer(
                id: uuidAttribute(of: layer, named: "id") ?? UUID(),
                filePath: path,
                bookmark: nonEmpty(textChild(of: layer, named: "Bookmark"))
                    .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) },
                name: nonEmpty(layer.attribute(forName: "name")?.stringValue)
                    ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                centerLat: doubleAttribute(of: layer, named: "lat") ?? 0,
                centerLon: doubleAttribute(of: layer, named: "lon") ?? 0,
                widthMeters: max(0, doubleAttribute(of: layer, named: "widthMeters") ?? 0),
                aspect: aspect > 0 ? aspect : 1,
                rotationDegrees: doubleAttribute(of: layer, named: "rotation") ?? 0,
                opacity: min(max(opacity, CourseImageLayer.opacityRange.lowerBound), 1),
                isVisible: layer.attribute(forName: "hidden")?.stringValue != "true"
            )
        }
    }

    private static func parseRoutePoints(_ element: XMLElement?) -> [CourseRoutePoint] {
        children(of: element, named: "RoutePoint").map { point in
            CourseRoutePoint(
                id: uuidAttribute(of: point, named: "id") ?? UUID(),
                lat: doubleAttribute(of: point, named: "lat") ?? 0,
                lon: doubleAttribute(of: point, named: "lon") ?? 0
            )
        }
    }

    private static func parseTrackPoints(_ element: XMLElement?) -> [TrackPointCodable] {
        children(of: element, named: "TrackPoint").map { point in
            TrackPointCodable(
                lat: doubleAttribute(of: point, named: "lat") ?? 0,
                lon: doubleAttribute(of: point, named: "lon") ?? 0,
                ele: doubleAttribute(of: point, named: "ele"),
                cumKm: doubleAttribute(of: point, named: "cumKm") ?? 0
            )
        }
    }

    private static func parseCuePoints(_ element: XMLElement?) -> [CourseCuePoint] {
        children(of: element, named: "CuePoint").map { cue in
            CourseCuePoint(
                id: uuidAttribute(of: cue, named: "id") ?? UUID(),
                lat: doubleAttribute(of: cue, named: "lat") ?? 0,
                lon: doubleAttribute(of: cue, named: "lon") ?? 0,
                name: textChild(of: cue, named: "Name") ?? "",
                pointType: cue.attribute(forName: "pointType")?.stringValue ?? "Straight",
                notes: textChild(of: cue, named: "Notes") ?? "",
                distanceMeters: doubleAttribute(of: cue, named: "distanceMeters") ?? 0
            )
        }
    }

    private static func parseSegmentSnapshots(_ element: XMLElement?) -> [CourseSegmentSnapshot] {
        children(of: element, named: "Segment").compactMap { segment in
            guard let segmentID = nonEmpty(segment.attribute(forName: "id")?.stringValue) else { return nil }
            return CourseSegmentSnapshot(
                segmentID: segmentID,
                title: nonEmpty(textChild(of: segment, named: "Title")) ?? "Segment",
                distanceMeters: textChild(of: segment, named: "DistanceMeters").flatMap(Double.init),
                averageGradePercent: textChild(of: segment, named: "AverageGradePercent").flatMap(Double.init),
                classification: nonEmpty(textChild(of: segment, named: "Classification")) ?? "평지"
            )
        }
    }

    private static func appendTrackPoints(_ points: [TrackPointCodable], to parent: XMLElement) {
        for point in points {
            let element = XMLElement(name: "TrackPoint")
            element.addAttribute(attribute("lat", decimal(point.lat, places: 7)))
            element.addAttribute(attribute("lon", decimal(point.lon, places: 7)))
            if let ele = point.ele {
                element.addAttribute(attribute("ele", decimal(ele, places: 2)))
            }
            element.addAttribute(attribute("cumKm", decimal(point.cumKm, places: 6)))
            parent.addChild(element)
        }
    }

    private static func textElement(_ name: String, _ value: String) -> XMLElement {
        XMLElement(name: name, stringValue: value)
    }

    private static func attribute(_ name: String, _ value: String) -> XMLNode {
        XMLNode.attribute(withName: name, stringValue: value) as! XMLNode
    }

    private static func firstChild(of element: XMLElement?, named name: String) -> XMLElement? {
        children(of: element, named: name).first
    }

    private static func children(of element: XMLElement?, named name: String) -> [XMLElement] {
        (element?.children ?? [])
            .compactMap { $0 as? XMLElement }
            .filter { $0.localName == name }
    }

    private static func textChild(of element: XMLElement?, named name: String) -> String? {
        firstChild(of: element, named: name)?.stringValue
    }

    private static func uuidChild(of element: XMLElement?, named name: String) -> UUID? {
        textChild(of: element, named: name).flatMap(UUID.init(uuidString:))
    }

    private static func dateChild(of element: XMLElement?, named name: String) -> Date? {
        textChild(of: element, named: name).flatMap(date(from:))
    }

    private static func uuidAttribute(of element: XMLElement, named name: String) -> UUID? {
        element.attribute(forName: name)?.stringValue.flatMap(UUID.init(uuidString:))
    }

    private static func doubleAttribute(of element: XMLElement, named name: String) -> Double? {
        element.attribute(forName: name)?.stringValue.flatMap(Double.init)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func string(from date: Date) -> String {
        isoFormatter.string(from: date)
    }

    private static func date(from string: String) -> Date? {
        isoFormatter.date(from: string) ?? fallbackISOFormatter.date(from: string)
    }

    private static func decimal(_ value: Double, places: Int) -> String {
        String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let fallbackISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
