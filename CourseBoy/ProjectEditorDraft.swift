import Foundation
import CourseBoyKit

/// 프로젝트 창의 편집 상태. 문서(`ProjectRecord`)의 섹션·이미지 레이어·레이어 순서·제목을 들고 편집하며,
/// 바꿀 때마다 곧바로 문서에 반영하고 문서의 실행 취소에 올린다(저장·취소 단계가 없다).
/// 모든 변경은 snapshot 기반 undo/redo를 지원한다.
@Observable
final class ProjectEditorDraft {
    /// 바뀌면 코스 전체 기준으로 미리 계산해 둔 값을 버린다.
    var sections: [CourseSection] {
        didSet {
            derivedCache = nil
            cueLocationCache = nil
        }
    }
    /// 편집 대상 섹션. 값을 넣으면(같은 섹션이어도) 선택 해제 상태가 풀린다.
    var selectedSectionID: UUID {
        didSet { isSectionSelectionCleared = false }
    }
    /// 레이어 선택을 모두 푼 상태(고른 섹션 다시 누르기, ESC, 지도·목록의 빈 곳 클릭 등). 목록·지도의 선택 표시를 끄고, 다시 고를 때까지 지도에서 경로를 고치지 못하게 한다.
    var isSectionSelectionCleared = false
    /// 지도에서 선택 표시(흰 테두리·맨 위)를 할 섹션. 선택을 풀었으면 없다.
    var highlightedSectionID: UUID? { isSectionSelectionCleared ? nil : selectedSectionID }
    var title: String

    /// 지도에 깔아 보는 이미지들. 레이어 순서는 `layerIDs`가 정한다.
    var imageLayers: [CourseImageLayer]

    /// 프로젝트의 코스들. 지금 고른 코스의 구성은 `sections`·`imageLayers`·`layerOrder`에 풀어져 있고,
    /// 여기 든 그 코스의 순서·포함·가림 값은 코스를 바꾸거나 문서에 반영할 때만 새로 담는다(이름은 늘 맞다).
    private(set) var courses: [ProjectCourse]
    private(set) var currentCourseID: UUID

    var currentCourseName: String {
        courses.first { $0.id == currentCourseID }?.name ?? ""
    }

    /// 레이어 순서(id). 섹션을 더하거나 지운 뒤에는 맞지 않을 수 있어, 읽을 때는 `layerIDs`를 쓴다.
    private var layerOrder: [UUID]

    /// 섹션과 이미지를 섞은 레이어 순서. 앞쪽일수록 지도에서 위에 그린다.
    /// 섹션끼리의 순서는 `sections` 순서(주행 순서)와 같다.
    var layerIDs: [UUID] {
        ProjectRecord.normalizedLayerOrder(
            layerOrder,
            sectionIDs: sections.map(\.id),
            imageIDs: imageLayers.map(\.id)
        )
    }

    /// 레이어 목록에 보여 줄 차례대로의 섹션·이미지.
    var layers: [CourseLayer] {
        let sectionsByID = Dictionary(uniqueKeysWithValues: sections.enumerated().map { ($1.id, ($0, $1)) })
        let imagesByID = Dictionary(uniqueKeysWithValues: imageLayers.map { ($0.id, $0) })
        return layerIDs.compactMap { id in
            if let (index, section) = sectionsByID[id] { return .section(section, index: index) }
            if let image = imagesByID[id] { return .image(image) }
            return nil
        }
    }

    var selectedSectionIndex: Int {
        sections.firstIndex { $0.id == selectedSectionID } ?? 0
    }

    var routePoints: [CourseRoutePoint] { sections[selectedSectionIndex].routePoints }
    var trackSegments: [[TrackPointCodable]] { sections[selectedSectionIndex].legs.map(\.trackPoints) }
    var cuePoints: [CourseCuePoint] { sections[selectedSectionIndex].cuePoints }

    /// 변경을 반영할 문서의 프로젝트.
    @ObservationIgnored private weak var project: ProjectRecord?

    /// 문서의 실행 취소 관리자. 창이 뜨면 넣어 준다.
    @ObservationIgnored var undoManager: UndoManager? {
        didSet {
            guard oldValue !== undoManager else { return }
            oldValue?.removeAllActions(withTarget: self)
        }
    }

    /// 슬라이더처럼 잇달아 오는 변경을 실행 취소 한 번으로 묶는 데 쓴다.
    @ObservationIgnored private var lastUndoKey: String?
    @ObservationIgnored private var lastUndoTime = Date.distantPast

    /// 이번에 새로 그려서 고도를 채워야 하는 leg. 파일에 원래 고도가 없던 leg는 건드리지 않는다.
    private var legIDsAwaitingElevation: Set<UUID> = []

    deinit {
        undoManager?.removeAllActions(withTarget: self)
    }

    init(from project: ProjectRecord) {
        self.project = project
        var initialSections = project.sections.isEmpty ? [CourseSection()] : project.sections
        for index in initialSections.indices {
            initialSections[index].cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        }
        Self.assignMissingColors(in: &initialSections)
        sections = initialSections
        selectedSectionID = initialSections[0].id
        title = project.title
        imageLayers = project.imageLayers
        let initialOrder = ProjectRecord.normalizedLayerOrder(
            project.layerOrder,
            sectionIDs: initialSections.map(\.id),
            imageIDs: project.imageLayers.map(\.id)
        )
        layerOrder = initialOrder
        // 코스가 없는 프로젝트(예전 파일, 가져온 TCX·GPX)는 지금 구성을 코스 하나로 삼는다.
        var initialCourses = project.courses
        if initialCourses.isEmpty {
            initialCourses = [ProjectCourse.capture(
                id: UUID(), name: ProjectCourse.defaultName(at: 0),
                sections: initialSections, imageLayers: project.imageLayers, layerOrder: initialOrder
            )]
        }
        courses = initialCourses
        currentCourseID = initialCourses.first { $0.id == project.currentCourseID }?.id ?? initialCourses[0].id
    }

    /// allTrackPoints 캐시. trackSegments 의 identity(개수+각 구간 길이+첫/끝 좌표)로 무효화.
    /// @ObservationIgnored 로 두어 캐시 갱신이 SwiftUI 재렌더링을 유발하지 않게 한다.
    @ObservationIgnored private var _allTrackPointsCache: [TrackPoint] = []
    @ObservationIgnored private var _allTrackPointsSignature: String = "invalid"

    /// 선택한 섹션의 트랙포인트 (모든 구간 이어붙임, 구간 이음새 중복 제거 후 cumKm 재계산).
    /// `CourseSection.trackPoints`와 동일한 규칙.
    ///
    /// 매 SwiftUI body 평가마다 재계산되면 5k+ 포인트에서 심각한 낭비.
    /// trackSegments 시그니처가 바뀔 때만 재계산한다.
    var allTrackPoints: [TrackPoint] {
        let sig = selectedSectionID.uuidString + "#" + Self.trackSegmentsSignature(trackSegments)
        if sig == _allTrackPointsSignature {
            return _allTrackPointsCache
        }
        var raw: [TrackPointCodable] = []
        for (segIdx, seg) in trackSegments.enumerated() {
            let slice = segIdx == 0 ? seg : Array(seg.dropFirst())
            raw.append(contentsOf: slice)
        }
        var result: [TrackPoint] = []
        result.reserveCapacity(raw.count)
        var cumKm: Double = 0
        for (i, tp) in raw.enumerated() {
            if i > 0 {
                let prev = raw[i - 1]
                cumKm += Geo.haversineKm(prev.lat, prev.lon, tp.lat, tp.lon)
            }
            result.append(TrackPoint(lat: tp.lat, lon: tp.lon, ele: tp.ele, time: nil, cumKm: cumKm))
        }
        _allTrackPointsCache = result
        _allTrackPointsSignature = sig
        return result
    }

    /// trackSegments 의 구조적 시그니처. 전체 좌표 해시 대신 count/양끝 좌표로 근사.
    /// 편집 API 들이 항상 trackSegments 를 통째로 교체하므로 충돌 가능성이 낮다.
    private static func trackSegmentsSignature(_ segs: [[TrackPointCodable]]) -> String {
        if segs.isEmpty { return "empty" }
        var parts: [String] = []
        parts.reserveCapacity(segs.count)
        for seg in segs {
            guard let first = seg.first, let last = seg.last else {
                parts.append("0")
                continue
            }
            // 고도 채우기는 좌표를 그대로 두고 ele만 바꾸므로 고도 유무와 합도 넣는다.
            var elevated = 0
            var eleSum = 0.0
            for point in seg {
                if let ele = point.ele { elevated += 1; eleSum += ele }
            }
            parts.append(String(
                format: "%d:%.6f,%.6f→%.6f,%.6f:%d:%.2f",
                seg.count, first.lat, first.lon, last.lat, last.lon, elevated, eleSum
            ))
        }
        return parts.joined(separator: "|")
    }

    var normalizedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasValidTitle: Bool {
        !normalizedTitle.isEmpty
    }

    // MARK: - 문서 반영

    /// 지금 상태를 문서의 프로젝트에 반영한다. 창 제목·공유 이미지·3D·파일 저장이 모두 이 값을 읽는다.
    private func syncToCourse() {
        guard let project else { return }
        if project.sections != sections { project.sections = sections }
        if project.imageLayers != imageLayers { project.imageLayers = imageLayers }
        let ids = layerIDs
        if layerOrder != ids { layerOrder = ids }
        if project.layerOrder != ids { project.layerOrder = ids }
        if hasValidTitle, project.title != normalizedTitle { project.title = normalizedTitle }
        storeCurrentCourse()
        if project.courses != courses { project.courses = courses }
        if project.currentCourseID != currentCourseID { project.currentCourseID = currentCourseID }
    }

    // MARK: - 코스

    /// 화면에 풀어져 있는 구성을 지금 고른 코스에 담는다.
    private func storeCurrentCourse() {
        guard let index = courses.firstIndex(where: { $0.id == currentCourseID }) else { return }
        let captured = ProjectCourse.capture(
            id: currentCourseID, name: courses[index].name,
            sections: sections, imageLayers: imageLayers, layerOrder: layerIDs
        )
        if courses[index] != captured { courses[index] = captured }
    }

    /// 코스의 구성을 화면에 푼다. 고른 섹션은 그대로 둔다.
    private func loadCourse(_ course: ProjectCourse) {
        currentCourseID = course.id
        var newSections = sections
        var newImages = imageLayers
        layerOrder = course.apply(to: &newSections, imageLayers: &newImages)
        sections = newSections
        imageLayers = newImages
    }

    /// 다른 코스로 바꾼다. 지금 구성은 지금 코스에 담아 둔다.
    func selectCourse(_ id: UUID) {
        guard id != currentCourseID, let target = courses.first(where: { $0.id == id }) else { return }
        let old = takeSnapshot()
        storeCurrentCourse()
        loadCourse(target)
        registerUndo(before: old, actionName: "코스 바꾸기")
    }

    /// 지금 코스의 구성을 그대로 베낀 새 코스를 만들어 고른다.
    func addCourse() {
        let old = takeSnapshot()
        storeCurrentCourse()
        guard var copy = courses.first(where: { $0.id == currentCourseID }) else { return }
        copy.id = UUID()
        copy.name = unusedCourseName()
        courses.append(copy)
        currentCourseID = copy.id
        registerUndo(before: old, actionName: "코스 추가")
    }

    private func unusedCourseName() -> String {
        let names = Set(courses.map(\.name))
        var index = courses.count
        while names.contains(ProjectCourse.defaultName(at: index)) { index += 1 }
        return ProjectCourse.defaultName(at: index)
    }

    func renameCourse(_ id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = courses.firstIndex(where: { $0.id == id }),
              courses[index].name != trimmed else { return }
        let old = takeSnapshot()
        courses[index].name = trimmed
        registerUndo(before: old, actionName: "코스 이름 변경")
    }

    var canDeleteCourse: Bool { courses.count > 1 }

    /// 코스를 지운다. 섹션과 이미지는 프로젝트에 그대로 남는다. 지금 코스를 지우면 옆 코스로 바꾼다.
    func deleteCourse(_ id: UUID) {
        guard canDeleteCourse, let index = courses.firstIndex(where: { $0.id == id }) else { return }
        let old = takeSnapshot()
        if id == currentCourseID {
            loadCourse(courses[index > 0 ? index - 1 : 1])
        }
        courses.remove(at: index)
        registerUndo(before: old, actionName: "코스 삭제")
    }

    /// 섹션을 나눠 생긴 오른쪽 섹션을 다른 코스들에도 원래 섹션 바로 뒤에, 같은 포함·가림 상태로 넣는다.
    /// 그러지 않으면 다른 코스에서는 나눈 뒤쪽 절반이 빠진 것처럼 된다.
    private func inheritInOtherCourses(_ newID: UUID, from originID: UUID) {
        for index in courses.indices where courses[index].id != currentCourseID {
            guard let position = courses[index].layerOrder.firstIndex(of: originID) else { continue }
            courses[index].layerOrder.insert(newID, at: position + 1)
            if courses[index].includedSectionIDs.contains(originID) { courses[index].includedSectionIDs.insert(newID) }
            if courses[index].hiddenLayerIDs.contains(originID) { courses[index].hiddenLayerIDs.insert(newID) }
        }
    }

    // MARK: - Snapshot undo

    private struct Snapshot: Equatable {
        let title: String
        let sections: [CourseSection]
        let selectedSectionID: UUID
        let imageLayers: [CourseImageLayer]
        let layerOrder: [UUID]
        let courses: [ProjectCourse]
        let currentCourseID: UUID
    }

    private func takeSnapshot() -> Snapshot {
        Snapshot(
            title: title, sections: sections, selectedSectionID: selectedSectionID,
            imageLayers: imageLayers, layerOrder: layerIDs,
            courses: courses, currentCourseID: currentCourseID
        )
    }

    private func restore(_ s: Snapshot) {
        title = s.title
        sections = s.sections
        imageLayers = s.imageLayers
        layerOrder = s.layerOrder
        courses = s.courses
        currentCourseID = s.currentCourseID
        selectedSectionID = sections.contains { $0.id == s.selectedSectionID }
            ? s.selectedSectionID
            : sections[0].id
        syncToCourse()
    }

    /// 변경 전 snapshot을 받아 문서에 반영하고 실행 취소에 올린다.
    /// `coalescingKey`가 같은 변경이 잇달아 오면(1초 안) 실행 취소 한 번으로 묶는다.
    private func registerUndo(before old: Snapshot, actionName: String, coalescingKey: String? = nil) {
        syncToCourse()
        guard let undoManager else { return }
        let now = Date()
        if let coalescingKey, coalescingKey == lastUndoKey, now.timeIntervalSince(lastUndoTime) < 1,
           undoManager.canUndo, !undoManager.canRedo {
            // 앞서 올린 실행 취소가 이미 처음 상태를 들고 있다.
            lastUndoTime = now
            return
        }
        lastUndoKey = coalescingKey
        lastUndoTime = now
        registerRestore(of: old, actionName: actionName)
    }

    /// 실행 취소하면 `snapshot`으로 되돌리고, 그 직전 상태로 돌아가는 다시 실행을 올린다.
    private func registerRestore(of snapshot: Snapshot, actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { draft in
            let current = draft.takeSnapshot()
            draft.lastUndoKey = nil
            draft.restore(snapshot)
            draft.registerRestore(of: current, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    // MARK: - 제목 변경

    func updateTitle(_ newTitle: String) {
        guard newTitle != title else { return }
        let old = takeSnapshot()
        title = newTitle
        registerUndo(before: old, actionName: "프로젝트 제목 변경")
    }

    // MARK: - RoutePoint 변경

    func appendRoutePoint(_ rp: CourseRoutePoint) {
        let old = takeSnapshot()
        sections[selectedSectionIndex].routePoints.append(rp)
        registerUndo(before: old, actionName: "RoutePoint 추가")
    }

    /// RoutePoint 추가 + 구간을 하나의 undo 작업으로 묶는다.
    func appendRoutePoint(_ rp: CourseRoutePoint, segment: [TrackPointCodable]) {
        let old = takeSnapshot()
        sections[selectedSectionIndex].routePoints.append(rp)
        sections[selectedSectionIndex].legs.append(CourseLeg(kind: .routed, trackPoints: segment))
        markDrawnLegs(since: old)
        registerUndo(before: old, actionName: "RoutePoint 추가")
    }

    func removeRoutePoint(
        at idx: Int,
        joiningSegment: [TrackPointCodable]? = nil,
        joiningKind: CourseLeg.Kind = .routed
    ) {
        let old = takeSnapshot()
        let originalRoutePointCount = routePoints.count
        let wasMiddlePoint = idx > 0 && idx < originalRoutePointCount - 1
        sections[selectedSectionIndex].routePoints.remove(at: idx)
        if routePoints.count <= 1 {
            sections[selectedSectionIndex].legs = []
        } else if wasMiddlePoint {
            // 양쪽 leg를 제거하고 새 연결 leg 하나로 대체한다.
            sections[selectedSectionIndex].legs.remove(at: idx)
            sections[selectedSectionIndex].legs.remove(at: idx - 1)
            if let joiningSegment {
                sections[selectedSectionIndex].legs.insert(
                    CourseLeg(kind: joiningKind, trackPoints: joiningSegment),
                    at: idx - 1
                )
            }
        } else {
            let segIdx = max(0, idx - 1)
            if segIdx < sections[selectedSectionIndex].legs.count {
                sections[selectedSectionIndex].legs.remove(at: segIdx)
            }
        }
        markDrawnLegs(since: old)
        registerUndo(before: old, actionName: "RoutePoint 삭제")
    }

    /// 선택한 섹션의 경로 위(섹션 시작 기준 거리)에 RoutePoint를 끼워 넣는다.
    /// 그 자리의 leg를 둘로 나눌 뿐 경로 형상은 바꾸지 않는다. 섹션 끝이거나 이미 RoutePoint가 있는 자리면 false.
    @discardableResult
    func insertRoutePoint(atDistanceKm distanceKm: Double) -> Bool {
        let index = selectedSectionIndex
        let section = sections[index]
        let epsilon = 0.000_001
        guard section.routePoints.count >= 2, section.legs.count == section.routePoints.count - 1 else { return false }

        var legStartKm = 0.0
        for legIndex in section.legs.indices {
            let leg = section.legs[legIndex]
            let legEndKm = legStartKm + Self.distanceKm(of: leg.trackPoints)
            if distanceKm > legStartKm + epsilon, distanceKm < legEndKm - epsilon,
               let parts = Self.split(leg: leg, atDistanceKm: distanceKm - legStartKm) {
                let old = takeSnapshot()
                sections[index].routePoints.insert(
                    CourseRoutePoint(lat: parts.point.lat, lon: parts.point.lon),
                    at: legIndex + 1
                )
                sections[index].legs.replaceSubrange(legIndex ... legIndex, with: [parts.left, parts.right])
                // 형상과 고도는 그대로다. 고도를 기다리던 leg였으면 나뉜 두 leg가 이어서 기다린다.
                if legIDsAwaitingElevation.remove(leg.id) != nil {
                    legIDsAwaitingElevation.formUnion([parts.left.id, parts.right.id])
                }
                registerUndo(before: old, actionName: "RoutePoint 추가")
                return true
            }
            legStartKm = legEndKm
        }
        return false
    }

    func moveRoutePoint(at idx: Int, to newRP: CourseRoutePoint, updatedSegments: [[TrackPointCodable]]) {
        let old = takeSnapshot()
        sections[selectedSectionIndex].routePoints[idx] = newRP
        replaceLegTrackPoints(updatedSegments)
        markDrawnLegs(since: old)
        registerUndo(before: old, actionName: "RoutePoint 이동")
    }

    // MARK: - CuePoint 변경

    /// 선택한 섹션에 큐를 더한다. `cue`의 거리는 그 섹션 시작 기준이다.
    func appendCuePoint(_ cue: CourseCuePoint) {
        let old = takeSnapshot()
        sections[selectedSectionIndex].cuePoints.append(cue)
        sections[selectedSectionIndex].cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        registerUndo(before: old, actionName: "큐시트 추가")
    }

    /// 어느 섹션에 있든 ID로 찾아 지운다.
    func removeCuePoints(ids: Set<UUID>) {
        guard sections.contains(where: { $0.cuePoints.contains { ids.contains($0.id) } }) else { return }
        let old = takeSnapshot()
        for index in sections.indices {
            sections[index].cuePoints.removeAll { ids.contains($0.id) }
        }
        registerUndo(before: old, actionName: "큐시트 삭제")
    }

    /// 큐가 속한 섹션을 찾아 바꾼다. `cue`의 거리는 그 섹션 시작 기준이다.
    func updateCuePoint(_ cue: CourseCuePoint) {
        guard let location = cueLocation(id: cue.id) else { return }
        let old = takeSnapshot()
        sections[location.sectionIndex].cuePoints[location.cueIndex] = cue
        sections[location.sectionIndex].cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        registerUndo(before: old, actionName: "큐시트 수정")
    }

    /// 큐가 들어 있는 섹션과 그 안에서의 위치.
    func cueLocation(id: UUID) -> (sectionIndex: Int, cueIndex: Int)? {
        for sectionIndex in sections.indices {
            if let cueIndex = sections[sectionIndex].cuePoints.firstIndex(where: { $0.id == id }) {
                return (sectionIndex, cueIndex)
            }
        }
        return nil
    }

    // MARK: - 섹션 변경

    func selectSection(_ id: UUID) {
        guard sections.contains(where: { $0.id == id }) else { return }
        selectedSectionID = id
    }

    func addSection() {
        let old = takeSnapshot()
        let newSection = CourseSection()
        let insertIndex = selectedSectionIndex + 1
        sections.insert(newSection, at: insertIndex)
        Self.assignMissingColors(in: &sections)
        selectedSectionID = newSection.id
        registerUndo(before: old, actionName: "섹션 추가")
    }

    // MARK: - 레이어 속성

    /// 선택한 섹션이 가려져 있으면 맵에서 편집할 수 없다.
    var isSelectedSectionHidden: Bool { sections[selectedSectionIndex].isHidden }

    /// 지도에서 편집 대상 섹션을 고칠 수 없는 상태. 섹션을 가렸거나 선택을 풀었을 때다.
    var isSelectedSectionEditLocked: Bool { isSelectedSectionHidden || isSectionSelectionCleared }

    /// 선택한 섹션이 코스에 들어 있는지. 빠진 섹션은 코스 거리를 차지하지 않는다.
    var isSelectedSectionInCourse: Bool { sections[selectedSectionIndex].isCourse }

    func toggleSectionHidden(_ id: UUID) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let old = takeSnapshot()
        sections[index].isHidden.toggle()
        registerUndo(before: old, actionName: sections[index].isHidden ? "섹션 가리기" : "섹션 보이기")
    }

    /// 코스에 넣거나 뺀다. 가린 섹션을 넣으면 함께 보이게 한다(`CourseSection.isCourse`).
    func toggleSectionCourse(_ id: UUID) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let old = takeSnapshot()
        sections[index].isCourse.toggle()
        registerUndo(before: old, actionName: sections[index].isCourse ? "코스에 넣기" : "코스에서 빼기")
    }

    func renameSection(_ id: UUID, to newName: String) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != sections[index].name else { return }
        let old = takeSnapshot()
        sections[index].name = trimmed
        registerUndo(before: old, actionName: "섹션 이름 변경")
    }

    /// 섹션 선의 색을 바꾼다. 경사도로 칠하던 섹션이면 단일색상으로 바꾼다.
    func setSectionColor(_ id: UUID, hex: String) {
        guard let index = sections.firstIndex(where: { $0.id == id }),
              sections[index].colorHex != hex || sections[index].colorMode != .solid else { return }
        let old = takeSnapshot()
        sections[index].colorHex = hex
        sections[index].colorMode = .solid
        registerUndo(before: old, actionName: "섹션 색 변경", coalescingKey: "color:\(id)")
    }

    /// 섹션 선을 칠하는 방식(단일색상·경사도)을 바꾼다. 프로젝트에 저장된다.
    func setSectionColorMode(_ id: UUID, mode: RouteColorMode) {
        guard let index = sections.firstIndex(where: { $0.id == id }),
              sections[index].colorMode != mode else { return }
        let old = takeSnapshot()
        sections[index].colorMode = mode
        registerUndo(before: old, actionName: "섹션 경로 색 방식 변경")
    }

    /// 섹션 선의 불투명도를 바꾼다. 프로젝트에 저장된다.
    func setSectionOpacity(_ id: UUID, opacity: Double) {
        let value = CourseSection.clampedOpacity(opacity)
        guard let index = sections.firstIndex(where: { $0.id == id }),
              sections[index].opacity != value else { return }
        let old = takeSnapshot()
        sections[index].opacity = value
        registerUndo(before: old, actionName: "섹션 투명도 변경", coalescingKey: "opacity:\(id)")
    }

    /// 투명도가 기본값(1)이 아닌 섹션이 있는지.
    var hasCustomSectionOpacity: Bool { sections.contains { $0.opacity != 1 } }

    /// 모든 섹션의 투명도를 기본값으로 되돌린다.
    func resetSectionOpacities() {
        guard hasCustomSectionOpacity else { return }
        let old = takeSnapshot()
        for index in sections.indices { sections[index].opacity = 1 }
        registerUndo(before: old, actionName: "섹션 투명도 되돌리기")
    }

    /// 모든 섹션을 한 가지 색의 단일색상으로 맞춘다. 경사도로 칠하던 섹션도 단일색상으로 바꾼다.
    func setAllSectionColors(hex: String) {
        guard sections.contains(where: { $0.colorHex != hex || $0.colorMode != .solid }) else { return }
        let old = takeSnapshot()
        for index in sections.indices {
            sections[index].colorHex = hex
            sections[index].colorMode = .solid
        }
        registerUndo(before: old, actionName: "모든 섹션 색 변경")
    }

    /// 섹션을 바로 뒤에 복제하고 복제본을 선택한다. 내부 ID는 모두 새로 만든다.
    func duplicateSection(_ id: UUID) {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return }
        let old = takeSnapshot()
        let source = sections[index]
        var copy = source
        copy.id = UUID()
        copy.name = source.displayName(at: index) + " 복사본"
        for i in copy.routePoints.indices { copy.routePoints[i].id = UUID() }
        for i in copy.legs.indices { copy.legs[i].id = UUID() }
        for i in copy.cuePoints.indices { copy.cuePoints[i].id = UUID() }
        sections.insert(copy, at: index + 1)
        selectedSectionID = copy.id
        registerUndo(before: old, actionName: "섹션 복제")
    }

    /// 색이 없는 섹션에 팔레트 색을 순서대로 배정한다.
    private static func assignMissingColors(in sections: inout [CourseSection]) {
        for index in sections.indices where SectionPalette.rgb(fromHex: sections[index].colorHex) == nil {
            sections[index].colorHex = SectionPalette.nextHex(avoiding: sections.compactMap(\.colorHex))
        }
    }

    /// 코스에서 뺀 섹션은 코스 누적 거리에 포함하지 않는다.
    private func courseDistanceKm(of section: CourseSection) -> Double {
        section.isCourse ? section.distanceKm : 0
    }

    /// 섹션마다의 길이(km). `sections`와 같은 순서이고 코스에서 뺀 섹션도 제 길이를 가진다.
    var sectionDistancesKm: [Double] { derived.distancesKm }

    /// 한 섹션의 길이(km). 섹션이 지워지거나 합쳐진 직후에는 목록의 줄이 예전 인덱스로 한 번 더 그려질 수 있어,
    /// 범위를 벗어난 인덱스에는 0을 돌려준다.
    func sectionDistanceKm(at index: Int) -> Double {
        let distances = derived.distancesKm
        return distances.indices.contains(index) ? distances[index] : 0
    }

    /// 파일 등에서 가져온 섹션들을 선택한 섹션 바로 뒤에 순서대로 넣고, 넣은 첫 섹션을 선택한다.
    func insertSections(_ newSections: [CourseSection]) {
        guard let first = newSections.first else { return }
        let old = takeSnapshot()
        sections.insert(contentsOf: newSections, at: selectedSectionIndex + 1)
        Self.assignMissingColors(in: &sections)
        selectedSectionID = first.id
        registerUndo(before: old, actionName: "파일에서 섹션 추가")
    }

    var selectedSectionCourseStartKm: Double {
        courseStartKm(forSectionAt: selectedSectionIndex)
    }

    /// 선택한 섹션이 코스에서 빠져 있으면 폭이 0인 범위가 된다.
    var selectedSectionCourseRangeKm: ClosedRange<Double> {
        return courseRangeKm(forSectionAt: selectedSectionIndex)
    }

    /// 섹션이 코스 누적 거리에서 차지하는 범위. 코스에서 뺀 섹션은 폭이 0이다.
    func courseRangeKm(forSectionAt index: Int) -> ClosedRange<Double> {
        let start = courseStartKm(forSectionAt: index)
        let length = sections[index].isCourse ? derived.distancesKm[index] : 0
        return start ... (start + length)
    }

    func courseStartKm(forSectionAt index: Int) -> Double {
        guard index > 0 else { return 0 }
        let distances = derived.distancesKm
        var start = 0.0
        for i in 0 ..< min(index, sections.count) where sections[i].isCourse { start += distances[i] }
        return start
    }

    /// 코스 누적 거리가 속한 (코스에 넣은) 섹션의 인덱스.
    func sectionIndex(containingCourseDistanceKm distanceKm: Double) -> Int? {
        guard distanceKm >= 0 else { return nil }
        let lastCourseIndex = sections.lastIndex(where: \.isCourse)
        let distances = derived.distancesKm
        var start = 0.0
        for index in sections.indices where sections[index].isCourse {
            let end = start + distances[index]
            if distanceKm >= start,
               distanceKm < end || (index == lastCourseIndex && distanceKm <= end) {
                return index
            }
            start = end
        }
        return nil
    }

    func selectedSectionLocalDistanceKm(forCourseDistanceKm distanceKm: Double) -> Double? {
        guard isSelectedSectionInCourse else { return nil }
        let range = selectedSectionCourseRangeKm
        guard distanceKm >= range.lowerBound - 0.000_001,
              distanceKm <= range.upperBound + 0.000_001 else { return nil }
        return min(max(distanceKm - range.lowerBound, 0), range.upperBound - range.lowerBound)
    }

    func courseDistanceKm(forSelectedSectionLocalDistanceKm distanceKm: Double) -> Double {
        selectedSectionCourseStartKm + distanceKm
    }

    // MARK: - 레이어 목록

    /// 이미지 레이어를 바꾸고 실행 취소에 올린다.
    /// 새로 들어온 이미지는 지금 맨 위 이미지 바로 위에(이미지가 없으면 맨 아래에) 넣는다.
    /// 슬라이더처럼 잇달아 오는 변경은 `coalescingKey`가 같으면 실행 취소 한 번으로 묶는다.
    func setImageLayers(_ layers: [CourseImageLayer], actionName: String, coalescingKey: String? = nil) {
        guard layers != imageLayers else { return }
        let old = takeSnapshot()
        var ids = layerIDs
        let existing = Set(imageLayers.map(\.id))
        let added = layers.map(\.id).filter { !existing.contains($0) }
        if !added.isEmpty {
            let insertAt = ids.firstIndex { existing.contains($0) } ?? ids.count
            ids.insert(contentsOf: added, at: insertAt)
        }
        imageLayers = layers
        layerOrder = ids
        registerUndo(before: old, actionName: actionName, coalescingKey: coalescingKey)
    }

    /// 새 섹션·이미지를 레이어 목록(`layerIDs`)의 `layerIndex` 자리에 `newIDs` 순서대로 넣는다.
    /// 섹션끼리의 주행 순서도 레이어 순서를 따른다. 넣은 섹션이 있으면 그 첫 섹션을 고른다.
    func insertLayers(
        sections newSections: [CourseSection],
        images newImages: [CourseImageLayer],
        order newIDs: [UUID],
        atLayerIndex layerIndex: Int,
        actionName: String
    ) {
        guard !newSections.isEmpty || !newImages.isEmpty else { return }
        let old = takeSnapshot()
        var reordered = layerIDs
        reordered.insert(contentsOf: newIDs, at: min(max(layerIndex, 0), reordered.count))
        let rank = Dictionary(uniqueKeysWithValues: reordered.enumerated().map { ($1, $0) })
        sections = (sections + newSections).sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        imageLayers = (imageLayers + newImages).sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        Self.assignMissingColors(in: &sections)
        layerOrder = reordered
        if let first = newSections.first { selectedSectionID = first.id }
        registerUndo(before: old, actionName: actionName)
    }

    /// 레이어 목록(`layerIDs`)에서 순서를 옮긴다. 섹션이 옮겨지면 주행 순서도 함께 바뀐다.
    func moveLayers(fromOffsets source: IndexSet, toOffset destination: Int) {
        let current = layerIDs
        var reordered = current
        let moving = source.map { reordered[$0] }
        let insertAt = destination - source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { reordered.remove(at: index) }
        reordered.insert(contentsOf: moving, at: min(max(insertAt, 0), reordered.count))
        guard reordered != current else { return }

        let old = takeSnapshot()
        let rank = Dictionary(uniqueKeysWithValues: reordered.enumerated().map { ($1, $0) })
        sections.sort { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        // 이미지 배열도 레이어 순서에 맞춰 둔다. 지도는 이 순서대로 이미지를 얹는다.
        imageLayers.sort { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
        layerOrder = reordered
        registerUndo(before: old, actionName: "레이어 순서 변경")
    }

    /// 고른 것이 둘 이상이고 모두 섹션일 때만 합칠 수 있다.
    func canMergeSections(ids: Set<UUID>) -> Bool {
        let sectionIDs = Set(sections.map(\.id))
        return ids.count >= 2 && ids.isSubset(of: sectionIDs)
    }

    /// 고른 섹션들을 목록 순서대로 이어 하나로 만든다. 사이에 다른 레이어가 있어도 잇는다.
    /// 결과는 맨 위 섹션 자리에 놓이고 이름·색·투명도도 그 섹션 것을 쓴다.
    /// 하나라도 코스에 들어 있었으면 결과도 코스에 넣는다(가림도 풀린다). 경로가 빈 섹션은 건너뛴다.
    /// 섹션 사이는 직선으로 잇되, `routedBridges`에 그 사이의 경로가 있으면 그 경로로 잇는다.
    func mergeSections(ids: Set<UUID>, routedBridges: [CourseMergeBridge] = []) {
        guard canMergeSections(ids: ids) else { return }
        let picked = sections.filter { ids.contains($0.id) }
        guard var merged = picked.first else { return }
        for next in picked.dropFirst() {
            merged = Self.joined(merged, next, routedBridges: routedBridges)
        }
        if picked.contains(where: \.isCourse) { merged.isCourse = true }

        let old = takeSnapshot()
        let removed = Set(picked.dropFirst().map(\.id))
        sections = sections.compactMap { section in
            if section.id == merged.id { return merged }
            return removed.contains(section.id) ? nil : section
        }
        selectedSectionID = merged.id
        registerUndo(before: old, actionName: "섹션 합치기")
    }

    /// 고른 섹션을 합칠 때 이어야 하는 틈들(앞 섹션의 끝 → 다음 섹션의 처음)을 목록 순서대로 돌려준다.
    /// 경로를 찾아 이을 때 이 틈마다 경로를 구해 `mergeSections`에 넘긴다.
    func mergeGaps(ids: Set<UUID>) -> [(from: CourseRoutePoint, to: CourseRoutePoint)] {
        guard canMergeSections(ids: ids) else { return [] }
        let picked = sections.filter { ids.contains($0.id) && !$0.routePoints.isEmpty }
        return zip(picked, picked.dropFirst()).compactMap { left, right in
            guard let from = left.routePoints.last, let to = right.routePoints.first else { return nil }
            return (from, to)
        }
    }

    /// 고른 섹션과 이미지를 한꺼번에 지운다. 섹션이 모두 없어지면 빈 섹션 하나를 남긴다.
    func deleteLayers(ids: Set<UUID>) {
        let removesSections = sections.contains { ids.contains($0.id) }
        let removesImages = imageLayers.contains { ids.contains($0.id) }
        guard removesSections || removesImages else { return }

        let old = takeSnapshot()
        let selectedIndex = selectedSectionIndex
        imageLayers.removeAll { ids.contains($0.id) }
        if removesSections {
            let remaining = sections.filter { !ids.contains($0.id) }
            if remaining.isEmpty {
                // 지운 맨 위 섹션의 이름·색을 이은 빈 섹션을 그 자리에 둔다.
                let first = sections.first { ids.contains($0.id) } ?? sections[0]
                let empty = CourseSection(id: first.id, name: first.name, colorHex: first.colorHex)
                sections = [empty]
                selectedSectionID = empty.id
            } else {
                sections = remaining
                if ids.contains(selectedSectionID) {
                    // 지운 선택 섹션 자리에 가장 가까운 남은 섹션을 고른다.
                    selectedSectionID = remaining[min(selectedIndex, remaining.count - 1)].id
                }
            }
        }
        registerUndo(before: old, actionName: removesSections ? "레이어 삭제" : "이미지 삭제")
    }

    /// 두 섹션을 이어 하나로 만든다. 왼쪽 끝과 오른쪽 처음을 직선 구간으로 잇고, 오른쪽 큐의 거리를 그만큼 민다.
    /// 그 두 점 사이의 경로가 `routedBridges`에 있으면 직선 대신 그 경로로 잇는다.
    /// 경로가 빈 쪽은 그대로 건너뛴다. 이름·색 같은 속성은 왼쪽 것을 쓴다.
    private static func joined(
        _ left: CourseSection,
        _ right: CourseSection,
        routedBridges: [CourseMergeBridge] = []
    ) -> CourseSection {
        var left = left
        if left.routePoints.isEmpty {
            left.routePoints = right.routePoints
            left.legs = right.legs
            left.cuePoints = right.cuePoints
        } else if !right.routePoints.isEmpty {
            let leftDistanceMeters = left.distanceKm * 1000
            let from = left.routePoints[left.routePoints.count - 1]
            let to = right.routePoints[0]
            let routed = routedBridges.first { $0.from == from && $0.to == to && $0.trackPoints.count >= 2 }
            let bridgeDistanceKm = routed.map { distanceKm(of: $0.trackPoints) }
                ?? Geo.haversineKm(from.lat, from.lon, to.lat, to.lon)
            let bridge = routed.map { CourseLeg(kind: .routed, trackPoints: $0.trackPoints) } ?? CourseLeg(
                kind: .straight,
                trackPoints: [
                    TrackPointCodable(
                        lat: from.lat, lon: from.lon,
                        ele: left.trackPoints.last?.ele,
                        cumKm: 0
                    ),
                    TrackPointCodable(
                        lat: to.lat, lon: to.lon,
                        ele: right.trackPoints.first?.ele,
                        cumKm: bridgeDistanceKm
                    ),
                ]
            )
            left.routePoints.append(contentsOf: right.routePoints)
            left.legs.append(bridge)
            left.legs.append(contentsOf: right.legs)
            let cueOffset = leftDistanceMeters + bridgeDistanceKm * 1000
            left.cuePoints.append(contentsOf: right.cuePoints.map { cue in
                var copy = cue
                copy.distanceMeters += cueOffset
                return copy
            })
            left.cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        }
        return left
    }

    /// 활성 섹션을 지정한 로컬 누적 거리에서 둘로 나눈다.
    @discardableResult
    func splitSelectedSection(atDistanceKm distanceKm: Double) -> Bool {
        let index = selectedSectionIndex
        let section = sections[index]
        let epsilon = 0.000_001
        guard section.routePoints.count >= 2,
              distanceKm > epsilon,
              distanceKm < section.distanceKm - epsilon else { return false }

        var legStartKm = 0.0
        for legIndex in section.legs.indices {
            let leg = section.legs[legIndex]
            let legDistanceKm = Self.distanceKm(of: leg.trackPoints)
            let legEndKm = legStartKm + legDistanceKm

            if abs(distanceKm - legStartKm) <= epsilon, legIndex > 0 {
                split(section: section, sectionIndex: index, atRoutePoint: legIndex, distanceKm: distanceKm)
                return true
            }
            if abs(distanceKm - legEndKm) <= epsilon, legIndex + 1 < section.routePoints.count - 1 {
                split(section: section, sectionIndex: index, atRoutePoint: legIndex + 1, distanceKm: distanceKm)
                return true
            }
            if distanceKm > legStartKm, distanceKm < legEndKm,
               let splitLegs = Self.split(leg: leg, atDistanceKm: distanceKm - legStartKm) {
                let old = takeSnapshot()
                let splitPoint = splitLegs.point
                let leftRoutePoint = CourseRoutePoint(lat: splitPoint.lat, lon: splitPoint.lon)
                let rightRoutePoint = CourseRoutePoint(lat: splitPoint.lat, lon: splitPoint.lon)

                // 왼쪽은 이름·색·가림·코스 상태를 그대로 잇고, 오른쪽은 새 색을 받는다.
                var left = section
                left.routePoints = Array(section.routePoints.prefix(legIndex + 1)) + [leftRoutePoint]
                left.legs = Array(section.legs.prefix(legIndex)) + [splitLegs.left]
                left.cuePoints = section.cuePoints.filter { $0.distanceMeters < distanceKm * 1000 }
                let right = CourseSection(
                    routePoints: [rightRoutePoint] + Array(section.routePoints.suffix(from: legIndex + 1)),
                    legs: [splitLegs.right] + Array(section.legs.suffix(from: legIndex + 1)),
                    cuePoints: shiftedRightCues(section.cuePoints, splitMeters: distanceKm * 1000),
                    isHidden: section.isHidden,
                    isCourse: section.isCourse
                )
                sections[index] = left
                sections.insert(right, at: index + 1)
                Self.assignMissingColors(in: &sections)
                inheritInOtherCourses(right.id, from: left.id)
                selectedSectionID = right.id
                registerUndo(before: old, actionName: "섹션 분할")
                return true
            }
            legStartKm = legEndKm
        }
        return false
    }

    // MARK: - 코스 전체 기준 값

    /// 코스 전체(코스에 넣은 섹션) 기준으로 미리 계산해 둔 값. `sections`가 바뀌면 버린다.
    /// 화면이 다시 그려질 때마다(마우스가 움직일 때마다) 읽히므로 매번 만들지 않는다.
    private struct Derived {
        var distancesKm: [Double] = []
        var sectionTrackPoints: [[TrackPoint]] = []
        var trackPoints: [TrackPoint] = []
        var cuePoints: [CourseCuePoint] = []
        /// `sections`와 같은 순서의 섹션별 획득고도·누적 하강(m).
        var elevationGainsM: [Double] = []
        var elevationLossesM: [Double] = []
        /// 지도에는 보이지만 코스에서 뺀 섹션의 트랙. 거리는 섹션 기준이다.
        var referenceTrackPoints: [UUID: [TrackPoint]] = [:]
    }

    @ObservationIgnored private var derivedCache: Derived?

    private var derived: Derived {
        // `sections`를 읽어 두어야 이 값을 쓰는 뷰가 섹션 변경을 따라온다.
        let sections = sections
        if let derivedCache { return derivedCache }
        var result = Derived()
        var offset = 0.0
        for section in sections {
            let points = section.trackPoints
            let lengthKm = points.last?.cumKm ?? 0
            result.distancesKm.append(lengthKm)
            result.elevationGainsM.append(section.elevationGainM)
            result.elevationLossesM.append(section.elevationLossM)
            guard section.isCourse else {
                if !section.isHidden, points.count >= 2 {
                    result.referenceTrackPoints[section.id] = points
                }
                continue
            }
            let shifted = points.map { point in
                TrackPoint(
                    lat: point.lat, lon: point.lon, ele: point.ele, time: point.time,
                    cumKm: offset + point.cumKm
                )
            }
            result.sectionTrackPoints.append(shifted)
            result.trackPoints.append(contentsOf: shifted)
            result.cuePoints.append(contentsOf: section.cuePoints.map { cue in
                var copy = cue
                copy.distanceMeters += offset * 1000
                return copy
            })
            offset += lengthKm
        }
        result.cuePoints.sort { $0.distanceMeters < $1.distanceMeters }
        derivedCache = result
        return result
    }

    /// 코스에 넣은 섹션을 이은 트랙. 거리는 코스 전체 기준이다.
    var allCourseTrackPoints: [TrackPoint] { derived.trackPoints }

    /// 지도에는 보이지만 코스에서 뺀 섹션의 트랙(섹션 ID별). 거리는 섹션 기준이다.
    var referenceTrackPoints: [UUID: [TrackPoint]] { derived.referenceTrackPoints }

    var allCourseSectionTrackPoints: [[TrackPoint]] { derived.sectionTrackPoints }

    /// `allCourseSectionTrackPoints`와 같은 순서의 섹션 이름.
    var allCourseSectionNames: [String] {
        sections.filter(\.isCourse).map(\.name)
    }

    /// 코스에 넣은 섹션의 큐를 거리 순으로 모은 것. 거리는 코스 전체 기준이다.
    var allCourseCuePoints: [CourseCuePoint] { derived.cuePoints }

    /// 큐시트를 레이어(섹션)별로 나눈 것. 코스에 넣은 섹션 순서이며 큐가 없는 섹션은 뺀다.
    struct CueGroup: Identifiable {
        var id: UUID { sectionID }
        var sectionID: UUID
        var name: String
        var colorHex: String?
        var cues: [CourseCuePoint]
    }

    var allCourseCueGroups: [CueGroup] {
        let sections = sections
        var sectionIDByCueID: [UUID: UUID] = [:]
        for section in sections where section.isCourse {
            for cue in section.cuePoints { sectionIDByCueID[cue.id] = section.id }
        }
        var cuesBySection: [UUID: [CourseCuePoint]] = [:]
        for cue in derived.cuePoints {
            guard let sectionID = sectionIDByCueID[cue.id] else { continue }
            cuesBySection[sectionID, default: []].append(cue)
        }
        return sections.enumerated().compactMap { index, section in
            guard section.isCourse, let cues = cuesBySection[section.id], !cues.isEmpty else { return nil }
            return CueGroup(sectionID: section.id, name: section.displayName(at: index),
                            colorHex: section.colorHex, cues: cues)
        }
    }

    func elevationGainM(forSectionAt index: Int) -> Double { derived.elevationGainsM[index] }
    func elevationLossM(forSectionAt index: Int) -> Double { derived.elevationLossesM[index] }

    /// 코스 트랙에서 각 큐가 놓인 점과, 코스 처음부터의 오르내림.
    /// 큐마다 트랙 전체를 훑어야 해서, 섹션을 고를 때처럼 화면만 다시 그릴 때는 다시 구하지 않는다.
    private struct CueLocations {
        var trackIndices: [UUID: Int]
        var progress: RouteElevationProgress
    }

    @ObservationIgnored private var cueLocationCache: CueLocations?

    private var cueLocations: CueLocations {
        // `derived`가 `sections`를 읽어 두므로, 이 값을 쓰는 뷰도 섹션 변경을 따라온다.
        let derived = derived
        if let cueLocationCache { return cueLocationCache }
        var indices: [UUID: Int] = [:]
        for cue in derived.cuePoints {
            indices[cue.id] = cueTrackIndex(cue, in: derived.trackPoints)
        }
        let result = CueLocations(
            trackIndices: indices,
            progress: RouteElevationProgress(trackPoints: derived.trackPoints)
        )
        cueLocationCache = result
        return result
    }

    /// `allCourseTrackPoints` 처음부터의 누적 오르내림.
    var courseElevationProgress: RouteElevationProgress { cueLocations.progress }

    /// 큐가 `allCourseTrackPoints`의 몇 번째 점에 놓이는지. 코스에 없는 큐는 직접 찾는다.
    func courseTrackIndex(for cue: CourseCuePoint) -> Int? {
        if let index = cueLocations.trackIndices[cue.id] { return index }
        return cueTrackIndex(cue, in: derived.trackPoints)
    }

    // MARK: - 고도 채우기

    /// 이번에 새로 그린 leg 가운데 고도가 하나라도 빠진 것. 고도 없이 오는 경로(OSRM·오프라인 지도)와 직선 구간이 여기에 걸린다.
    /// 파일을 열 때부터 고도가 없던 leg는 채우지 않는다(섹션의 고도 새로고침으로 채운다).
    var legsMissingElevation: [CourseLeg] {
        guard !legIDsAwaitingElevation.isEmpty else { return [] }
        return sections.flatMap(\.legs).filter { leg in
            legIDsAwaitingElevation.contains(leg.id) && leg.trackPoints.contains { $0.ele == nil }
        }
    }

    /// 선택한 섹션에서 `old` 뒤로 새로 생겼거나 형상이 바뀐 leg를 고도 채우기 대상으로 표시한다.
    private func markDrawnLegs(since old: Snapshot) {
        let before = Dictionary(
            old.sections.flatMap(\.legs).map { ($0.id, $0.trackPoints) },
            uniquingKeysWith: { first, _ in first }
        )
        for leg in sections[selectedSectionIndex].legs where before[leg.id] != leg.trackPoints {
            legIDsAwaitingElevation.insert(leg.id)
        }
    }

    /// `legsMissingElevation`이 바뀔 때만 달라지는 키. 고도 채우기 task의 id로 쓴다.
    var elevationFillKey: String {
        legsMissingElevation.map { leg in
            let first = leg.trackPoints.first
            return "\(leg.id):\(leg.trackPoints.count):\(first?.lat ?? 0),\(first?.lon ?? 0)"
        }.joined(separator: "|")
    }

    /// 조회한 고도를 leg에 넣는다. 그사이 형상이 바뀐 leg는 건너뛴다.
    /// 사용자 편집이 아니므로 undo에 올리지 않는다.
    func applyFilledElevations(_ filled: [UUID: [TrackPointCodable]]) {
        if replaceElevations(filled) { syncToCourse() }
        legIDsAwaitingElevation.subtract(filled.keys)
    }

    /// 새로고침한 고도로 leg의 고도를 덮어쓴다. 사용자가 고른 동작이라 undo에 올린다.
    func applyRefreshedElevations(_ refreshed: [UUID: [TrackPointCodable]], actionName: String = "고도 새로고침") {
        let old = takeSnapshot()
        guard replaceElevations(refreshed) else { return }
        registerUndo(before: old, actionName: actionName)
    }

    /// 형상이 그대로인 leg의 트랙포인트를 바꾼다. 바뀐 것이 있으면 true.
    @discardableResult
    private func replaceElevations(_ replacements: [UUID: [TrackPointCodable]]) -> Bool {
        guard !replacements.isEmpty else { return false }
        var updated = sections
        var changed = false
        for sectionIndex in updated.indices {
            for legIndex in updated[sectionIndex].legs.indices {
                let leg = updated[sectionIndex].legs[legIndex]
                guard let points = replacements[leg.id],
                      points.count == leg.trackPoints.count,
                      points != leg.trackPoints,
                      zip(points, leg.trackPoints).allSatisfy({ $0.lat == $1.lat && $0.lon == $1.lon })
                else { continue }
                updated[sectionIndex].legs[legIndex].trackPoints = points
                changed = true
            }
        }
        if changed { sections = updated }
        return changed
    }

    private func replaceLegTrackPoints(_ points: [[TrackPointCodable]]) {
        var legs = sections[selectedSectionIndex].legs
        if legs.count == points.count {
            for index in points.indices { legs[index].trackPoints = points[index] }
        } else {
            legs = points.map { CourseLeg(kind: .routed, trackPoints: $0) }
        }
        sections[selectedSectionIndex].legs = legs
    }

    private func split(
        section: CourseSection,
        sectionIndex: Int,
        atRoutePoint routePointIndex: Int,
        distanceKm: Double
    ) {
        let old = takeSnapshot()
        var rightStart = section.routePoints[routePointIndex]
        rightStart.id = UUID()
        var left = section
        left.routePoints = Array(section.routePoints.prefix(routePointIndex + 1))
        left.legs = Array(section.legs.prefix(routePointIndex))
        left.cuePoints = section.cuePoints.filter { $0.distanceMeters < distanceKm * 1000 }
        let right = CourseSection(
            routePoints: [rightStart] + Array(section.routePoints.suffix(from: routePointIndex + 1)),
            legs: Array(section.legs.suffix(from: routePointIndex)),
            cuePoints: shiftedRightCues(section.cuePoints, splitMeters: distanceKm * 1000),
            isHidden: section.isHidden,
            isCourse: section.isCourse
        )
        sections[sectionIndex] = left
        sections.insert(right, at: sectionIndex + 1)
        Self.assignMissingColors(in: &sections)
        inheritInOtherCourses(right.id, from: left.id)
        selectedSectionID = right.id
        registerUndo(before: old, actionName: "섹션 분할")
    }

    private func shiftedRightCues(_ cues: [CourseCuePoint], splitMeters: Double) -> [CourseCuePoint] {
        cues.filter { $0.distanceMeters >= splitMeters }.map { cue in
            var copy = cue
            copy.distanceMeters -= splitMeters
            return copy
        }
    }

    private static func distanceKm(of points: [TrackPointCodable]) -> Double {
        guard points.count > 1 else { return 0 }
        return (1 ..< points.count).reduce(0) { distance, index in
            let previous = points[index - 1]
            let current = points[index]
            return distance + Geo.haversineKm(previous.lat, previous.lon, current.lat, current.lon)
        }
    }

    private static func split(
        leg: CourseLeg,
        atDistanceKm targetKm: Double
    ) -> (left: CourseLeg, right: CourseLeg, point: TrackPointCodable)? {
        let points = leg.trackPoints
        guard points.count >= 2 else { return nil }
        var distance = 0.0
        for index in 1 ..< points.count {
            let previous = points[index - 1]
            let current = points[index]
            let segmentDistance = Geo.haversineKm(previous.lat, previous.lon, current.lat, current.lon)
            guard segmentDistance > 0 else { continue }
            if distance + segmentDistance >= targetKm {
                let fraction = min(1, max(0, (targetKm - distance) / segmentDistance))
                let elevation: Double? = {
                    guard let a = previous.ele, let b = current.ele else { return previous.ele ?? current.ele }
                    return a + (b - a) * fraction
                }()
                let point = TrackPointCodable(
                    lat: previous.lat + (current.lat - previous.lat) * fraction,
                    lon: previous.lon + (current.lon - previous.lon) * fraction,
                    ele: elevation,
                    cumKm: targetKm
                )
                let leftPoints: [TrackPointCodable]
                let rightPoints: [TrackPointCodable]
                if fraction >= 1 - 0.000_000_001 {
                    leftPoints = Array(points.prefix(index + 1))
                    rightPoints = Array(points.suffix(from: index)).enumerated().map { offset, value in
                        var copy = value
                        if offset == 0 { copy.cumKm = 0 }
                        return copy
                    }
                } else {
                    leftPoints = Array(points.prefix(index)) + [point]
                    rightPoints = [TrackPointCodable(lat: point.lat, lon: point.lon, ele: point.ele, cumKm: 0)]
                        + Array(points.suffix(from: index))
                }
                return (
                    CourseLeg(kind: leg.kind, trackPoints: leftPoints),
                    CourseLeg(kind: leg.kind, trackPoints: rightPoints),
                    point
                )
            }
            distance += segmentDistance
        }
        return nil
    }
}

// MARK: - CourseLayer

/// 레이어 목록의 한 줄. 섹션이거나 지도에 까는 이미지다.
enum CourseLayer: Identifiable {
    /// `index`는 `sections` 안의 위치(주행 순서).
    case section(CourseSection, index: Int)
    case image(CourseImageLayer)

    var id: UUID {
        switch self {
        case .section(let section, _): section.id
        case .image(let image): image.id
        }
    }
}
