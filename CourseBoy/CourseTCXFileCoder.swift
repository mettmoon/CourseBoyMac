import Foundation
import CourseBoyKit

enum CourseTCXFileCoder {
    static func makeRecord(from data: Data, fallbackTitle: String, sourceFilePath: String? = nil) throws -> ProjectRecord {
        let tcxCourse = try TCXCourse(data: data)
        let title = normalizedTitle(tcxCourse.courseName, fallback: fallbackTitle)
        let project = ProjectRecord(courseName: title, sourceFilePath: sourceFilePath)
        // 섹션 이름은 CourseBoy가 내보낸 TCX의 확장 영역에서만 온다. 없으면 빈 이름이다.
        project.sections = zip(tcxCourse.trackPointSections, tcxCourse.trackSectionNames).compactMap { points, name in
            guard let first = points.first, let last = points.last else { return nil }
            return CourseSection(
                routePoints: [
                    CourseRoutePoint(lat: first.lat, lon: first.lon),
                    CourseRoutePoint(lat: last.lat, lon: last.lon),
                ],
                legs: [CourseLeg(kind: .routed, trackPoints: points.map(TrackPointCodable.init))],
                name: name
            )
        }
        if project.sections.isEmpty { project.sections = [CourseSection()] }

        for point in tcxCourse.coursePoints {
            guard let match = nearestSectionMatch(
                in: tcxCourse.trackPointSections,
                time: point.time,
                lat: point.lat,
                lon: point.lon
            ) else { continue }
            project.sections[match.sectionIndex].cuePoints.append(CourseCuePoint(
                lat: point.lat,
                lon: point.lon,
                name: point.name,
                pointType: point.pointType,
                notes: point.notes ?? "",
                distanceMeters: match.point.cumKm * 1000
            ))
        }
        for index in project.sections.indices {
            project.sections[index].cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        }

        return project
    }

    static func makeTCXData(from project: ProjectRecord) throws -> Data {
        try makeTCXData(
            title: project.currentCourseName,
            tracks: adjustedTracks(project.sectionTracks),
            trackNames: project.courseSections.map(\.name),
            cuePoints: project.cuePoints
        )
    }

    static func makeTCXData(title: String, trackPoints: [TrackPoint], cuePoints: [CourseCuePoint]) throws -> Data {
        try makeTCXData(title: title, tracks: [trackPoints], cuePoints: cuePoints)
    }

    /// `trackNames`는 `tracks`와 같은 순서의 섹션 이름. TCX의 `<Track>`에는 이름 자리가 없어
    /// `<Course>`의 확장 영역에 실리며, CourseBoy로 다시 열 때만 복원된다.
    static func makeTCXData(
        title: String,
        tracks: [[TrackPoint]],
        trackNames: [String] = [],
        cuePoints: [CourseCuePoint]
    ) throws -> Data {
        let trackPoints = tracks.flatMap { $0 }
        let specs = cuePoints.compactMap { cue -> TCXCourse.CuePointSpec? in
            guard let idx = cueTrackIndex(cue, in: trackPoints) else { return nil }
            let point = trackPoints[idx]
            return TCXCourse.CuePointSpec(
                idx: idx,
                time: point.time,
                // TCX에는 누적거리와 좌표를 함께 대조해 고른 실제 트랙 지점을 기록한다.
                // 왕복/교차 경로에서 같은 좌표의 다른 통과 지점으로 붙는 것을 막는다.
                lat: point.lat,
                lon: point.lon,
                ele: point.ele,
                name: cue.name,
                pointType: cue.pointType,
                notes: cue.notes
            )
        }

        return try TCXCourse.buildCourseData(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            tracks: tracks,
            trackNames: trackNames,
            cuePoints: specs
        ).data
    }

    private static func adjustedTracks(_ tracks: [CourseSectionTrack]) -> [[TrackPoint]] {
        tracks.map { track in
            track.points.map { point in
                TrackPoint(
                    lat: point.lat, lon: point.lon, ele: point.ele, time: point.time,
                    cumKm: track.courseStartKm + point.cumKm
                )
            }
        }
    }

    private static func nearestSectionMatch(
        in sections: [[TrackPoint]],
        time: String?,
        lat: Double,
        lon: Double
    ) -> (sectionIndex: Int, point: TrackPoint)? {
        if let time, !time.isEmpty {
            for (sectionIndex, points) in sections.enumerated() {
                if let point = points.first(where: { $0.time == time }) {
                    return (sectionIndex, point)
                }
            }
        }

        var best: (sectionIndex: Int, point: TrackPoint)?
        var bestDistance = Double.infinity
        for (sectionIndex, points) in sections.enumerated() {
            guard let pointIndex = Geo.nearestIndex(points, lat: lat, lon: lon) else { continue }
            let point = points[pointIndex]
            let distance = Geo.haversineKm(lat, lon, point.lat, point.lon)
            if distance < bestDistance {
                bestDistance = distance
                best = (sectionIndex, point)
            }
        }
        return best
    }

    private static func normalizedTitle(_ title: String?, fallback: String) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        let fallbackTrimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallbackTrimmed.isEmpty ? "Course" : fallbackTrimmed
    }
}
