import SwiftUI
import AppKit
import CourseBoyKit
import CourseBoyMapFile

/// 별도 윈도우에서 단일 코스를 보여주는 워크스페이스 (보기 전용).
/// 좌측 사이드바 없이, 가운데 지도 + 우측 CourseDetailView 인스펙터로 구성된다.
/// 3D 경로와 편집 화면은 문서 뷰가 전달한 액션으로 전환한다.
struct CourseWorkspaceView: View {
    @ObservedObject var course: CourseRecord
    var container: AppContainer
    /// 지도에 참고로 함께 그리는 다른 코스 파일들. 편집 화면을 다녀와도 남도록 문서 뷰가 들고 있다.
    @Binding var referenceRoutes: [CourseReferenceRoute]
    /// 섹션마다 잠깐 입힌 지도 선 모양(섹션 ID → 모양).
    @Binding var sectionStyles: [UUID: CourseSectionLineStyle]
    /// 지도에서 직접 조절하고 있는 이미지 레이어.
    var selectedImageLayerID: Binding<UUID?> = .constant(nil)
    /// 이미지 레이어 목록을 바꿨을 때 호출한다. 문서에 반영하고 실행 취소에 올린다.
    var onImageLayersEdit: ((CourseImageLayerEdit) -> Void)? = nil
    var fileURL: URL? = nil
    var onEdit: () -> Void
    var onShare: () -> Void
    var onShow3D: () -> Void

    @State private var highlightPoints: [TrackPoint] = []
    @State private var hoverInfo: RouteHoverInfo?
    @State private var selectedCueIDs: Set<UUID> = []
    @AppStorage(CuesheetDisplay.showsStorageKey) private var showsCuesheet = true
    @State private var rangeSelection: ChartRangeSelection?
    @State private var pinnedDistanceKm: Double?
    @State private var isInspectorPresented = true
    /// 증가시키면 고도 그래프·지도가 전체 보기로 돌아간다.
    @State private var zoomResetToken = 0
    /// 설정에서 고른 지도 파일로 구한 노면. 노면 소스가 없으면 nil.
    @State private var surfaceStatus: CourseSurfaceStatus?

    /// 보이는 섹션의 색(`sectionTracks`와 같은 순서). 이 창에서 바꾼 섹션 색을 반영한다.
    private var displaySectionColorHexes: [String?] {
        zip(course.visibleSections, course.visibleSectionColorHexes).map { section, hex in
            sectionStyles[section.id]?.colorHex ?? hex
        }
    }

    private var selectedCueID: UUID? {
        selectedCueIDs.count == 1 ? selectedCueIDs.first : nil
    }

    var body: some View {
        workspace(for: course)
            .navigationTitle(course.title)
            .navigationSubtitle("코스")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onEdit) {
                        Label("편집", systemImage: "pencil")
                    }
                    .help("코스 편집")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button(action: onShare) {
                        Label("공유 이미지", systemImage: "square.and.arrow.up")
                    }
                    .disabled(course.allTrackPoints.isEmpty)
                    .help("코스 공유 이미지 만들기")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button(action: onShow3D) {
                        Label("3D 경로", systemImage: "view.3d")
                    }
                    .disabled(course.allTrackPoints.isEmpty)
                    .help("3D 경로 보기")
                }
            }
            .onEscapeKey(isEnabled: rangeSelection != nil) { clearRangeSelection() }
            .task(id: CourseSurfaceTaskKey(trackPoints: course.allTrackPoints)) {
                await loadSurface(course.allTrackPoints)
            }
            .focusedSceneValue(\.courseCommandHandler, makeHandler())
            .focusedSceneValue(\.courseSectionCommandHandler, makeSectionHandler())
            .focusedSceneValue(\.courseFileCommandHandler, makeFileHandler())
    }

    @ViewBuilder
    private func workspace(for course: CourseRecord) -> some View {
        let pts = course.allTrackPoints
        NavigationSplitView {
            VStack(spacing: 0) {
                CourseCuesheetSidebar(
                    course: course,
                    sectionStyles: $sectionStyles,
                    referenceRoutes: $referenceRoutes,
                    selectedImageLayerID: selectedImageLayerID,
                    onImageLayersEdit: onImageLayersEdit,
                    hasSurface: surfaceStatus?.analysis != nil,
                    fileURL: fileURL,
                    selectedCueIDs: $selectedCueIDs,
                    onSelectSectionRange: { selectSectionRange($0) },
                    onVisibilityChange: {
                        rangeSelection = nil
                        pinnedDistanceKm = nil
                    }
                )
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            contentPane(trackPoints: pts, course: course)
        }
        // 편집 화면과 같이 인스펙터를 사이드바와 같은 단계에 두어 둘 다 창 전체 높이 패널로 접히게 한다.
        .inspector(isPresented: $isInspectorPresented) {
            Group {
                if rangeSelection != nil || pinnedDistanceKm != nil {
                    SelectionInspectorStack(
                        trackPoints: pts,
                        rangeSelection: rangeSelection,
                        pinnedDistanceKm: pinnedDistanceKm,
                        onClearRange: clearRangeSelection,
                        onClearPin: { pinnedDistanceKm = nil }
                    )
                } else {
                    CourseCueInspectorView(course: course, selectedCueID: selectedCueID, surfaceStatus: surfaceStatus)
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
            .toolbar {
                // 인스펙터 접기 버튼은 인스펙터 쪽 툴바 끝에 둔다(사이드바 접기 버튼과 대칭).
                Spacer()
                InspectorToggleButton(isPresented: $isInspectorPresented)
            }
        }
        .onChange(of: selectedCueIDs) { _, ids in
            syncRangeSelectionFromCueSelection(ids, trackPoints: pts, course: course)
        }
        .onChange(of: course.cuePoints.map(\.id)) { _, ids in
            let validIDs = Set(ids)
            let validSelection = selectedCueIDs.intersection(validIDs)
            if selectedCueIDs != validSelection {
                selectedCueIDs = validSelection
            } else {
                syncRangeSelectionFromCueSelection(validSelection, trackPoints: pts, course: course)
            }
        }
    }

    /// 지도에서 끌어 바꾼(또는 지도가 처음 자리를 잡아 준) 이미지 레이어를 문서에 반영한다.
    private func commitImageLayerFromMap(_ layer: CourseImageLayer, in course: CourseRecord) {
        var layers = course.imageLayers
        guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        let actionName = layers[index].isPlaced ? "이미지 조절" : "이미지 배치"
        layers[index] = layer
        onImageLayersEdit?(CourseImageLayerEdit(layers: layers, actionName: actionName))
    }

    @ViewBuilder
    private func contentPane(trackPoints pts: [TrackPoint], course: CourseRecord) -> some View {
        if pts.isEmpty && !course.imageLayers.isEmpty {
            // 경로가 아직 없어도 이미지를 먼저 깔고 맞춘 뒤 편집 화면에서 따라 그릴 수 있게 지도를 보여 준다.
            RouteMapView(
                trackPoints: [],
                hoverInfo: $hoverInfo,
                showsRouteColorMenu: false,
                referenceRoutes: referenceRoutes,
                imageLayers: course.imageLayers,
                selectedImageLayerID: selectedImageLayerID,
                onImageLayerChange: onImageLayersEdit == nil ? nil : { commitImageLayerFromMap($0, in: course) }
            )
        } else if pts.isEmpty {
            ContentUnavailableView {
                Label("경로 데이터 없음", systemImage: "map")
            } description: {
                Text("이 코스에는 아직 경로 데이터가 없습니다.")
            }
        } else {
            let focusKm = focusedDistanceKm(for: pts, course: course)
            VStack(spacing: 0) {
                RouteMapView(
                    trackPoints: pts,
                    sectionTrackPoints: course.adjustedSectionTrackPoints,
                    sectionColorHexes: displaySectionColorHexes,
                    highlightPoints: highlightPoints,
                    cuePoints: showsCuesheet ? course.cuePoints : [],
                    focusedCueID: selectedCueID,
                    onDeselectFocus: {
                        selectedCueIDs.removeAll()
                        rangeSelection = nil
                        pinnedDistanceKm = nil
                    },
                    onSelectCue: {
                        selectedCueIDs = [$0]
                        rangeSelection = nil
                    },
                    hoverInfo: $hoverInfo,
                    rangeSelection: rangeSelection,
                    pinnedDistanceKm: pinnedDistanceKm,
                    onPinDistance: { km in
                        pinnedDistanceKm = km
                    },
                    zoomsToRangeSelection: true,
                    zoomResetToken: zoomResetToken,
                    surfaceAnalysis: surfaceStatus?.analysis,
                    showsRouteColorMenu: false,
                    referenceRoutes: referenceRoutes,
                    sectionOpacities: course.visibleSections.map { sectionStyles[$0.id]?.opacity ?? 1 },
                    imageLayers: course.imageLayers,
                    selectedImageLayerID: selectedImageLayerID,
                    onImageLayerChange: onImageLayersEdit == nil ? nil : { commitImageLayerFromMap($0, in: course) }
                )
                Divider()
                ElevationChartView(
                    trackPoints: pts,
                    markers: markers(for: pts, course: course),
                    focusedDistanceKm: focusKm,
                    hoverInfo: $hoverInfo,
                    rangeSelection: $rangeSelection,
                    pinnedDistanceKm: $pinnedDistanceKm,
                    onClearRangeSelection: clearRangeSelection,
                    zoomsToRangeSelection: true,
                    zoomResetToken: zoomResetToken,
                    onBackgroundClick: { selectedCueIDs.removeAll() },
                    unpavedRangesKm: surfaceStatus?.analysis?.unpavedRuns.map { $0.startKm...$0.endKm } ?? [],
                    sectionBands: elevationSectionBands(for: course)
                )
            }
        }
    }


    /// 노면 소스가 있으면 코스의 노면을 구한다. 같은 코스·지도 조합의 결과는 저장해 두고 다시 쓴다.
    private func loadSurface(_ trackPoints: [TrackPoint]) async {
        let store = MapFileStore.shared
        guard store.surfaceSource != nil, trackPoints.count >= 2 else {
            surfaceStatus = nil
            return
        }
        if surfaceStatus?.analysis == nil {
            surfaceStatus = .loading
        }
        let status = await store.surfaceStatus(for: trackPoints)
        guard !Task.isCancelled else { return }
        surfaceStatus = status
    }

    /// 고도 그래프 바닥에 띠로 표시할 섹션. 색은 지도의 섹션 선과 같다.
    private func elevationSectionBands(for course: CourseRecord) -> [ElevationSectionBand] {
        zip(course.sectionTracks, displaySectionColorHexes).map { track, colorHex in
            let lengthKm = track.points.last?.cumKm ?? 0
            return ElevationSectionBand(
                rangeKm: track.courseStartKm ... (track.courseStartKm + lengthKm),
                color: Color(nsColor: SectionPalette.nsColor(colorHex)),
                isSelected: false
            )
        }
    }

    private func focusedDistanceKm(for pts: [TrackPoint], course: CourseRecord) -> Double? {
        guard let id = selectedCueID,
              let cue = course.cuePoints.first(where: { $0.id == id }),
              let idx = cueTrackIndex(cue, in: pts) else { return nil }
        return pts[idx].cumKm
    }

    private func markers(for pts: [TrackPoint], course: CourseRecord) -> [ElevationMarker] {
        guard showsCuesheet else { return [] }
        return course.cuePoints.compactMap { cue in
            guard let idx = cueTrackIndex(cue, in: pts) else { return nil }
            return ElevationMarker(
                id: cue.id.uuidString,
                cumKm: pts[idx].cumKm,
                label: cue.name,
                color: .cyan
            )
        }
    }

    // MARK: - Command Handler

    private func makeHandler() -> CourseCommandHandler? {
        return CourseCommandHandler(
            edit: onEdit,
            share: onShare,
            copySegmentInfo: { copySegmentInfoToPasteboard(course) },
            canShare: !course.allTrackPoints.isEmpty,
            canCopySegmentInfo: !course.segmentSnapshots.isEmpty
        )
    }

    /// 보기 화면에서는 섹션 목록에서 고른 색처럼 이 창에서만 바꾸고 파일에 저장하지 않는다.
    private func makeSectionHandler() -> CourseSectionCommandHandler {
        let fileHexes = course.resolvedSectionColorHexes
        return CourseSectionCommandHandler(
            setAllColors: { hex in
                for (section, fileHex) in zip(course.sections, fileHexes) {
                    var style = sectionStyles[section.id] ?? CourseSectionLineStyle()
                    style.colorHex = hex.caseInsensitiveCompare(fileHex) == .orderedSame ? nil : hex
                    sectionStyles[section.id] = style == CourseSectionLineStyle() ? nil : style
                }
            },
            initialColorHex: course.sections.first.flatMap { sectionStyles[$0.id]?.colorHex } ?? fileHexes.first,
            canSetColors: !course.sections.isEmpty
        )
    }

    private func copySegmentInfoToPasteboard(_ course: CourseRecord) {
        let text = course.segmentClipboardText
        guard !text.isEmpty else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(text, forType: .string) {
            NSSound.beep()
        }
    }

    private func makeFileHandler() -> CourseFileCommandHandler? {
        return CourseFileCommandHandler(
            exportTCX: { saveCourseTCX(course) },
            exportGPX: { saveCourseGPX(course) },
            canExport: !course.allTrackPoints.isEmpty
        )
    }

    private func saveCourseGPX(_ course: CourseRecord) {
        Exporter.saveGPX(filename: course.title) {
            try? CourseGPXFileCoder.makeGPXData(from: course)
        }
    }

    private func saveCourseTCX(_ course: CourseRecord) {
        Exporter.saveTCX(filename: course.title) { options in
            let cues = applyExportOptions(options, to: course.cuePoints)
            return try? CourseTCXFileCoder.makeTCXData(
                title: course.title,
                tracks: course.adjustedSectionTrackPoints,
                trackNames: course.visibleSections.map(\.name),
                cuePoints: cues
            )
        }
    }

    private func applyExportOptions(_ options: TCXExportOptions, to cuePoints: [CourseCuePoint]) -> [CourseCuePoint] {
        guard options.useNameAsNotes else { return cuePoints }
        return cuePoints.map { cue in
            var copy = cue
            copy.notes = cue.name
            return copy
        }
    }

    private func syncRangeSelectionFromCueSelection(
        _ ids: Set<UUID>,
        trackPoints pts: [TrackPoint],
        course: CourseRecord
    ) {
        guard ids.count == 2 else {
            if rangeSelection?.isDragging != true {
                rangeSelection = nil
            }
            return
        }

        let selectedCues = course.cuePoints
            .filter { ids.contains($0.id) }
            .sorted { $0.distanceMeters < $1.distanceMeters }
        guard selectedCues.count == 2 else {
            rangeSelection = nil
            return
        }

        let startKm = cueDistanceKm(selectedCues[0], trackPoints: pts)
        let endKm = cueDistanceKm(selectedCues[1], trackPoints: pts)
        guard abs(endKm - startKm) > 0 else {
            rangeSelection = nil
            return
        }

        rangeSelection = ChartRangeSelection(startKm: startKm, endKm: endKm, isDragging: false)
    }

    /// 섹션의 코스 거리 범위를 구간으로 선택한다.
    /// 큐 선택을 비우면 `onChange`가 구간도 지우므로, 그 뒤에 구간을 설정한다.
    private func selectSectionRange(_ range: ClosedRange<Double>) {
        let selection = ChartRangeSelection(
            startKm: range.lowerBound, endKm: range.upperBound, isDragging: false
        )
        pinnedDistanceKm = nil
        if selectedCueIDs.isEmpty {
            rangeSelection = selection
        } else {
            selectedCueIDs.removeAll()
            DispatchQueue.main.async { rangeSelection = selection }
        }
    }

    /// 구간 선택을 해제한다(ESC·해제 버튼). 큐 두 개를 골라 생긴 구간이면 그 큐 선택도 함께 비워,
    /// 큐는 선택돼 있는데 구간만 없는 어긋난 상태가 남지 않게 한다.
    /// 그래프·지도는 전체 보기로 되돌린다.
    private func clearRangeSelection() {
        rangeSelection = nil
        if selectedCueIDs.count == 2 {
            selectedCueIDs.removeAll()
        }
        zoomResetToken += 1
    }

    private func cueDistanceKm(_ cue: CourseCuePoint, trackPoints pts: [TrackPoint]) -> Double {
        if let idx = cueTrackIndex(cue, in: pts) {
            return pts[idx].cumKm
        }
        return cue.distanceMeters / 1000
    }
}
