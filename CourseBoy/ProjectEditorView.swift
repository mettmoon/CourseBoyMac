import SwiftUI
import Combine
import MapKit
import CourseBoyKit
import CourseBoyMapFile

// MARK: - CuePoint 타입 목록

/// TCX PointType 값(저장용)과 한글 표시 이름 쌍.
let cuePointTypes: [(value: String, label: String)] = [
    ("Generic",        "일반 지점"),
    ("Summit",         "정상"),
    ("Valley",         "저점"),
    ("Water",          "급수대"),
    ("Food",           "보급소"),
    ("Danger",         "위험 구간"),
    ("Left",           "좌회전"),
    ("Right",          "우회전"),
    ("Straight",       "직진"),
    ("First Aid",      "응급 의료"),
    ("4th Category",   "4등급 오르막"),
    ("3rd Category",   "3등급 오르막"),
    ("2nd Category",   "2등급 오르막"),
    ("1st Category",   "1등급 오르막"),
    ("Hors Category",  "HC급 오르막"),
    ("Sprint",         "스프린트 구간"),
]

func cuePointLabel(for value: String) -> String {
    cuePointTypes.first { $0.value == value }?.label ?? "알수없음(\(value))"
}

private func cuePointPickerTypes(for value: String) -> [(value: String, label: String)] {
    guard !cuePointTypes.contains(where: { $0.value == value }) else { return cuePointTypes }
    return cuePointTypes + [(value, cuePointLabel(for: value))]
}

struct CuePointGlyph {
    var symbol: String? = nil   // SF Symbol (nil이면 text 사용)
    var text: String? = nil     // glyphText
    var color: NSColor
}

func cuePointGlyph(for value: String) -> CuePointGlyph {
    switch value {
    case "Summit":          return .init(symbol: "mountain.2.fill",              color: .systemGreen)
    case "Valley":          return .init(symbol: "arrow.down.to.line",           color: .systemTeal)
    case "Water":           return .init(symbol: "drop.fill",                    color: .systemBlue)
    case "Food":            return .init(symbol: "fork.knife",                   color: .systemOrange)
    case "Danger":          return .init(symbol: "exclamationmark.triangle.fill", color: .systemRed)
    case "Left":            return .init(symbol: "arrow.turn.up.left",           color: .systemPurple)
    case "Right":           return .init(symbol: "arrow.turn.up.right",          color: .systemPurple)
    case "Straight":        return .init(symbol: "arrow.up",                     color: .systemGray)
    case "First Aid":       return .init(symbol: "cross.fill",                   color: .systemRed)
    case "1st Category":   return .init(text: "1",  color: .systemYellow)
    case "2nd Category":   return .init(text: "2",  color: .systemYellow)
    case "3rd Category":   return .init(text: "3",  color: .systemYellow)
    case "4th Category":   return .init(text: "4",  color: .systemYellow)
    case "Hors Category":   return .init(text: "HC", color: .systemRed)
    case "Sprint":          return .init(symbol: "bolt.fill",                    color: .systemYellow)
    default:                return .init(symbol: "mappin",                       color: .systemOrange)
    }
}

// MARK: - ProjectEditorView

/// 프로젝트 창의 화면. 보기와 편집이 한 화면이다.
/// 바꾼 내용은 곧바로 문서에 반영되고(`ProjectEditorDraft`), 문서의 실행 취소·저장을 그대로 쓴다.
struct ProjectEditorView: View {
    @ObservedObject var project: ProjectRecord
    /// 문서가 들고 있는 편집 상태.
    var draft: ProjectEditorDraft
    /// 지도에서 직접 조절하고 있는 이미지 레이어.
    @Binding var selectedImageLayerID: UUID?
    var onShare: () -> Void = {}
    var onShow3D: () -> Void = {}
    @Environment(\.undoManager) private var undoManager

    @State private var isCalculating = false
    /// 아래 고도 그래프 칸(툴바 포함)의 높이. 열 때마다 기본값으로 시작한다.
    @State private var elevationPaneHeight: CGFloat = Self.defaultElevationPaneHeight
    /// 분할 막대를 끌기 시작할 때의 고도 그래프 칸 높이.
    @State private var elevationDragStartHeight: CGFloat?
    @State private var hoverInfo: RouteHoverInfo?
    @State private var selectedCueIDs: Set<UUID> = []
    @State private var editingCueID: UUID?
    @State private var rangeSelection: ChartRangeSelection?
    /// 지도·고도 그래프를 클릭해 고정한 지점(코스 누적 거리, km).
    @State private var pinnedDistanceKm: Double?
    /// 다음 큐 선택 변경에서 구간 선택을 그대로 둘지. ESC로 큐만 풀 때 따로 끌어 만든 구간을 지킨다.
    @State private var keepsRangeOnNextCueChange = false
    @State private var isInspectorPresented = true
    /// 우측 인스펙터에서 보고 있는 탭. 마지막으로 고른 것(레이어·큐·구간·지점)을 따라 바뀐다.
    @State private var inspectorTab: CourseInspectorTab = .project
    /// 레이어 목록에서 고른 섹션·이미지. 편집 대상 섹션은 `draft.selectedSectionID`다.
    @State private var selectedLayerIDs: Set<UUID> = []
    /// 증가시키면 고도 그래프·지도가 전체 보기로 돌아간다.
    @State private var zoomResetToken = 0
    /// 지도의 전체 보기 버튼을 누를 때마다 올린다. 고도 그래프의 확대 상태는 건드리지 않고 지도만 맞춘다.
    @State private var mapFitToken = 0
    /// 지도·고도 그래프 클릭이 하는 일(선택·블레이드·줌·이동·경로)과 option·스페이스 키 상태.
    @State private var toolState = CourseEditToolState()
    @State private var keyMonitor = CourseEditKeyMonitor()

    // 카카오 검색
    @State private var searchQuery = ""
    @State private var searchResults: [KakaoLocalResult] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var mapViewRef: MKMapView?   // 맵 뷰 직접 참조 (검색 시 visible rect 조회용)

    @AppStorage(MapStyleStorageKey.editor) private var mapStyleRaw: String = MapStyleOption.standard.rawValue
    @AppStorage(OSRMProfileStorageKey.editor) private var routeProfileRaw: String = OSRMRouteProfile.defaultProfile.rawValue
    @AppStorage(RouteEngineStorageKey.editor) private var routeEngineRaw: String = RouteEngine.defaultEngine.rawValue
    @AppStorage(RouteEngineStorageKey.brouterProfile) private var brouterProfileRaw: String = BRouterProfile.defaultProfile.rawValue
    @AppStorage(RouteEngineStorageKey.offlineProfile) private var offlineProfileRaw: String = MapRouteProfile.defaultProfile.rawValue
    @AppStorage(RouteColorMode.showsSurfaceStorageKey) private var showsSurface = false
    @AppStorage(CuesheetDisplay.showsOnMapStorageKey) private var showsCuesheetOnMap = true
    @AppStorage(CuesheetDisplay.showsOnElevationStorageKey) private var showsCuesheetOnElevation = true
    /// 설정에서 고른 지도 파일로 구한 코스 전체의 노면. 노면 소스가 없으면 nil.
    @State private var surfaceStatus: CourseSurfaceStatus?
    /// 코스에서 뺀 섹션의 비포장 구간. 노면 표시를 켰을 때만 구한다.
    @State private var referenceSurfaces: [UUID: ReferenceSectionSurface] = [:]
    @State private var elevationFillStatus: ElevationFillStatus?
    /// 메뉴로 시킨 고도 새로고침의 상태. 채우기 상태보다 먼저 보여준다.
    @State private var elevationRefreshStatus: ElevationFillStatus?
    @State private var elevationRefreshTask: Task<Void, Never>?

    /// 큐 하나만 골랐을 때의 그 큐. 여러 개를 고르면 nil.
    private var selectedCueID: UUID? {
        selectedCueIDs.count == 1 ? selectedCueIDs.first : nil
    }

    private var mapStyle: Binding<MapStyleOption> {
        Binding(
            get: { MapStyleOption(rawValue: mapStyleRaw) ?? .standard },
            set: { mapStyleRaw = $0.rawValue }
        )
    }

    private var routeProfile: Binding<OSRMRouteProfile> {
        Binding(
            get: { OSRMRouteProfile(rawValue: routeProfileRaw) ?? .defaultProfile },
            set: { routeProfileRaw = $0.rawValue }
        )
    }

    /// 고를 수 있는 엔진. 오프라인 지도는 경로 탐색 정보가 있는 지도 파일을 넣었을 때만 나온다.
    private var availableEngines: [RouteEngine] {
        RouteEngine.allCases.filter { $0 != .offline || MapFileStore.shared.routeSource != nil }
    }

    private var routeEngine: Binding<RouteEngine> {
        Binding(
            get: {
                let engine = RouteEngine(rawValue: routeEngineRaw) ?? .defaultEngine
                // 지도 파일을 뺀 뒤에는 기본 엔진으로 돌아간다.
                return availableEngines.contains(engine) ? engine : .defaultEngine
            },
            set: { routeEngineRaw = $0.rawValue }
        )
    }

    private var offlineProfile: Binding<MapRouteProfile> {
        Binding(
            get: { MapRouteProfile(rawValue: offlineProfileRaw) ?? .defaultProfile },
            set: { offlineProfileRaw = $0.rawValue }
        )
    }

    private var brouterProfile: Binding<BRouterProfile> {
        Binding(
            get: { BRouterProfile(rawValue: brouterProfileRaw) ?? .defaultProfile },
            set: { brouterProfileRaw = $0.rawValue }
        )
    }

    /// 지금 고른 엔진과 그 엔진의 프로필.
    private var routingChoice: RouteRoutingChoice {
        switch routeEngine.wrappedValue {
        case .osrm: return .osrm(routeProfile.wrappedValue)
        case .brouter: return .brouter(brouterProfile.wrappedValue)
        case .offline: return .offline(offlineProfile.wrappedValue)
        }
    }

    /// 코스 누적 거리의 기준이 달라지는 변경(섹션 순서·길이·코스 포함 여부)을 알아채는 키.
    private struct SectionLayoutKey: Equatable {
        var ids: [UUID]
        var distancesKm: [Double]
        var inCourse: [Bool]
    }

    private var sectionLayoutKey: SectionLayoutKey {
        SectionLayoutKey(
            ids: draft.sections.map(\.id),
            distancesKm: draft.sectionDistancesKm,
            inCourse: draft.sections.map(\.isCourse)
        )
    }

    var body: some View {
        // 좌(사이드바)·우(인스펙터)를 같은 단계에 두어 둘 다 창 전체 높이 패널로 접히게 한다.
        // 창 툴바는 실행 취소·공유·3D만 맡고, 가운데 컬럼에는 지도·편집 도구 막대·고도표를 둔다.
        NavigationSplitView {
            ProjectEditorCuesheetSidebar(
                draft: draft,
                selectedImageLayerID: $selectedImageLayerID,
                hasSurface: canShowSurface,
                selectedCueIDs: $selectedCueIDs,
                selectedLayerIDs: $selectedLayerIDs,
                onLayerAction: { inspectorTab = .layer },
                onEditCue: { editingCueID = $0 },
                onSelectSectionRange: { selectSectionRange($0) },
                onRefreshSectionElevation: { sectionID, source in
                    refreshElevations(from: source, sectionID: sectionID)
                },
                canRefreshElevation: elevationRefreshStatus != .loading && elevationRefreshStatus != .failed,
                routingChoice: routingChoice,
                isCalculating: $isCalculating
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            // 실행 취소·공유·3D 버튼은 가운데 컬럼의 툴바 구역에 둔다.
            // 그래야 좌우 패널을 접고 펴도 자리가 패널을 따라 옮겨 다니지 않는다.
            detailPane
                .toolbar { editorToolbar }
        }
        .inspector(isPresented: $isInspectorPresented) {
            inspectorPane
                .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
                .toolbar {
                    // 인스펙터 접기 버튼은 인스펙터 쪽 툴바 끝에 둔다(사이드바 접기 버튼과 대칭).
                    Spacer()
                    InspectorToggleButton(isPresented: $isInspectorPresented)
                }
        }
        .onChange(of: toolState.tool) { _, tool in
            // 경로 설정은 인스펙터에만 있으므로 경로 도구를 고르면 접힌 인스펙터를 편다.
            if tool == .route { isInspectorPresented = true }
        }
        .onChange(of: selectedCueIDs) { _, ids in
            if keepsRangeOnNextCueChange {
                keepsRangeOnNextCueChange = false
            } else {
                syncRangeSelectionFromCueSelection(ids)
            }
            // 두 개를 고르면 구간이 되어 선택 구간 탭으로 간다(아래 rangeSelection 변경).
            if !ids.isEmpty, ids.count != 2 { inspectorTab = .cue }
        }
        .onChange(of: rangeSelection) { _, range in
            if range != nil { inspectorTab = .range }
        }
        .onChange(of: pinnedDistanceKm) { _, km in
            if km != nil { inspectorTab = .point }
        }
        .onChange(of: draft.allCourseCuePoints.map(\.id)) { _, ids in
            // 지워졌거나 코스에서 뺀 섹션으로 들어간 큐는 선택에서 뺀다.
            let validIDs = Set(ids)
            let validSelection = selectedCueIDs.intersection(validIDs)
            if selectedCueIDs != validSelection {
                selectedCueIDs = validSelection
            }
            if let editing = editingCueID, draft.cueLocation(id: editing) == nil {
                editingCueID = nil
            }
        }
        .onChange(of: sectionLayoutKey) {
            // 코스 누적 거리가 달라지므로 거리 기반 선택을 비운다.
            rangeSelection = nil
            pinnedDistanceKm = nil
        }
        .onAppear {
            draft.undoManager = undoManager
            keyMonitor.start(state: toolState, window: { [mapViewRef] in mapViewRef?.window },
                             onEscape: { clearNextSelection() })
        }
        .onChange(of: undoManager) { _, manager in
            draft.undoManager = manager
        }
        .onChange(of: mapViewRef) {
            keyMonitor.start(state: toolState, window: { [mapViewRef] in mapViewRef?.window },
                             onEscape: { clearNextSelection() })
        }
        .onDisappear {
            keyMonitor.stop()
            elevationRefreshTask?.cancel()
        }
        .task(id: CourseSurfaceTaskKey(trackPoints: draft.allCourseTrackPoints)) {
            await loadSurface()
        }
        .task(id: referenceSurfaceTaskKey) {
            await loadReferenceSurfaces()
        }
        .task(id: draft.elevationFillKey) {
            await fillMissingElevations()
        }
        .focusedSceneValue(\.courseEditToolState, toolState)
        .focusedSceneValue(\.courseFileCommandHandler, CourseFileCommandHandler(
            exportTCX: { saveDraftTCX() },
            exportGPX: { saveDraftGPX() },
            canExport: !draft.allCourseTrackPoints.isEmpty && draft.hasValidTitle
        ))
        .focusedSceneValue(\.courseSectionCommandHandler, CourseSectionCommandHandler(
            setAllColors: { draft.setAllSectionColors(hex: $0) },
            initialColorHex: draft.sections.first?.colorHex,
            canSetColors: !draft.sections.isEmpty
        ))
        .focusedSceneValue(\.courseElevationCommandHandler, CourseElevationCommandHandler(
            refresh: { refreshElevations(from: $0) },
            canRefresh: elevationRefreshStatus != .loading && elevationRefreshStatus != .failed
                && draft.sections.contains { $0.legs.contains { !$0.trackPoints.isEmpty } }
        ))
        .sheet(isPresented: Binding(
            get: { editingCueID != nil },
            set: { if !$0 { editingCueID = nil } }
        )) {
            if let cueID = editingCueID, let location = draft.cueLocation(id: cueID) {
                // 큐의 거리는 그 큐가 속한 섹션 시작 기준이라, 그 섹션의 트랙으로 고친다.
                CuePointEditSheet(
                    cue: draft.sections[location.sectionIndex].cuePoints[location.cueIndex],
                    trackPoints: draft.sections[location.sectionIndex].trackPoints,
                    measuresFromSectionStart: draft.sections.filter(\.isCourse).count > 1,
                    onSave: { updated in
                        draft.updateCuePoint(updated)
                        selectedCueIDs = [updated.id]
                        rangeSelection = nil
                        editingCueID = nil
                    },
                    onCancel: {
                        editingCueID = nil
                    }
                )
            } else {
                ContentUnavailableView("큐시트 항목을 찾을 수 없음", systemImage: "mappin")
                    .frame(width: 360, height: 220)
            }
        }
    }

    // MARK: - 선택 (큐·구간·지점)

    /// ESC를 누를 때마다 선택을 하나씩 푼다. 푼 것이 있으면 true.
    /// 순서: (이미지 조절 끝내기) → 선택 위치 → 큐시트 → 선택 구간 → 레이어 → 장소 검색 결과.
    /// 인스펙터는 남은 선택 가운데 다음에 풀릴 것의 탭으로 옮긴다.
    private func clearNextSelection() -> Bool {
        // 이미지 조절은 선택이 아니라 모드라서 가장 먼저 끝낸다.
        if selectedImageLayerID != nil {
            selectedImageLayerID = nil
            return true
        }
        let hasRange = rangeSelection != nil
        if pinnedDistanceKm != nil {
            pinnedDistanceKm = nil
            showNextSelectionTab(cueIDs: selectedCueIDs, hasRange: hasRange)
            return true
        }
        if !selectedCueIDs.isEmpty {
            if selectedCueIDs.count == 2 {
                // 큐 두 개가 만든 구간은 큐와 한 몸이라 함께 푼다.
                clearRangeSelection()
                showNextSelectionTab(cueIDs: [], hasRange: false)
            } else {
                // 따로 끌어 만든 구간은 다음 ESC에서 풀도록 남긴다.
                keepsRangeOnNextCueChange = hasRange
                selectedCueIDs.removeAll()
                showNextSelectionTab(cueIDs: [], hasRange: hasRange)
            }
            return true
        }
        if hasRange {
            clearRangeSelection()
            showNextSelectionTab(cueIDs: [], hasRange: false)
            return true
        }
        if hasLayerSelection {
            selectedLayerIDs = []
            draft.isSectionSelectionCleared = true
            return true
        }
        // 선택이 모두 풀렸으면 지도에 남은 장소 검색 결과를 지운다(검색 칸의 지우기 버튼과 같다).
        if !searchResults.isEmpty {
            searchQuery = ""
            searchResults = []
            searchError = nil
            return true
        }
        return false
    }

    /// 레이어 목록이나 지도에 선택 표시가 남아 있는지.
    private var hasLayerSelection: Bool {
        !selectedLayerIDs.isEmpty || !draft.isSectionSelectionCleared
    }

    private func showNextSelectionTab(cueIDs: Set<UUID>, hasRange: Bool) {
        if !cueIDs.isEmpty, !(cueIDs.count == 2 && hasRange) {
            inspectorTab = .cue
        } else if hasRange {
            inspectorTab = .range
        } else if hasLayerSelection {
            inspectorTab = .layer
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

    /// 큐 두 개를 고르면 그 사이를 구간으로 선택한다.
    private func syncRangeSelectionFromCueSelection(_ ids: Set<UUID>) {
        guard ids.count == 2 else {
            if rangeSelection?.isDragging != true {
                rangeSelection = nil
            }
            return
        }
        let selected = draft.allCourseCuePoints.filter { ids.contains($0.id) }
        guard selected.count == 2 else {
            rangeSelection = nil
            return
        }
        let startKm = selected[0].distanceMeters / 1000
        let endKm = selected[1].distanceMeters / 1000
        guard abs(endKm - startKm) > 0 else {
            rangeSelection = nil
            return
        }
        rangeSelection = ChartRangeSelection(startKm: startKm, endKm: endKm, isDragging: false)
    }

    /// 섹션의 코스 거리 범위를 구간으로 선택한다.
    /// 큐 선택을 비우면 `onChange`가 구간도 지우므로, 그 뒤에 구간을 설정한다.
    private func selectSectionRange(_ range: ClosedRange<Double>) {
        guard range.upperBound > range.lowerBound else { return }
        let selection = ChartRangeSelection(
            startKm: range.lowerBound, endKm: range.upperBound, isDragging: false
        )
        pinnedDistanceKm = nil
        // 같은 구간을 다시 골라 값이 그대로여도 선택 구간 탭으로 간다.
        inspectorTab = .range
        if selectedCueIDs.isEmpty {
            rangeSelection = selection
        } else {
            selectedCueIDs.removeAll()
            DispatchQueue.main.async { rangeSelection = selection }
        }
    }

    /// 누른 지점이 속한 섹션을 고른다.
    /// 지도 경로·고도 그래프에서 누른 지점의 섹션을 고른다.
    /// 이미 선택되어 있던 섹션을 눌렀을 때만 true를 돌려준다. 그때만 누른 지점을 고정한다.
    @discardableResult
    private func selectSection(atCourseDistanceKm km: Double) -> Bool {
        guard let index = draft.sectionIndex(containingCourseDistanceKm: km) else { return false }
        let id = draft.sections[index].id
        let wasSelected = draft.highlightedSectionID == id
        draft.selectSection(id)
        // 새로 고른 레이어라면 인스펙터도 레이어 탭으로 옮긴다(목록에서 고를 때와 같게).
        if !wasSelected { inspectorTab = .layer }
        return wasSelected
    }

    private func sectionIndex(containing range: ChartRangeSelection) -> Int? {
        guard range.lengthKm > 0 else { return nil }
        let epsilon = min(0.000_001, range.lengthKm / 2)
        let startIndex = draft.sectionIndex(
            containingCourseDistanceKm: range.lowerKm + epsilon
        )
        let endIndex = draft.sectionIndex(
            containingCourseDistanceKm: range.upperKm - epsilon
        )
        return startIndex == endIndex ? startIndex : nil
    }

    /// 지도에서 끌어 바꾼(또는 지도가 처음 자리를 잡아 준) 이미지 레이어를 반영하고 실행 취소에 올린다.
    private func commitImageLayerFromMap(_ layer: CourseImageLayer) {
        var layers = draft.imageLayers
        guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        let actionName = layers[index].isPlaced ? "이미지 조절" : "이미지 배치"
        layers[index] = layer
        draft.setImageLayers(layers, actionName: actionName)
    }

    // MARK: - 우측 인스펙터

    /// 경로 도구를 고른 동안에는 인스펙터에 경로 엔진·프로필 설정만 보인다.
    @ViewBuilder
    private var inspectorPane: some View {
        if toolState.tool == .route {
            ScrollView { routeToolSection }
        } else {
            selectionInspectorPane
        }
    }

    /// 경로 도구 설정: 경로 계산 엔진과 그 엔진의 프로필.
    private var routeToolSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("경로", systemImage: CourseEditTool.route.symbol)
                .font(.headline)
            LabeledContent("엔진") {
                RouteEnginePicker(selection: routeEngine, engines: availableEngines)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("프로필")
                switch routeEngine.wrappedValue {
                case .osrm: OSRMProfilePicker(selection: routeProfile)
                case .brouter: BRouterProfilePicker(selection: brouterProfile)
                case .offline: OfflineProfilePicker(selection: offlineProfile)
                }
            }
            Text(routeEngine.wrappedValue.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    /// 탭(프로젝트·레이어·큐시트·선택 구간·선택 위치)과 고른 탭의 내용.
    private var selectionInspectorPane: some View {
        VStack(spacing: 0) {
            Picker("정보", selection: $inspectorTab) {
                ForEach(CourseInspectorTab.allCases) { tab in
                    Image(systemName: tab.systemImage)
                        .accessibilityLabel(tab.title)
                        .help(tab.title)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if inspectorTab == .range {
                rangeInspectorPane
            } else if inspectorTab == .point {
                pointInspectorPane
            } else {
                ProjectEditorInspectorView(
                    tab: inspectorTab,
                    project: project,
                    draft: draft,
                    selectedCueIDs: selectedCueIDs,
                    selectedLayerIDs: selectedLayerIDs,
                    surfaceStatus: surfaceStatus,
                    onEditCue: { editingCueID = $0 },
                    onClearCues: { selectedCueIDs.removeAll() },
                    onClearLayers: {
                        selectedLayerIDs = []
                        draft.isSectionSelectionCleared = true
                    }
                )
            }
        }
    }

    /// 선택 위치 탭: 선택한 레이어의 경로나 고도 그래프를 눌러 고정한 지점.
    @ViewBuilder
    private var pointInspectorPane: some View {
        if let km = pinnedDistanceKm {
            PinnedPointInspectorView(
                trackPoints: draft.allCourseTrackPoints,
                distanceKm: km,
                onClear: { pinnedDistanceKm = nil }
            )
        } else {
            CourseInspectorEmptyView(
                title: "선택된 위치가 없습니다",
                systemImage: "mappin.circle",
                hint: "선택한 레이어의 지도 경로나 고도 그래프를 눌러\n지점을 고르세요."
            )
        }
    }

    /// 선택 구간 탭: 끌어 고른 구간.
    @ViewBuilder
    private var rangeInspectorPane: some View {
        if rangeSelection != nil {
            VStack(spacing: 0) {
                SelectionInspectorStack(
                    trackPoints: draft.allCourseTrackPoints,
                    rangeSelection: rangeSelection,
                    pinnedDistanceKm: nil,
                    onClearRange: { clearRangeSelection() }
                )
                if let range = rangeSelection {
                    Divider()
                    Button {
                        addSegmentFromRange(range)
                    } label: {
                        Label("구간 추가", systemImage: "flag.checkered")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(
                        range.lengthKm <= 0 || range.isDragging
                            || sectionIndex(containing: range) == nil
                    )
                    .help("구간의 시작과 끝에 큐시트 항목을 넣습니다. 한 섹션 안의 구간만 넣을 수 있습니다.")
                    .padding(12)
                }
            }
        } else {
            CourseInspectorEmptyView(
                title: "선택된 구간이 없습니다",
                systemImage: "arrow.left.and.right",
                hint: "고도 그래프를 끌어 구간을 고르세요."
            )
        }
    }

    // MARK: - 가운데 컨텐츠 (지도 + 고도그래프)

    private static let defaultElevationPaneHeight: CGFloat = 200
    private static let minimumElevationPaneHeight: CGFloat = 120
    private static let minimumMapPaneHeight: CGFloat = 200

    /// 창 높이 안에서 지도와 고도 그래프 칸의 최소 높이를 지키도록 그래프 칸 높이를 맞춘다.
    /// 둘 다 들어가지 않으면 지도 쪽을 먼저 지킨다.
    private func clampedElevationPaneHeight(_ height: CGFloat, totalHeight: CGFloat) -> CGFloat {
        let maxHeight = max(Self.minimumElevationPaneHeight, totalHeight - Self.minimumMapPaneHeight)
        return min(max(height, Self.minimumElevationPaneHeight), maxHeight)
    }

    @ViewBuilder
    private var detailPane: some View {
        GeometryReader { geo in
            // VSplitView는 처음 높이를 정할 수 없어, 끌기 막대를 직접 둔다.
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack(alignment: .topTrailing) {
                        CourseEditMapView(
                            draft: draft,
                            isCalculating: $isCalculating,
                            searchResults: $searchResults,
                            mapViewRef: $mapViewRef,
                            selectedCueID: selectedCueID,
                            rangeSelection: rangeSelection,
                            pinnedDistanceKm: pinnedDistanceKm,
                            zoomResetToken: zoomResetToken &+ mapFitToken,
                            hoverInfo: $hoverInfo,
                            mapStyle: mapStyle.wrappedValue,
                            tileSource: MapFileStore.shared.displayTileSource,
                            sectionOpacities: Dictionary(
                                draft.sections.filter { $0.opacity != 1 }.map { ($0.id, $0.opacity) },
                                uniquingKeysWith: { first, _ in first }
                            ),
                            unpavedRuns: showsSurface ? surfaceStatus?.analysis?.unpavedRuns : nil,
                            referenceUnpavedRuns: visibleReferenceUnpavedRuns,
                            showsCues: showsCuesheetOnMap,
                            imageLayers: draft.imageLayers,
                            selectedImageLayerID: selectedImageLayerID,
                            onImageLayerChange: { commitImageLayerFromMap($0) },
                            routingProfile: routingChoice,
                            toolState: toolState,
                            editTool: toolState.tool,
                            toolCursor: toolState.mapCursor(routeBlocked: draft.isSelectedSectionEditLocked),
                            onSelectCue: { selectedCueIDs = [$0] },
                            onDeselectFocus: {
                                selectedCueIDs.removeAll()
                                rangeSelection = nil
                                pinnedDistanceKm = nil
                                // 레이어 선택도 풀어 목록과 지도의 선택 표시를 끈다.
                                selectedLayerIDs = []
                                draft.isSectionSelectionCleared = true
                            },
                            onSearchInVisibleRect: { rect in
                                performSearch(in: rect)
                            },
                            onSelectRoute: { courseKm in
                                // 선택하지 않은 섹션의 경로를 누르면 그 섹션만 고른다.
                                // 이미 선택한 섹션의 경로를 눌렀을 때만 그 지점을 고정한다.
                                if selectSection(atCourseDistanceKm: courseKm) {
                                    pinnedDistanceKm = courseKm
                                }
                            },
                            onBladeSplit: { courseKm in
                                splitSectionFromElevation(distanceKm: courseKm)
                            }
                        )
                        // 지도 도구(장소 검색·전체 보기·큐시트 표시·지도 종류)는 지도 우상단에 모아 둔다.
                        HStack(spacing: 6) {
                            placeSearchField
                            MapFitButton { mapFitToken += 1 }
                            CuesheetVisibilityButton(target: .map)
                            MapStylePicker(selection: mapStyle)
                        }
                        .padding(8)
                    }
                    .openStreetMapAttribution(shown: mapStyle.wrappedValue == .openStreetMap)
                    .overlay(alignment: .top) {
                        if let id = selectedImageLayerID,
                           let layer = draft.imageLayers.first(where: { $0.id == id }) {
                            CourseImageAdjustBanner(layer: layer) { selectedImageLayerID = nil }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if isCalculating {
                            Label("경로 계산 중…", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption)
                                .padding(6)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
                                .padding(8)
                        }
                    }
                    Divider()
                    CourseEditToolBar(state: toolState)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                elevationSplitHandle(totalHeight: geo.size.height)
                elevationPane
                    .frame(maxWidth: .infinity)
                    .frame(height: clampedElevationPaneHeight(elevationPaneHeight, totalHeight: geo.size.height))
                    .overlay(alignment: .top) {
                        if let status = elevationRefreshStatus ?? elevationFillStatus {
                            Label(status.message, systemImage: status.symbol)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(6)
                        }
                    }
            }
        }
    }

    /// 지도와 고도 그래프 사이의 분할 막대. 위아래로 끌어 그래프 칸 높이를 바꾼다.
    private func elevationSplitHandle(totalHeight: CGFloat) -> some View {
        Divider()
            .overlay {
                // 1pt 선만으로는 잡기 어려워 위아래로 넓은 투명 영역을 둔다.
                Color.clear
                    .frame(height: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.rowResize)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                let start = elevationDragStartHeight
                                    ?? clampedElevationPaneHeight(elevationPaneHeight, totalHeight: totalHeight)
                                elevationDragStartHeight = start
                                elevationPaneHeight = clampedElevationPaneHeight(
                                    start - value.translation.height, totalHeight: totalHeight)
                            }
                            .onEnded { _ in elevationDragStartHeight = nil }
                    )
            }
            .zIndex(1)
    }

    // MARK: - 고도 그래프

    @ViewBuilder
    private var elevationPane: some View {
        let pts = draft.allCourseTrackPoints
        if pts.isEmpty {
            ContentUnavailableView {
                Label("고도 데이터 없음", systemImage: "chart.xyaxis.line")
            } description: {
                // 경로는 있지만 모두 코스에서 뺀 경우는 따로 알려 준다.
                Text(draft.sections.contains { !$0.isCourse && !$0.trackPoints.isEmpty }
                     ? "코스에 넣은 섹션이 없습니다."
                     : "경로를 추가하면 고도 그래프가 표시됩니다.")
            }
            // 높이는 분할 막대가 정한 칸을 그대로 쓴다.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ElevationChartView(
                trackPoints: pts,
                markers: elevationMarkers(),
                focusedDistanceKm: focusedDistanceKm(),
                hoverInfo: $hoverInfo,
                rangeSelection: $rangeSelection,
                pinnedDistanceKm: $pinnedDistanceKm,
                onClearRangeSelection: { clearRangeSelection() },
                zoomsToRangeSelection: true,
                zoomResetToken: zoomResetToken,
                onAddCueAtHover: { km in
                    addCueFromElevation(distanceKm: km, trackPoints: pts)
                },
                onSplitSectionAtHover: { km in
                    splitSectionFromElevation(distanceKm: km)
                },
                onSearchAtHover: { _ in
                    triggerSearch()
                },
                onBackgroundClick: { selectedCueIDs.removeAll() },
                unpavedRangesKm: surfaceStatus?.analysis?.unpavedRuns.map { $0.startKm...$0.endKm } ?? [],
                unknownSurfaceRangesKm: surfaceStatus?.analysis?.runs
                    .filter { $0.surface == .unknown }
                    .map { $0.startKm...$0.endKm } ?? [],
                sectionBands: elevationSectionBands(),
                onTapDistance: { km in
                    // 누른 지점의 섹션을 고른다. 이미 선택한 섹션을 눌렀을 때만 그래프가 지점을 고정한다.
                    selectSection(atCourseDistanceKm: km)
                },
                toolState: toolState,
                showsCuesheetToggle: true,
                fillsAvailableHeight: true
            )
        }
    }

    /// 새로 그린 구간(찾은 경로·직선 구간)처럼 고도가 없는 leg에 DEM 고도를 채운다.
    /// 파일을 열 때부터 고도가 없던 leg는 채우지 않는다.
    /// 조회 한도에 걸리면 간격을 늘려 가며 다시 시도한다.
    private func fillMissingElevations() async {
        let legs = draft.legsMissingElevation
        guard !legs.isEmpty else {
            elevationFillStatus = nil
            return
        }
        // 점을 끌어 옮기는 동안 연달아 바뀌므로 잠깐 기다렸다가 조회한다.
        var retryDelays: [Duration] = [.milliseconds(300), .seconds(15), .seconds(30), .seconds(60)]
        while !retryDelays.isEmpty {
            try? await Task.sleep(for: retryDelays.removeFirst())
            guard !Task.isCancelled else { return }
            if elevationFillStatus != .failed { elevationFillStatus = .loading }
            let results = await ElevationService.shared.fillMissingElevations(legs.map(\.trackPoints))
            guard !Task.isCancelled else { return }
            var filled: [UUID: [TrackPointCodable]] = [:]
            for (leg, points) in zip(legs, results) {
                if let points { filled[leg.id] = points }
            }
            if filled.count == legs.count {
                elevationFillStatus = nil
                draft.applyFilledElevations(filled)
                markDocumentChanged()
                return
            }
            elevationFillStatus = .failed
            // 일부라도 채우면 빠진 leg 목록이 바뀌어 이 task가 새로 시작된다.
            draft.applyFilledElevations(filled)
            if !filled.isEmpty { markDocumentChanged() }
        }
        elevationFillStatus = .gaveUp
    }

    /// 채운 고도는 실행 취소에 올리지 않으므로, 저장할 것이 생겼다고 문서에 따로 알린다.
    private func markDocumentChanged() {
        guard let window = mapViewRef?.window,
              let document = NSDocumentController.shared.document(for: window) else { return }
        document.updateChangeCount(.changeDone)
    }

    /// 고도를 `source`에서 다시 받아 덮어쓴다.
    /// `sectionID`를 주면 그 섹션만, 없으면 모든 섹션(코스에서 뺐거나 가린 섹션 포함)을 새로 받는다.
    private func refreshElevations(from source: ElevationSource, sectionID: UUID? = nil) {
        elevationRefreshTask?.cancel()
        elevationRefreshTask = Task { await runElevationRefresh(from: source, sectionID: sectionID) }
    }

    /// 모든 leg를 다 받았을 때만 한꺼번에 적용해 실행 취소 한 번으로 되돌릴 수 있게 한다.
    /// 조회 한도에 걸리면 간격을 늘려 가며 다시 시도한다. 그때까지 받은 표본은 캐시에 남아 이어서 받는다.
    private func runElevationRefresh(from source: ElevationSource, sectionID: UUID?) async {
        let legs = draft.sections
            .filter { sectionID == nil || $0.id == sectionID }
            .flatMap(\.legs)
            .filter { !$0.trackPoints.isEmpty }
        guard !legs.isEmpty else { return }
        var retryDelays: [Duration] = source.retriesAfterFailure
            ? [.zero, .seconds(15), .seconds(30), .seconds(60)]
            : [.zero]
        elevationRefreshStatus = .loading
        while !retryDelays.isEmpty {
            try? await Task.sleep(for: retryDelays.removeFirst())
            guard !Task.isCancelled else { return }
            let results = await ElevationService.shared.refreshElevations(legs.map(\.trackPoints), from: source)
            guard !Task.isCancelled else { return }
            let refreshed = results.compactMap { $0 }
            if refreshed.count == legs.count {
                // 그사이 형상을 고친 leg는 건너뛴다.
                draft.applyRefreshedElevations(
                    Dictionary(zip(legs.map(\.id), refreshed), uniquingKeysWith: { first, _ in first }),
                    actionName: sectionID == nil ? "고도 새로고침" : "섹션 고도 새로고침"
                )
                elevationRefreshStatus = nil
                return
            }
            if !retryDelays.isEmpty { elevationRefreshStatus = .failed }
        }
        elevationRefreshStatus = .gaveUp
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled else { return }
        elevationRefreshStatus = nil
    }

    /// 노면 소스가 있으면 코스 전체의 노면을 구한다. 편집하는 동안 잦게 바뀌므로 잠깐 기다렸다가 계산한다.
    private func loadSurface() async {
        let store = MapFileStore.shared
        let points = draft.allCourseTrackPoints
        guard store.surfaceSource != nil, points.count >= 2 else {
            surfaceStatus = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        if surfaceStatus?.analysis == nil {
            surfaceStatus = .loading
        }
        let status = await store.surfaceStatus(for: points)
        guard !Task.isCancelled else { return }
        surfaceStatus = status
    }

    /// 노면 표시를 켤 수 있는지. 코스에 넣은 섹션이 없어도 코스에서 뺀 섹션에 그을 수 있다.
    private var canShowSurface: Bool {
        if surfaceStatus?.analysis != nil { return true }
        return surfaceStatus != .unavailable
            && MapFileStore.shared.surfaceSource != nil
            && !draft.referenceTrackPoints.isEmpty
    }

    private var referenceSurfaceTaskKey: ReferenceSurfaceTaskKey {
        ReferenceSurfaceTaskKey(
            isEnabled: showsSurface,
            sections: showsSurface ? draft.referenceTrackPoints.mapValues { CourseSurfaceTaskKey(trackPoints: $0) } : [:]
        )
    }

    /// 지금 경로와 맞는 결과만 지도에 넘긴다. 고친 섹션은 다시 구할 때까지 비포장 표시를 뺀다.
    private var visibleReferenceUnpavedRuns: [UUID: [CourseSurfaceAnalysis.Run]]? {
        guard showsSurface else { return nil }
        let keys = referenceSurfaceTaskKey.sections
        let valid = referenceSurfaces.filter { keys[$0.key] == $0.value.key }
        return valid.isEmpty ? nil : valid.mapValues(\.unpavedRuns)
    }

    /// 코스에서 뺀 섹션의 노면을 하나씩 구한다. 코스의 노면 비율에는 넣지 않는다.
    private func loadReferenceSurfaces() async {
        guard showsSurface else { return }
        let store = MapFileStore.shared
        let tracks = draft.referenceTrackPoints
        let keys = referenceSurfaceTaskKey.sections
        guard store.surfaceSource != nil else {
            referenceSurfaces = [:]
            return
        }
        referenceSurfaces = referenceSurfaces.filter { tracks[$0.key] != nil }
        let pending = draft.sections.map(\.id).filter { id in
            keys[id] != nil && referenceSurfaces[id]?.key != keys[id]
        }
        guard !pending.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(400))
        for id in pending {
            guard !Task.isCancelled, let points = tracks[id], let key = keys[id] else { return }
            let status = await store.surfaceStatus(for: points)
            guard !Task.isCancelled else { return }
            if let analysis = status?.analysis {
                referenceSurfaces[id] = ReferenceSectionSurface(key: key, unpavedRuns: analysis.unpavedRuns)
            }
        }
    }

    /// 고도 그래프에 섹션 색을 칠할 구간. 코스에서 뺀 섹션은 코스 거리에 들지 않으므로 뺀다.
    private func elevationSectionBands() -> [ElevationSectionBand] {
        draft.sections.indices.compactMap { index in
            let section = draft.sections[index]
            guard section.isCourse else { return nil }
            let start = draft.courseStartKm(forSectionAt: index)
            return ElevationSectionBand(
                rangeKm: start ... (start + draft.sectionDistancesKm[index]),
                color: Color(nsColor: SectionPalette.nsColor(section.colorHex))
            )
        }
    }

    private func focusedDistanceKm() -> Double? {
        guard let id = selectedCueID,
              let cue = draft.allCourseCuePoints.first(where: { $0.id == id }) else { return nil }
        return cue.distanceMeters / 1000
    }

    private func addCueFromElevation(distanceKm: Double, trackPoints pts: [TrackPoint]) {
        guard !pts.isEmpty else { return }
        var bestIdx = 0
        var bestDist = Double.infinity
        for (i, tp) in pts.enumerated() {
            let d = abs(tp.cumKm - distanceKm)
            if d < bestDist { bestDist = d; bestIdx = i }
        }
        let snap = pts[bestIdx]
        guard let sectionIndex = draft.sectionIndex(containingCourseDistanceKm: snap.cumKm) else {
            NSSound.beep()
            return
        }
        let sectionStartKm = draft.courseStartKm(forSectionAt: sectionIndex)

        let alert = NSAlert()
        alert.messageText = "큐시트 추가"
        alert.addButton(withTitle: "추가")
        alert.addButton(withTitle: "취소")

        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 260, height: 60))
        stack.orientation = .vertical; stack.spacing = 8
        let nameField = NSTextField(frame: .zero)
        nameField.placeholderString = "이름"
        let typePopup = NSPopUpButton()
        for t in cuePointTypes { typePopup.addItem(withTitle: t.label) }
        typePopup.selectItem(withTitle: cuePointLabel(for: "Generic"))
        stack.addArrangedSubview(nameField)
        stack.addArrangedSubview(typePopup)
        alert.accessoryView = stack

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let selectedLabel = typePopup.titleOfSelectedItem ?? ""
        let selectedValue = cuePointTypes.first { $0.label == selectedLabel }?.value ?? "Generic"
        let cue = CourseCuePoint(
            lat: snap.lat, lon: snap.lon,
            name: nameField.stringValue,
            pointType: selectedValue,
            notes: "",
            distanceMeters: (snap.cumKm - sectionStartKm) * 1000
        )
        draft.selectSection(draft.sections[sectionIndex].id)
        draft.appendCuePoint(cue)
    }

    private func splitSectionFromElevation(distanceKm: Double) {
        guard let sectionIndex = draft.sectionIndex(containingCourseDistanceKm: distanceKm) else {
            NSSound.beep()
            return
        }
        let sectionStartKm = draft.courseStartKm(forSectionAt: sectionIndex)
        draft.selectSection(draft.sections[sectionIndex].id)
        guard draft.splitSelectedSection(atDistanceKm: distanceKm - sectionStartKm) else {
            NSSound.beep()
            return
        }
    }

    private func saveDraftTCX() {
        let title = draft.normalizedTitle
        guard !title.isEmpty else {
            NSSound.beep()
            return
        }

        Exporter.saveTCX(title: title, hasSurface: hasExportSurface) { options in
            return try? CourseTCXFileCoder.makeTCXData(
                title: options.title,
                tracks: exportTracks(options.simplification),
                trackNames: draft.allCourseSectionNames,
                cuePoints: applyExportOptions(options, to: draft.allCourseCuePoints)
            )
        }
    }

    private func saveDraftGPX() {
        let title = draft.normalizedTitle
        guard !title.isEmpty else {
            NSSound.beep()
            return
        }

        Exporter.saveGPX(title: title, hasSurface: hasExportSurface) { options in
            try? CourseGPXFileCoder.makeGPXData(
                title: options.title,
                tracks: exportTracks(options.simplification),
                cuePoints: draft.allCourseCuePoints
            )
        }
    }

    /// 비포장 구간(코스 누적거리). 노면 정보가 없거나 아직 구하는 중이면 비어 있다.
    private var exportUnpavedRangesKm: [ClosedRange<Double>] {
        surfaceStatus?.analysis?.unpavedRuns.map { $0.startKm...$0.endKm } ?? []
    }

    /// 노면 정보가 있으면 저장 패널에서 비포장 구간의 밀도를 따로 고를 수 있다.
    private var hasExportSurface: Bool { surfaceStatus?.analysis != nil }

    /// 저장 패널에서 고른 밀도로 덜어낸 섹션별 트랙. 편집 중인 프로젝트는 바뀌지 않는다.
    private func exportTracks(_ simplification: CourseExportSimplification) -> [[TrackPoint]] {
        CourseTrackSimplifier.simplify(
            tracks: draft.allCourseSectionTrackPoints,
            cuePoints: draft.allCourseCuePoints,
            unpavedRangesKm: exportUnpavedRangesKm,
            options: simplification
        )
    }

    private func applyExportOptions(_ options: CourseExportOptions, to cuePoints: [CourseCuePoint]) -> [CourseCuePoint] {
        guard options.usesNameAsNotes else { return cuePoints }
        return cuePoints.map { cue in
            var copy = cue
            copy.notes = cue.name
            return copy
        }
    }

    private func elevationMarkers() -> [ElevationMarker] {
        guard showsCuesheetOnElevation else { return [] }
        return draft.allCourseCuePoints.compactMap { cue in
            guard cue.lat != 0 || cue.lon != 0 else { return nil }
            return ElevationMarker(
                id: cue.id.uuidString,
                cumKm: cue.distanceMeters / 1000,
                label: cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name,
                color: .cyan
            )
        }
    }

    // MARK: - 구간 추가 (드래그 → 시작/종료 큐시트)

    private func addSegmentFromRange(_ range: ChartRangeSelection) {
        guard let sectionIndex = sectionIndex(containing: range) else {
            NSSound.beep(); return
        }
        let sectionStartKm = draft.courseStartKm(forSectionAt: sectionIndex)
        let localRange = ChartRangeSelection(
            startKm: range.startKm - sectionStartKm,
            endKm: range.endKm - sectionStartKm,
            isDragging: range.isDragging
        )
        let pts = draft.sections[sectionIndex].trackPoints
        guard let stats = routeRangeStats(trackPoints: pts, range: localRange),
              let s = interpolateTrackPoint(in: pts, atDistanceKm: stats.startKm),
              let e = interpolateTrackPoint(in: pts, atDistanceKm: stats.endKm) else {
            NSSound.beep(); return
        }

        draft.selectSection(draft.sections[sectionIndex].id)

        let avgGrade = stats.averageGradePercent ?? 0
        let lengthKm = stats.lengthKm
        let gclass = Classification.gradeClass(value: avgGrade)
        let category = climbCategory(forAverageGrade: avgGrade, lengthKm: lengthKm)

        // 시작 PointType — 오르막일 때만 카테고리(없으면 Sprint), 평지·내리막은 Generic
        let startType = (gclass == .up)
            ? Classification.startPointType(category)
            : "Generic"
        // 종료 PointType — 사양: 'Segment End' 라벨. 시각적으로는 정상/저점 핀이 자연스럽다.
        let endType = (gclass == .down) ? "Valley" : "Summit"

        // 시작 이름 = "↗ 1.20km, 5.3% " (RouteWorkspaceView.makeCourseFromRoute 패턴과 동일)
        let distText = formatRouteDistance(lengthKm).replacingOccurrences(of: " ", with: "")
        let gradeText = String(format: "%.1f%%", avgGrade)
        let startName = "\(gclass.arrow)\(distText), \(gradeText) "

        let endName = "Segment End"

        var notesBits: [String] = ["Dist \(distText)", "Grade \(gradeText)"]
        if let cat = category { notesBits.append("Cat \(cat)") }
        notesBits.append("range-add")
        let baseNotes = notesBits.joined(separator: " | ")

        draft.appendCuePoint(CourseCuePoint(
            lat: s.lat, lon: s.lon,
            name: startName, pointType: startType,
            notes: baseNotes,
            distanceMeters: stats.startKm * 1000
        ))
        draft.appendCuePoint(CourseCuePoint(
            lat: e.lat, lon: e.lon,
            name: endName, pointType: endType,
            notes: baseNotes,
            distanceMeters: stats.endKm * 1000
        ))

        rangeSelection = nil
    }

    /// 평균 경사 + 길이 → Strava climb_category 근사 ("4"|"3"|"2"|"1"|"HC", 또는 nil → Sprint)
    /// score = length(m) * grade(%). 1.5% 이하/내리막은 nil.
    private func climbCategory(forAverageGrade grade: Double, lengthKm km: Double) -> String? {
        guard grade > Classification.gradeFlatThreshold, km > 0 else { return nil }
        let score = km * 1000 * grade
        if score >= 80_000 { return "HC" }
        if score >= 64_000 { return "1" }
        if score >= 32_000 { return "2" }
        if score >= 16_000 { return "3" }
        if score >= 8_000  { return "4" }
        return nil
    }

    // MARK: - 카카오 검색

    /// 지도 위 검색 칸에서 엔터를 치면 현재 맵 visible rect로 즉시 검색한다.
    private func triggerSearch() {
        searchResults = []
        searchError = nil
        if let map = mapViewRef {
            performSearch(in: map.visibleMapRect)
        }
    }

    private func performSearch(in rect: MKMapRect) {
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        isSearching = true
        searchError = nil
        Task {
            do {
                let results = try await KakaoLocalSearch.search(query: query, in: rect)
                await MainActor.run {
                    searchResults = results
                    if results.isEmpty { searchError = "검색 결과 없음" }
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    searchError = error.localizedDescription
                    searchResults = []
                    isSearching = false
                }
            }
        }
    }

    // MARK: - 툴바

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem {
            UndoRedoButtons()
        }

        ToolbarSpacer(.flexible)

        ToolbarItem(placement: .primaryAction) {
            Button(action: onShare) {
                Label("공유 이미지", systemImage: "square.and.arrow.up")
            }
            .disabled(draft.allCourseTrackPoints.isEmpty)
            .help("코스 공유 이미지 만들기")
        }

        ToolbarItem(placement: .primaryAction) {
            Button(action: onShow3D) {
                Label("3D 경로", systemImage: "view.3d")
            }
            .disabled(draft.allCourseTrackPoints.isEmpty)
            .help("3D 경로 보기")
        }
    }

    /// 카카오 장소 검색 칸. 지도의 현재 화면 범위를 검색하므로 지도 위에 띄운다.
    private var placeSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("장소 검색 (화면 범위)", text: $searchQuery)
                .textFieldStyle(.plain)
                .frame(width: 170)
                .onSubmit { triggerSearch() }
                // ESC로 입력을 끝내 도구 단축키가 다시 듣게 한다.
                .onExitCommand { mapViewRef?.window?.makeFirstResponder(nil) }
            if isSearching {
                ProgressView().controlSize(.small)
            } else if !searchResults.isEmpty {
                Text("\(searchResults.count)건")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    searchQuery = ""
                    searchResults = []
                    searchError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("검색 초기화")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .help(searchError ?? "카카오 로컬 검색")
    }

}

/// 문서의 실행 취소·다시 실행 버튼. 단축키(⌘Z·⇧⌘Z)는 편집 메뉴가 맡는다.
private struct UndoRedoButtons: View {
    @Environment(\.undoManager) private var undoManager
    /// 실행 취소 스택이 바뀔 때마다 올려 버튼 상태를 다시 읽게 한다.
    @State private var revision = 0

    /// `.NSUndoManagerCheckpoint`는 넣지 않는다. `canRedo`를 읽기만 해도 이 알림이 와서,
    /// body가 `canRedo`를 읽고 → 알림 → `revision` 증가 → body 다시 그리기가 끝없이 돌며
    /// 메인 스레드를 다 쓴다(창을 닫을 때까지 지도가 버벅인다).
    /// 새 실행 취소는 이벤트 단위 묶음이 닫힐 때 `DidCloseUndoGroup`으로 알 수 있다.
    private static let changeNotifications: [Notification.Name] = [
        .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        .NSUndoManagerDidCloseUndoGroup,
    ]

    var body: some View {
        let _ = revision
        let canUndo = undoManager?.canUndo ?? false
        let canRedo = undoManager?.canRedo ?? false
        ControlGroup {
            Button {
                undoManager?.undo()
            } label: {
                Label("실행 취소", systemImage: "arrow.uturn.backward")
            }
            .disabled(!canUndo)
            .help(canUndo ? "실행 취소: \(undoManager?.undoActionName ?? "")" : "실행 취소")

            Button {
                undoManager?.redo()
            } label: {
                Label("다시 실행", systemImage: "arrow.uturn.forward")
            }
            .disabled(!canRedo)
            .help(canRedo ? "다시 실행: \(undoManager?.redoActionName ?? "")" : "다시 실행")
        }
        .onReceive(
            Publishers.MergeMany(Self.changeNotifications.map { NotificationCenter.default.publisher(for: $0) })
                .receive(on: RunLoop.main)
        ) { note in
            if (note.object as? UndoManager) === undoManager { revision &+= 1 }
        }
    }
}

private struct OSRMProfilePicker: View {
    @Binding var selection: OSRMRouteProfile

    var body: some View {
        Picker("라우팅 프로필", selection: $selection) {
            ForEach(OSRMRouteProfile.allCases) { profile in
                Label(profile.label, systemImage: profile.symbol)
                    .tag(profile)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .help("경로 계산 프로필")
    }
}

private struct BRouterProfilePicker: View {
    @Binding var selection: BRouterProfile

    var body: some View {
        Picker("라우팅 프로필", selection: $selection) {
            ForEach(BRouterProfile.allCases) { profile in
                Label(profile.label, systemImage: profile.symbol)
                    .tag(profile)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .help("경로 계산 프로필")
    }
}

private struct OfflineProfilePicker: View {
    @Binding var selection: MapRouteProfile

    var body: some View {
        Picker("라우팅 프로필", selection: $selection) {
            ForEach(MapRouteProfile.allCases) { profile in
                Label(profile.label, systemImage: profile.symbol)
                    .tag(profile)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .help("경로 계산 프로필")
    }
}

private struct RouteEnginePicker: View {
    @Binding var selection: RouteEngine
    var engines: [RouteEngine] = RouteEngine.allCases

    var body: some View {
        Picker("경로 엔진", selection: $selection) {
            ForEach(engines) { engine in
                Text(engine.label).tag(engine)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help("경로 계산 엔진: \(selection.label) (\(selection.detail))")
    }
}

// MARK: - ProjectEditorCuesheetSidebar

/// 좌측 사이드바의 탭.
private enum CourseSidebarTab: String, CaseIterable, Identifiable {
    case layer, cue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .layer: "레이어"
        case .cue: "큐시트"
        }
    }

    /// 탭에 제목 대신 보여 주는 SF Symbol 이름. 우측 인스펙터의 같은 탭과 맞춘다.
    var systemImage: String {
        switch self {
        case .layer: CourseInspectorTab.layer.systemImage
        case .cue: CourseInspectorTab.cue.systemImage
        }
    }
}

/// 프로젝트 창 좌측 사이드바.
/// 우측 인스펙터처럼 탭으로 나뉜다: 레이어 목록(섹션과 지도에 까는 이미지)과 큐시트.
/// 큐시트는 코스에 넣은 모든 섹션의 큐를 코스 거리 순서로 보여 준다.
private struct ProjectEditorCuesheetSidebar: View {
    var draft: ProjectEditorDraft
    /// 지도에서 조절 중인 이미지.
    @Binding var selectedImageLayerID: UUID?
    /// 코스에 노면 정보가 있는지. 있어야 노면 표시를 켤 수 있다.
    var hasSurface: Bool = false
    @Binding var selectedCueIDs: Set<UUID>
    /// 레이어 목록에서 고른 섹션·이미지. 편집 대상 섹션은 `draft.selectedSectionID`다.
    @Binding var selectedLayerIDs: Set<UUID>
    /// 레이어를 고르거나 더했을 때 부른다(우측 인스펙터가 레이어 탭으로 간다).
    var onLayerAction: () -> Void = {}
    var onEditCue: (UUID) -> Void
    /// 섹션의 거리 칸을 눌렀을 때 그 섹션의 코스 거리 범위(km)를 넘긴다.
    var onSelectSectionRange: (ClosedRange<Double>) -> Void = { _ in }
    /// 섹션의 고도를 고른 소스에서 다시 받는다.
    var onRefreshSectionElevation: (UUID, ElevationSource) -> Void = { _, _ in }
    /// 고도 새로고침을 시작할 수 있는지(다른 새로고침이 돌고 있지 않은지).
    var canRefreshElevation: Bool = true
    /// 섹션을 합칠 때 사이를 경로로 이으면 쓰는 엔진·프로필.
    var routingChoice: RouteRoutingChoice = .defaultChoice
    /// 지도에 "경로 계산 중…"을 띄우는 값. 합치면서 경로를 찾는 동안 켠다.
    @Binding var isCalculating: Bool

    /// 섹션을 합칠 때 사이를 경로로 이을지. 마지막으로 고른 값을 기억한다.
    @AppStorage("sectionMerge.routesGaps") private var mergeRoutesGaps = false

    /// 경로 색 설정. 모든 프로젝트 창이 함께 쓴다.
    @AppStorage(RouteColorMode.showsSurfaceStorageKey) private var showsSurface = false

    @State private var tab: CourseSidebarTab = .layer
    @State private var sectionImportCandidates: CourseSectionImportCandidates?
    /// 목록 선택을 마지막으로 바꾼 클릭. 그 클릭이 곧바로 선택 해제로 이어지지 않게 한다.
    @State private var lastSelectionClick: (eventNumber: Int?, time: Date)?
    /// 큐시트 목록 선택을 마지막으로 바꾼 클릭.
    @State private var lastCueSelectionClick: (eventNumber: Int?, time: Date)?
    @State private var renamingSectionID: UUID?
    @State private var renameText = ""
    @State private var isRenamingCourse = false
    @State private var courseRenameText = ""
    @FocusState private var isRenameFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            courseHeader

            Divider()

            Picker("목록", selection: $tab) {
                ForEach(CourseSidebarTab.allCases) { tab in
                    Image(systemName: tab.systemImage)
                        .accessibilityLabel(tab.title)
                        .help(tab.title)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            switch tab {
            case .layer: layerList
            case .cue: cuesheetList
            }
        }
        // 선택 동기화는 탭과 상관없이 돌아야 하므로 레이어 목록이 아니라 사이드바 전체에 단다.
        .onAppear { selectedLayerIDs = [draft.selectedSectionID] }
        // 지도 등에서 다른 섹션을 고르면 목록 선택도 그 섹션 하나로 맞춘다.
        .onChange(of: draft.selectedSectionID) { _, id in
            if !selectedLayerIDs.contains(id) { selectedLayerIDs = [id] }
        }
        // 선택을 푼 섹션을 지도 등에서 다시 고르면 목록에도 다시 표시한다.
        .onChange(of: draft.isSectionSelectionCleared) { _, cleared in
            let id = draft.selectedSectionID
            if !cleared, !selectedLayerIDs.contains(id) { selectedLayerIDs = [id] }
        }
        .sheet(item: $sectionImportCandidates) { candidates in
            CourseSectionImportPicker(
                candidates: candidates,
                onAdd: { sections, includeInCourse in
                    insertImportedSections(sections, includeInCourse: includeInCourse, atLayerIndex: candidates.layerIndex)
                    sectionImportCandidates = nil
                },
                onCancel: { sectionImportCandidates = nil }
            )
        }
    }

    // MARK: 코스 선택

    /// 프로젝트의 코스를 고르고 더하고 지우는 줄. 아래 레이어 목록과 큐시트는 고른 코스의 것이다.
    private var courseHeader: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(draft.courses) { course in
                    Toggle(course.name, isOn: Binding(
                        get: { course.id == draft.currentCourseID },
                        set: { if $0 { draft.selectCourse(course.id) } }
                    ))
                }
                Divider()
                Button {
                    draft.addCourse()
                } label: {
                    Label("새 코스", systemImage: "plus")
                }
                Button {
                    courseRenameText = draft.currentCourseName
                    isRenamingCourse = true
                } label: {
                    Label("이름 바꾸기…", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    draft.deleteCourse(draft.currentCourseID)
                } label: {
                    Label("코스 삭제", systemImage: "trash")
                }
                .disabled(!draft.canDeleteCourse)
            } label: {
                Label(draft.currentCourseName, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.subheadline.bold())
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .help("코스 고르기. 새 코스는 지금 코스의 순서·포함·가림을 그대로 베껴 만듭니다.")

            Spacer(minLength: 0)

            if draft.courses.count > 1 {
                Text("\(draft.courses.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .alert("코스 이름", isPresented: $isRenamingCourse) {
            TextField("코스 이름", text: $courseRenameText)
            Button("확인") { draft.renameCourse(draft.currentCourseID, to: courseRenameText) }
            Button("취소", role: .cancel) {}
        }
    }

    // MARK: 큐시트 목록

    @ViewBuilder
    private var cuesheetList: some View {
        let cues = draft.allCourseCuePoints
        let elevationProgress = draft.courseElevationProgress

        VStack(spacing: 0) {
            HStack {
                Text("큐시트")
                    .font(.subheadline.bold())
                Text("\(cues.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if cues.isEmpty {
                ContentUnavailableView {
                    Label("큐시트 없음", systemImage: "list.bullet")
                } description: {
                    Text("경로나 고도 그래프 위를\n우클릭해 추가하세요.")
                        .font(.caption)
                }
                // macOS에서는 내용 크기만 차지해 사이드바 전체가 세로 가운데로 내려가므로,
                // 남는 높이를 채워 레이어 목록이 큐시트가 있을 때처럼 위에 붙게 한다.
                .frame(maxHeight: .infinity)
            } else {
                // 두 개를 고르면 그 사이가 구간으로 선택된다.
                // 레이어(섹션)마다 머리글을 달아 어느 레이어의 큐인지 구분한다.
                List(selection: cueSelection) {
                    ForEach(draft.allCourseCueGroups) { group in
                        Section {
                            ForEach(group.cues) { cue in
                                ProjectEditorCuePointListRow(
                                    cue: cue,
                                    progress: elevationProgress.stats(at: draft.courseTrackIndex(for: cue)),
                                    onEdit: { onEditCue(cue.id) },
                                    onDelete: { draft.removeCuePoints(ids: [cue.id]) }
                                )
                                // 글자가 없는 자리를 눌러도 다시 누르기가 듣게 줄 전체를 누르는 자리로 삼는다.
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded { deselectCueIfAlreadySelected(cue.id) })
                                .tag(cue.id)
                            }
                            .onDelete { offsets in
                                draft.removeCuePoints(ids: Set(offsets.map { group.cues[$0].id }))
                            }
                        } header: {
                            CuesheetLayerHeader(group: group)
                        }
                    }
                }
                // 우클릭 메뉴와 더블클릭(primaryAction)을 List 수준에서 처리한다.
                // 행에 onTapGesture(count: 2)를 달면 단일 클릭 선택이 늦어진다.
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if ids.count == 1, let id = ids.first {
                        Button {
                            onEditCue(id)
                        } label: {
                            Label("수정", systemImage: "pencil")
                        }
                    }
                    if !ids.isEmpty {
                        Button(role: .destructive) {
                            draft.removeCuePoints(ids: ids)
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                    }
                } primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { onEditCue(id) }
                }
            }
        }
    }

    /// 목록에서 고른 클릭을 적어 두어, 그 클릭이 곧바로 선택 해제로 이어지지 않게 한다.
    private var cueSelection: Binding<Set<UUID>> {
        Binding(
            get: { selectedCueIDs },
            set: { newValue in
                selectedCueIDs = newValue
                lastCueSelectionClick = Self.selectionClickStamp()
            }
        )
    }

    /// 이미 혼자 골라져 있던 큐를 다시 누르면 선택을 푼다. 방금 그 클릭으로 고른 것이면 그대로 둔다.
    private func deselectCueIfAlreadySelected(_ id: UUID) {
        guard selectedCueIDs == [id], !Self.isSameClick(as: lastCueSelectionClick) else { return }
        selectedCueIDs = []
    }

    private static func selectionClickStamp() -> (eventNumber: Int?, time: Date) {
        let event = NSApp.currentEvent
        let isMouse = event.map { [.leftMouseDown, .leftMouseUp, .leftMouseDragged].contains($0.type) } ?? false
        return (isMouse ? event?.eventNumber : nil, Date())
    }

    /// 지금 처리 중인 클릭이 목록 선택을 마지막으로 바꾼 그 클릭인지.
    private static func isSameClick(as last: (eventNumber: Int?, time: Date)?) -> Bool {
        guard let last else { return false }
        if let number = last.eventNumber, number == NSApp.currentEvent?.eventNumber { return true }
        return Date().timeIntervalSince(last.time) < 0.3
    }

    // MARK: 레이어 목록

    /// 레이어 목록에서 지금 고른 것 가운데 아직 남아 있는 것.
    private var currentLayerSelection: Set<UUID> {
        selectedLayerIDs.intersection(draft.layerIDs)
    }

    /// 목록에서 고르면 새로 고른 섹션을 편집 대상(경로점·큐 추가)으로 삼는다.
    private var layerSelection: Binding<Set<UUID>> {
        Binding(
            get: { selectedLayerIDs },
            set: { newValue in
                let added = newValue.subtracting(selectedLayerIDs)
                selectedLayerIDs = newValue
                lastSelectionClick = Self.selectionClickStamp()
                // ⌘클릭이나 빈 곳 클릭으로 모두 풀면 지도의 선택 표시도 끈다.
                if newValue.isEmpty { draft.isSectionSelectionCleared = true }
                let target = draft.sections.first { added.contains($0.id) }
                    ?? (newValue.contains(draft.selectedSectionID) ? nil : draft.sections.first { newValue.contains($0.id) })
                if let target { draft.selectSection(target.id) }
                if !newValue.isEmpty { onLayerAction() }
            }
        )
    }

    private var layerList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("레이어")
                    .font(.subheadline.bold())
                Text("\(draft.layerIDs.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if draft.hasCustomSectionOpacity {
                    Button {
                        draft.resetSectionOpacities()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("섹션 투명도를 기본값으로 되돌리기")
                }
                Menu {
                    Button {
                        mergeLayers(currentLayerSelection)
                    } label: {
                        Label("섹션 합치기", systemImage: "arrow.triangle.merge")
                    }
                    .disabled(!draft.canMergeSections(ids: currentLayerSelection))

                    Button {
                        draft.duplicateSection(draft.selectedSectionID)
                        onLayerAction()
                    } label: {
                        Label("섹션 복제", systemImage: "plus.square.on.square")
                    }

                    Divider()

                    Button(role: .destructive) {
                        deleteSelectedLayers()
                    } label: {
                        Label("삭제", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Menu {
                    Button {
                        draft.addSection()
                        onLayerAction()
                    } label: {
                        Label("빈 섹션 추가", systemImage: "plus")
                    }
                    Button {
                        addFiles()
                    } label: {
                        Label("파일 추가…", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("섹션이나 파일(경로 파일·이미지) 추가")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // 위에 있는 레이어일수록 지도에서 위에 그려진다. 섹션끼리의 순서는 곧 주행 순서다.
            // 여러 개를 고르면(⌘·⇧ 클릭) 합치거나 한꺼번에 지울 수 있다.
            List(selection: layerSelection) {
                ForEach(draft.layers) { layer in
                    layerRow(layer)
                        .tag(layer.id)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 6))
                        .listRowSeparator(.hidden)
                }
                .onMove { source, destination in
                    draft.moveLayers(fromOffsets: source, toOffset: destination)
                }
                // Finder에서 경로 파일·이미지를 끌어다 놓으면 놓은 자리(레이어 사이)에 넣는다.
                .dropDestination(for: URL.self) { urls, index in
                    let files = urls.filter(\.isFileURL)
                    guard !files.isEmpty else { return }
                    importFiles(files, atLayerIndex: index)
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                layerContextMenu(ids)
            }
            // 고른 상태에서 delete 키를 누르면 바로 지운다(⌘Z로 되돌릴 수 있다).
            .onDeleteCommand { deleteSelectedLayers() }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, Self.sectionRowHeight)
            // 탭 하나를 통째로 쓰므로 남는 높이를 모두 채운다.
            .frame(maxHeight: .infinity)
            .padding(.bottom, 6)
        }
    }

    private static let sectionRowHeight: CGFloat = 28
    /// 섹션 줄의 코스 체크 칸 너비. 이미지 줄은 그만큼 비워 눈 버튼 열을 맞춘다.
    private static let courseCheckboxWidth: CGFloat = 16

    @ViewBuilder
    private func layerRow(_ layer: CourseLayer) -> some View {
        switch layer {
        case .section(let section, let index):
            sectionRow(index: index, section: section)
        case .image(let image):
            HStack(spacing: 6) {
                Color.clear.frame(width: Self.courseCheckboxWidth)
                CourseImageLayerRow(
                    layer: image,
                    isAdjusting: selectedImageLayerID == image.id,
                    onChange: { updated, actionName, key in updateImageLayer(updated, actionName, key) },
                    onToggleAdjust: {
                        selectedImageLayerID = selectedImageLayerID == image.id ? nil : image.id
                    },
                    onRelink: { relinkImageLayer(image) },
                    onRemove: { deleteLayers([image.id]) }
                )
            }
            .frame(height: Self.sectionRowHeight)
        }
    }

    private func sectionRow(index: Int, section: CourseSection) -> some View {
        HStack(spacing: 6) {
            // 코스 체크: 켜진 섹션만 고도 그래프·거리·큐시트·내보내기에 들어간다.
            Toggle("", isOn: Binding(
                get: { section.isCourse },
                set: { _ in draft.toggleSectionCourse(section.id) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .frame(width: Self.courseCheckboxWidth)
            .help(section.isCourse ? "코스에서 빼기" : section.isHidden ? "코스에 넣기(섹션도 보이게 함)" : "코스에 넣기")

            Button {
                draft.toggleSectionHidden(section.id)
            } label: {
                Image(systemName: section.isHidden ? "eye.slash" : "eye")
                    .foregroundStyle(section.isHidden ? .tertiary : .secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(section.isHidden ? "섹션 보이기" : "섹션 가리기(코스에서도 빠짐)")

            // 경로 색 바. 색 방식(단일색상·경사도)은 섹션마다 정한다. 경사도 방식은 색을 고를 수 없고 투명도만 바꾼다.
            // 색 방식·색·투명도는 프로젝트에 저장된다.
            RouteLineStyleButton(
                mode: sectionColorModeBinding(for: section),
                showsSurface: hasSurface ? $showsSurface : nil,
                color: section.colorMode == .grade ? nil : sectionColorBinding(for: section),
                opacity: sectionOpacityBinding(for: section),
                colorCaption: "섹션 선 색",
                lockedCaption: "경사도 방식에서는 색을 바꿀 수 없습니다"
            )
            .disabled(section.isHidden)

            if renamingSectionID == section.id {
                TextField("섹션 \(index + 1)", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    // 옆의 빈 칸과 너비를 반씩 나누지 않고, 입력 칸이 거리 앞까지 남는 너비를 다 쓴다.
                    .layoutPriority(1)
                    .focused($isRenameFieldFocused)
                    .onSubmit { commitSectionRename() }
                    .onExitCommand { renamingSectionID = nil }
                    .onChange(of: isRenameFieldFocused) { _, focused in
                        if !focused { commitSectionRename() }
                    }
            } else {
                Text(section.displayName(at: index))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // 옆의 빈 칸과 너비를 반씩 나누지 않고, 이름이 남는 너비를 먼저 쓴다.
                    .layoutPriority(1)
                    .opacity(section.isHidden ? 0.45 : 1)
                    .onTapGesture(count: 2) { beginSectionRename(index: index, section: section) }
                    .simultaneousGesture(TapGesture().onEnded { deselectIfAlreadySelected(section.id) })
                    .help("더블클릭해서 이름 변경")
            }

            // 이름 옆 빈 곳. 고른 섹션을 다시 누르면 선택을 푼다.
            Color.clear
                .frame(minWidth: 4, maxWidth: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { deselectIfAlreadySelected(section.id) })

            // 거리 칸을 누르면 이 섹션 전체를 구간으로 선택한다(행 클릭은 섹션 고르기).
            Button {
                draft.selectSection(section.id)
                onSelectSectionRange(draft.courseRangeKm(forSectionAt: index))
            } label: {
                Text(formatRouteDistance(draft.sectionDistanceKm(at: index)))
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    // 이름이 길어도 거리는 줄이지 않는다.
                    .fixedSize()
                    .foregroundStyle(.secondary)
                    .strikethrough(!section.isCourse)
                    .opacity(section.isCourse ? 1 : 0.6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!section.isCourse || draft.sectionDistanceKm(at: index) <= 0)
            .help(section.isCourse ? "이 섹션을 구간으로 선택" : "")
        }
        .frame(height: Self.sectionRowHeight)
    }

    /// 이미 혼자 골라져 있던 섹션을 다시 누르면 선택을 푼다. 방금 그 클릭으로 고른 것이면 그대로 둔다.
    private func deselectIfAlreadySelected(_ id: UUID) {
        guard selectedLayerIDs == [id], !Self.isSameClick(as: lastSelectionClick) else { return }
        selectedLayerIDs = []
        draft.isSectionSelectionCleared = true
    }

    /// 한 줄이면 그 줄의 메뉴, 여러 줄이면 합치기·삭제.
    @ViewBuilder
    private func layerContextMenu(_ ids: Set<UUID>) -> some View {
        if ids.count == 1, let id = ids.first,
           let index = draft.sections.firstIndex(where: { $0.id == id }) {
            sectionContextMenu(index: index, section: draft.sections[index])
        } else if ids.count == 1, let id = ids.first,
                  let image = draft.imageLayers.first(where: { $0.id == id }) {
            Button {
                relinkImageLayer(image)
            } label: {
                Label("이미지 다시 연결…", systemImage: "link")
            }
            Divider()
            Button(role: .destructive) {
                deleteLayers([id])
            } label: {
                Label("삭제", systemImage: "trash")
            }
        } else if ids.count > 1 {
            Button {
                mergeLayers(ids)
            } label: {
                Label("섹션 합치기", systemImage: "arrow.triangle.merge")
            }
            .disabled(!draft.canMergeSections(ids: ids))
            Divider()
            Button(role: .destructive) {
                deleteLayers(ids)
            } label: {
                Label("\(ids.count)개 삭제", systemImage: "trash")
            }
        }
    }

    /// 합치기 전에 확인을 받는다. "경로 찾아 그리기"를 켜면 섹션 사이를 직선 대신 찾은 경로로 잇는다.
    private func mergeLayers(_ ids: Set<UUID>) {
        guard draft.canMergeSections(ids: ids), !isCalculating else { return }
        let gaps = draft.mergeGaps(ids: ids)

        let alert = NSAlert()
        alert.messageText = "섹션 \(ids.count)개를 합칠까요?"
        alert.informativeText = "목록 순서대로 이어 맨 위 섹션 하나로 만듭니다. 섹션 사이는 직선으로 잇고, 아래를 켜면 경로를 찾아 잇습니다."
        alert.addButton(withTitle: "합치기")
        alert.addButton(withTitle: "취소")
        let routeCheckbox = NSButton(checkboxWithTitle: "경로 찾아 그리기", target: nil, action: nil)
        routeCheckbox.state = mergeRoutesGaps ? .on : .off
        routeCheckbox.toolTip = "섹션 사이를 직선 대신 지금 고른 라우팅 엔진이 찾은 경로로 잇습니다."
        alert.accessoryView = routeCheckbox
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let routesGaps = routeCheckbox.state == .on
        mergeRoutesGaps = routesGaps
        guard routesGaps, !gaps.isEmpty else {
            draft.mergeSections(ids: ids)
            selectedLayerIDs = [draft.selectedSectionID]
            return
        }

        let profile = routingChoice
        isCalculating = true
        Task {
            var bridges: [CourseMergeBridge] = []
            for gap in gaps {
                let points = await CourseRouter.route(from: gap.from, to: gap.to, profile: profile)
                bridges.append(CourseMergeBridge(from: gap.from, to: gap.to, trackPoints: points))
            }
            // 경로를 찾는 사이 섹션이 바뀌었으면, 끝점이 그대로인 틈만 경로로 잇고 나머지는 직선으로 잇는다.
            isCalculating = false
            guard draft.canMergeSections(ids: ids) else { return }
            draft.mergeSections(ids: ids, routedBridges: bridges)
            selectedLayerIDs = [draft.selectedSectionID]
        }
    }

    /// 고른 레이어를 지운다. 고른 것이 없으면 편집 중인 섹션을 지운다.
    private func deleteSelectedLayers() {
        let ids = currentLayerSelection
        // 선택을 풀어 둔 상태에서는 지울 대상이 없다.
        if ids.isEmpty, draft.isSectionSelectionCleared { return }
        deleteLayers(ids.isEmpty ? [draft.selectedSectionID] : ids)
    }

    /// 확인 없이 바로 지운다. 실행 취소(⌘Z)로 되돌릴 수 있다.
    private func deleteLayers(_ ids: Set<UUID>) {
        if let adjusting = selectedImageLayerID, ids.contains(adjusting) { selectedImageLayerID = nil }
        draft.deleteLayers(ids: ids)
        selectedLayerIDs = [draft.selectedSectionID]
    }

    // MARK: 파일 추가

    /// 경로 파일(csb·tcx·gpx)과 이미지를 함께 고른다.
    private func addFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = CourseSectionImporter.readableContentTypes + [.image]
        panel.prompt = "추가"
        panel.message = "추가할 경로 파일(CSB·TCX·GPX)이나 이미지를 고르세요"

        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls, atLayerIndex: nil)
    }

    /// 경로 파일과 이미지를 레이어로 넣는다.
    /// 경로 파일의 섹션은 코스에서 뺀 채로 넣는다(참고용). 경로 파일이 하나뿐이고 섹션이 여러 개면 넣을 섹션과 코스 포함 여부를 묻는다.
    /// 넣은 이미지는 바로 지도에서 맞출 수 있게 고른다.
    /// - `layerIndex`가 없으면(파일 추가 메뉴) 이미지는 맨 위 이미지 위에, 섹션은 고른 섹션 뒤에 넣는다.
    /// - 있으면(레이어 목록에 끌어다 놓기) 그 자리에 파일 순서대로 넣는다.
    private func importFiles(_ urls: [URL], atLayerIndex layerIndex: Int?) {
        enum Imported {
            case image(CourseImageLayer)
            case course(name: String, sections: [CourseSection])
        }
        var imported: [Imported] = []
        var failed: [String] = []
        for url in urls {
            if CourseImageLayer.isImageFile(url) {
                if let layer = CourseImageLayer.make(from: url) {
                    imported.append(.image(layer))
                } else {
                    failed.append(url.lastPathComponent)
                }
                continue
            }
            do {
                let sections = try CourseSectionImporter.sections(from: url)
                if sections.isEmpty {
                    failed.append("\(url.lastPathComponent): 추가할 섹션이 없습니다")
                } else {
                    imported.append(.course(name: url.lastPathComponent, sections: sections))
                }
            } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        let images = imported.compactMap { if case .image(let layer) = $0 { layer } else { nil } }
        let courseFiles = imported.compactMap { item -> (name: String, sections: [CourseSection])? in
            if case .course(let name, let sections) = item { (name, sections) } else { nil }
        }
        // 경로 파일이 하나뿐인데 섹션이 여럿이면 고르는 시트를 띄우고, 이미지만 먼저 넣는다.
        let picksSections = courseFiles.count == 1 && courseFiles[0].sections.count > 1

        if let layerIndex {
            var sections: [CourseSection] = []
            var order: [UUID] = []
            var pendingIndex = layerIndex
            for item in imported {
                switch item {
                case .image(let layer):
                    order.append(layer.id)
                case .course(_, let fileSections):
                    if picksSections {
                        // 시트에서 고른 섹션은 이 파일보다 앞에 놓인 이미지들 바로 뒤에 넣는다.
                        pendingIndex = layerIndex + order.count
                        continue
                    }
                    for var section in fileSections {
                        section.isCourse = false
                        sections.append(section)
                        order.append(section.id)
                    }
                }
            }
            draft.insertLayers(
                sections: sections,
                images: images,
                order: order,
                atLayerIndex: layerIndex,
                actionName: images.isEmpty ? "파일에서 섹션 추가" : "레이어 추가"
            )
            if !sections.isEmpty {
                selectedLayerIDs = [draft.selectedSectionID]
                onLayerAction()
            }
            if picksSections {
                sectionImportCandidates = CourseSectionImportCandidates(
                    fileName: courseFiles[0].name,
                    sections: courseFiles[0].sections,
                    layerIndex: pendingIndex
                )
            }
        } else {
            if !images.isEmpty {
                draft.setImageLayers(images + draft.imageLayers, actionName: "이미지 추가")
            }
            if picksSections {
                sectionImportCandidates = CourseSectionImportCandidates(
                    fileName: courseFiles[0].name,
                    sections: courseFiles[0].sections
                )
            } else {
                insertImportedSections(courseFiles.flatMap(\.sections), includeInCourse: false)
            }
        }
        if let first = images.first {
            selectedImageLayerID = first.id
            // 이미지만 넣었으면 그 이미지를 골라 레이어 탭에서 바로 보이게 한다.
            if courseFiles.isEmpty { selectedLayerIDs = [first.id] }
            onLayerAction()
        }

        if !failed.isEmpty {
            showSectionImportError("파일을 불러올 수 없습니다.", detail: failed.joined(separator: "\n"))
        }
    }

    /// `layerIndex`가 있으면 레이어 목록의 그 자리에, 없으면 고른 섹션 바로 뒤에 넣는다.
    private func insertImportedSections(_ sections: [CourseSection], includeInCourse: Bool, atLayerIndex layerIndex: Int? = nil) {
        guard !sections.isEmpty else { return }
        let sections = sections.map { section in
            var copy = section
            copy.isCourse = includeInCourse
            return copy
        }
        if let layerIndex {
            draft.insertLayers(
                sections: sections,
                images: [],
                order: sections.map(\.id),
                atLayerIndex: layerIndex,
                actionName: "파일에서 섹션 추가"
            )
        } else {
            draft.insertSections(sections)
        }
        selectedLayerIDs = [draft.selectedSectionID]
        onLayerAction()
    }

    private func showSectionImportError(_ message: String, detail: String) {
        NSSound.beep()
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.runModal()
    }

    // MARK: 이미지 레이어

    private func updateImageLayer(_ updated: CourseImageLayer, _ actionName: String, _ coalescingKey: String?) {
        var layers = draft.imageLayers
        guard let index = layers.firstIndex(where: { $0.id == updated.id }) else { return }
        layers[index] = updated
        draft.setImageLayers(layers, actionName: actionName, coalescingKey: coalescingKey)
    }

    /// 옮겼거나 지운 이미지 파일을 다시 고른다. 배치는 그대로 두고 비율만 새 그림에 맞춘다.
    private func relinkImageLayer(_ layer: CourseImageLayer) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "연결"
        panel.message = "‘\(layer.name)’ 이미지 파일을 고르세요.\n이전 위치: \(layer.filePath)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let fresh = CourseImageLayer.make(from: url) else {
            NSSound.beep()
            return
        }
        var updated = layer
        updated.filePath = fresh.filePath
        updated.bookmark = fresh.bookmark
        updated.name = fresh.name
        updated.aspect = fresh.aspect
        if let image = CourseImageLayerStore.shared.image(for: fresh) {
            CourseImageLayerStore.shared.store(image, for: updated)
        }
        updateImageLayer(updated, "이미지 다시 연결", nil)
    }

    /// 섹션 행의 색 방식(단일색상·경사도). 고르면 프로젝트에 저장된다.
    private func sectionColorModeBinding(for section: CourseSection) -> Binding<RouteColorMode> {
        Binding(
            get: { section.colorMode },
            set: { draft.setSectionColorMode(section.id, mode: $0) }
        )
    }

    /// 섹션 행의 색. 고르면 프로젝트에 저장된다.
    private func sectionColorBinding(for section: CourseSection) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: SectionPalette.nsColor(section.colorHex)) },
            set: { setSectionColor(section.id, hex: RouteColorMode.hex(from: NSColor($0))) }
        )
    }

    private func setSectionColor(_ id: UUID, hex: String) {
        draft.setSectionColor(id, hex: hex)
    }

    /// 섹션 선의 투명도. 바꾸면 프로젝트에 저장된다.
    private func sectionOpacityBinding(for section: CourseSection) -> Binding<Double> {
        Binding(
            get: { section.opacity },
            set: { draft.setSectionOpacity(section.id, opacity: $0) }
        )
    }

    @ViewBuilder
    private func sectionContextMenu(index: Int, section: CourseSection) -> some View {
        Button {
            beginSectionRename(index: index, section: section)
        } label: {
            Label("이름 변경", systemImage: "pencil")
        }

        Button {
            draft.toggleSectionHidden(section.id)
        } label: {
            Label(section.isHidden ? "보이기" : "가리기",
                  systemImage: section.isHidden ? "eye" : "eye.slash")
        }

        Toggle(isOn: Binding(
            get: { section.isCourse },
            set: { _ in draft.toggleSectionCourse(section.id) }
        )) {
            Label("코스에 포함", systemImage: "checkmark.square")
        }

        Button {
            draft.selectSection(section.id)
            onSelectSectionRange(draft.courseRangeKm(forSectionAt: index))
        } label: {
            Label("이 섹션을 구간으로 선택", systemImage: "arrow.left.and.right")
        }
        .disabled(!section.isCourse || draft.sectionDistanceKm(at: index) <= 0)

        Menu {
            ElevationSourceMenuItems { source in
                onRefreshSectionElevation(section.id, source)
            }
        } label: {
            Label("고도 새로고침", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(!canRefreshElevation || !section.legs.contains { !$0.trackPoints.isEmpty })

        Menu {
            Button(RouteColorMode.grade.label) { draft.setSectionColorMode(section.id, mode: .grade) }
            Divider()
            ForEach(SectionPalette.entries) { entry in
                Button(entry.name) { setSectionColor(section.id, hex: entry.hex) }
            }
        } label: {
            Label("색", systemImage: "paintpalette")
        }

        Button {
            draft.duplicateSection(section.id)
        } label: {
            Label("복제", systemImage: "plus.square.on.square")
        }

        Divider()

        Button(role: .destructive) {
            deleteLayers([section.id])
        } label: {
            Label("삭제", systemImage: "trash")
        }
    }

    private func beginSectionRename(index: Int, section: CourseSection) {
        draft.selectSection(section.id)
        renameText = section.name
        renamingSectionID = section.id
        isRenameFieldFocused = true
    }

    private func commitSectionRename() {
        guard let id = renamingSectionID else { return }
        renamingSectionID = nil
        draft.renameSection(id, to: renameText)
    }

}

// MARK: - ProjectEditorCuePointListRow

private struct ProjectEditorCuePointListRow: View {
    var cue: CourseCuePoint
    var progress: RouteElevationProgressStats?
    var onEdit: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name)
                    .font(.body)
                    .lineLimit(1)
                Text(cuePointLabel(for: cue.pointType))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                if let progress {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up.right")
                        Text(formatAccumulatedElevation(progress.ascentFromStart))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                if cue.distanceMeters > 0 {
                    Text(formatRouteDistance(cue.distanceMeters / 1000))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Menu {
                Button(action: onEdit) {
                    Label("수정", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive, action: onDelete) {
                    Label("삭제", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24, height: 24)
            .help("큐시트 항목 메뉴")
        }
        .padding(.vertical, 2)
    }

    private func formatAccumulatedElevation(_ meters: Double) -> String {
        String(format: "%.0f m", meters)
    }
}

// MARK: - CuesheetLayerHeader

/// 큐시트 목록에서 레이어(섹션)가 바뀌는 자리에 두는 머리글. 섹션 색 막대와 이름, 큐 개수를 보인다.
private struct CuesheetLayerHeader: View {
    var group: ProjectEditorDraft.CueGroup

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(nsColor: SectionPalette.nsColor(group.colorHex)))
                .frame(width: 3, height: 12)
            Text(group.name)
                .font(.caption.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(group.cues.count)개")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - CuePointEditSheet

private struct CuePointEditSheet: View {
    var cue: CourseCuePoint
    var trackPoints: [TrackPoint]
    /// 코스에 넣은 섹션이 여럿이면 거리가 코스가 아니라 큐가 속한 섹션의 시작부터임을 밝힌다.
    var measuresFromSectionStart: Bool
    var onSave: (CourseCuePoint) -> Void
    var onCancel: () -> Void

    @State private var name: String
    @State private var pointType: String
    @State private var notes: String
    @State private var distanceKm: Double

    private var maximumDistanceKm: Double? {
        guard let total = trackPoints.last?.cumKm, total > 0 else { return nil }
        return total
    }

    init(
        cue: CourseCuePoint,
        trackPoints: [TrackPoint],
        measuresFromSectionStart: Bool = false,
        onSave: @escaping (CourseCuePoint) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.cue = cue
        self.trackPoints = trackPoints
        self.measuresFromSectionStart = measuresFromSectionStart
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: cue.name)
        _pointType = State(initialValue: cue.pointType)
        _notes = State(initialValue: cue.notes)
        let initialDistanceKm: Double = {
            guard let idx = cueTrackIndex(cue, in: trackPoints) else {
                return cue.distanceMeters / 1000
            }
            return trackPoints[idx].cumKm
        }()
        _distanceKm = State(initialValue: initialDistanceKm)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("큐시트 항목 수정")
                .font(.headline)

            Form {
                Section {
                    TextField("제목", text: $name)
                    Picker("타입", selection: $pointType) {
                        ForEach(cuePointPickerTypes(for: pointType), id: \.value) { type in
                            Text(type.label).tag(type.value)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("메모")
                            .foregroundStyle(.secondary)
                        TextEditor(text: $notes)
                            .font(.body)
                            .frame(minHeight: 84)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(.separator, lineWidth: 0.5)
                            )
                    }
                }

                Section {
                    HStack {
                        TextField(
                            measuresFromSectionStart ? "섹션 시작으로부터 거리" : "시작지점으로부터 거리",
                            value: $distanceKm,
                            format: .number.precision(.fractionLength(3))
                        )
                        Text("km")
                            .foregroundStyle(.secondary)
                    }
                    if let maximumDistanceKm {
                        Slider(
                            value: Binding(
                                get: { min(max(distanceKm, 0), maximumDistanceKm) },
                                set: { distanceKm = $0 }
                            ),
                            in: 0...maximumDistanceKm
                        )
                        HStack {
                            Text("0 m")
                            Spacer()
                            Text(formatRouteDistance(maximumDistanceKm))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(measuresFromSectionStart ? "위치 (섹션 안)" : "위치")
                }
            }
            .formStyle(.grouped)

            HStack {
                Button("취소", action: onCancel)
                Spacer()
                Button("저장") {
                    onSave(makeUpdatedCue())
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 430)
        .frame(minHeight: 460)
    }

    private func makeUpdatedCue() -> CourseCuePoint {
        let clampedKm = clampedDistanceKm()
        var updated = cue
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.pointType = pointType
        updated.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.distanceMeters = clampedKm * 1000

        if let point = interpolateTrackPoint(in: trackPoints, atDistanceKm: clampedKm) {
            updated.lat = point.lat
            updated.lon = point.lon
        }
        return updated
    }

    private func clampedDistanceKm() -> Double {
        let km = distanceKm.isFinite ? distanceKm : cue.distanceMeters / 1000
        guard let maximumDistanceKm else { return max(0, km) }
        return min(max(0, km), maximumDistanceKm)
    }
}

// MARK: - CourseInspectorTab

/// 우측 인스펙터의 탭.
enum CourseInspectorTab: String, CaseIterable, Identifiable {
    case project, layer, cue, range, point

    var id: String { rawValue }

    var title: String {
        switch self {
        case .project: "프로젝트"
        case .layer: "레이어"
        case .cue: "큐시트"
        case .range: "선택 구간"
        case .point: "선택 위치"
        }
    }

    /// 탭에 제목 대신 보여 주는 SF Symbol 이름.
    var systemImage: String {
        switch self {
        case .project: "map"
        case .layer: "square.3.layers.3d"
        case .cue: "signpost.right"
        case .range: "selection.pin.in.out"
        case .point: "smallcircle.filled.circle"
        }
    }
}

/// 탭에 보여 줄 것을 고르지 않았을 때의 빈 화면. 남는 자리를 채워 가운데에 놓인다.
private struct CourseInspectorEmptyView: View {
    var title: String
    var systemImage: String
    var hint: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(hint)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - ProjectEditorInspectorView

/// 우측 인스펙터의 프로젝트·레이어·큐시트 탭 내용.
/// 프로젝트 탭은 프로젝트 개요와 지금 코스의 요약을, 레이어 탭은 목록에서 고른 레이어(섹션·이미지)를,
/// 큐시트 탭은 고른 큐의 상세 정보와 "수정"·"삭제" 버튼을 보여 준다. 거리는 모두 코스 전체 기준이다.
private struct ProjectEditorInspectorView: View {
    var tab: CourseInspectorTab
    var project: ProjectRecord
    var draft: ProjectEditorDraft
    var selectedCueIDs: Set<UUID>
    var selectedLayerIDs: Set<UUID>
    /// 지도 파일로 구한 노면. nil이면 노면 섹션을 보이지 않는다.
    var surfaceStatus: CourseSurfaceStatus? = nil
    var onEditCue: (UUID) -> Void
    /// 큐시트 탭의 "선택해제"를 눌렀을 때 부른다.
    var onClearCues: () -> Void = {}
    /// 레이어 탭의 "선택해제"를 눌렀을 때 부른다.
    var onClearLayers: () -> Void = {}

    private var sortedCues: [CourseCuePoint] { draft.allCourseCuePoints }

    private var trackPoints: [TrackPoint] { draft.allCourseTrackPoints }

    @State private var isEditingTitle = false
    @State private var titleText = ""
    @FocusState private var isTitleFieldFocused: Bool

    private var titleHeader: some View {
        HStack(spacing: 6) {
            if isEditingTitle {
                TextField("프로젝트 제목", text: $titleText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFieldFocused)
                    .onSubmit { commitTitleEdit() }
                    .onExitCommand { isEditingTitle = false }
                    .onChange(of: isTitleFieldFocused) { _, focused in
                        if !focused { commitTitleEdit() }
                    }
            } else {
                if !draft.hasValidTitle {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Text(draft.hasValidTitle ? draft.title : "제목 없음")
                    .font(.headline)
                    .foregroundStyle(draft.hasValidTitle ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(draft.hasValidTitle ? draft.title : "프로젝트 제목을 입력하세요")
                Spacer()
                Button {
                    beginTitleEdit()
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("제목 수정")
                .accessibilityLabel("제목 수정")
            }
        }
    }

    private func beginTitleEdit() {
        titleText = draft.title
        isEditingTitle = true
        isTitleFieldFocused = true
    }

    /// 빈 제목은 반영하지 않고 기존 제목을 유지한다.
    private func commitTitleEdit() {
        guard isEditingTitle else { return }
        isEditingTitle = false
        let trimmed = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft.updateTitle(trimmed)
    }

    var body: some View {
        switch tab {
        case .project, .range, .point:
            VStack(spacing: 0) {
                titleHeader
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                Divider()

                ScrollView {
                    courseOverview()
                        .padding(16)
                }
            }
        case .layer:
            layerTab
        case .cue:
            cueTab
        }
    }

    /// 고른 것이 있을 때 탭 맨 위에 두는 머리글. 선택 구간 탭처럼 "선택해제"를 단다.
    private func selectionHeader(_ title: String, systemImage: String, onClear: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                onClear()
            } label: {
                HStack(spacing: 3) {
                    Text("선택해제").font(.caption)
                    Image(systemName: "xmark.circle.fill")
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("선택 해제")
        }
    }

    // MARK: 큐시트 탭

    @ViewBuilder
    private var cueTab: some View {
        let selected = sortedCues.filter { selectedCueIDs.contains($0.id) }
        if selected.count == 1, let cue = selected.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    selectionHeader("선택한 큐시트", systemImage: "list.bullet.rectangle", onClear: onClearCues)
                    cueDetail(cue: cue)
                }
                .padding(16)
            }
        } else if selected.isEmpty {
            CourseInspectorEmptyView(
                title: "선택된 큐시트가 없습니다",
                systemImage: "list.bullet.rectangle",
                hint: "왼쪽 큐시트 목록이나 지도에서\n큐시트 항목을 고르세요."
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    selectionHeader("선택한 큐시트", systemImage: "list.bullet.rectangle", onClear: onClearCues)
                        .padding(.bottom, -8)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("큐시트 \(selected.count)개 선택")
                            .font(.title3.weight(.semibold))
                        Text("하나만 고르면 상세 정보를 볼 수 있습니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    section(title: "고른 큐시트", icon: "list.bullet.rectangle") {
                        ForEach(selected) { cue in
                            infoRow(cueDisplayName(cue), value: formatRouteDistance(cueDistanceKm(cue, trackPoints: trackPoints)))
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: 레이어 탭

    @ViewBuilder
    private var layerTab: some View {
        let selected = draft.layers.filter { selectedLayerIDs.contains($0.id) }
        if selected.count == 1, let layer = selected.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    selectionHeader("선택한 레이어", systemImage: "square.stack.3d.up", onClear: onClearLayers)
                    switch layer {
                    case .section(let section, let index): sectionDetail(section, index: index)
                    case .image(let image): imageDetail(image)
                    }
                }
                .padding(16)
            }
        } else if selected.isEmpty {
            CourseInspectorEmptyView(
                title: "선택된 레이어가 없습니다",
                systemImage: "square.stack.3d.up",
                hint: "왼쪽 레이어 목록에서\n섹션이나 이미지를 고르세요."
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    selectionHeader("선택한 레이어", systemImage: "square.stack.3d.up", onClear: onClearLayers)
                    multipleLayersDetail(selected)
                }
                .padding(16)
            }
        }
    }

    private func layerHeader(_ title: String, kind: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.semibold))
                .lineLimit(2)
            Text(kind)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func sectionDetail(_ layer: CourseSection, index: Int) -> some View {
        let km = draft.sectionDistanceKm(at: index)
        let range = draft.courseRangeKm(forSectionAt: index)
        let hasElevation = layer.trackPoints.contains { $0.ele != nil }
        let gain = hasElevation ? draft.elevationGainM(forSectionAt: index) : nil
        let loss = hasElevation ? draft.elevationLossM(forSectionAt: index) : nil

        VStack(alignment: .leading, spacing: 20) {
            layerHeader(layer.displayName(at: index), kind: "섹션")

            section(title: "상태", icon: "eye") {
                infoRow("표시", value: layer.isHidden ? "가림" : "보임")
                infoRow("코스", value: layer.isCourse ? "포함" : "제외")
                infoRow("색 방식", value: layer.colorMode.label)
                infoRow("불투명도", value: formatPercent(layer.opacity))
            }

            section(title: "주행 요약", icon: "speedometer") {
                infoRow("거리", value: formatRouteDistance(km))
                if layer.isCourse {
                    infoRow("코스 구간", value: "\(formatRouteDistance(range.lowerBound)) – \(formatRouteDistance(range.upperBound))")
                }
                infoRow("획득고도", value: formatEle(gain), valueColor: .red)
                infoRow("누적 하강", value: formatEle(loss), valueColor: .blue)
                infoRow("상승 밀도", value: formatElevationDensity(gain, totalKm: km))
            }

            section(title: "경로 구성", icon: "point.3.connected.trianglepath.dotted") {
                infoRow("경유지", value: formatCount(layer.routePoints.count))
                infoRow("트랙 구간", value: formatCount(layer.legs.count))
                infoRow("트랙 포인트", value: formatCount(layer.trackPoints.count))
                infoRow("큐", value: formatCount(layer.cuePoints.count))
                infoRow("고도 데이터", value: hasElevation ? "있음" : "없음")
            }
        }
    }

    @ViewBuilder
    private func imageDetail(_ image: CourseImageLayer) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            layerHeader(image.name, kind: "이미지")

            section(title: "상태", icon: "eye") {
                infoRow("표시", value: image.isVisible ? "보임" : "가림")
                infoRow("불투명도", value: formatPercent(image.opacity))
                infoRow("파일 경로", value: displayText(image.filePath))
            }

            section(title: "배치", icon: "map") {
                if image.isPlaced {
                    infoRow("가로", value: formatRouteDistance(image.widthMeters / 1000))
                    infoRow("세로", value: formatRouteDistance(image.widthMeters * image.aspect / 1000))
                    infoRow("회전", value: String(format: "%.1f°", image.rotationDegrees))
                    infoRow("중심", value: String(format: "%.5f, %.5f", image.centerLat, image.centerLon))
                } else {
                    Text("아직 지도에 자리를 잡지 않았습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }
        }
    }

    @ViewBuilder
    private func multipleLayersDetail(_ layers: [CourseLayer]) -> some View {
        let sectionIndices: [Int] = layers.compactMap {
            if case .section(_, let index) = $0 { return index }
            return nil
        }
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("레이어 \(layers.count)개 선택")
                    .font(.title3.weight(.semibold))
                Text("하나만 고르면 상세 정보를 볼 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            section(title: "고른 레이어", icon: "square.stack.3d.up") {
                ForEach(layers) { layer in
                    switch layer {
                    case .section(let layer, let index):
                        infoRow(layer.displayName(at: index), value: formatRouteDistance(draft.sectionDistanceKm(at: index)))
                    case .image(let image):
                        infoRow(image.name, value: "이미지")
                    }
                }
            }

            if sectionIndices.count > 1 {
                section(title: "섹션 합계", icon: "speedometer") {
                    infoRow("거리", value: formatRouteDistance(sectionIndices.reduce(0) { $0 + draft.sectionDistanceKm(at: $1) }))
                    infoRow("획득고도", value: formatEle(sectionIndices.reduce(0) { $0 + draft.elevationGainM(forSectionAt: $1) }), valueColor: .red)
                    infoRow("누적 하강", value: formatEle(sectionIndices.reduce(0) { $0 + draft.elevationLossM(forSectionAt: $1) }), valueColor: .blue)
                }
            }
        }
    }

    private func formatPercent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    // MARK: 프로젝트 탭

    @ViewBuilder
    private func courseOverview() -> some View {
        let pts = trackPoints
        let cues = sortedCues
        let totalKm = pts.last?.cumKm ?? 0
        let elevation = courseElevationStats(pts)
        let courseIndices = draft.sections.indices.filter { draft.sections[$0].isCourse }
        let totalGain = courseIndices.reduce(0) { $0 + draft.elevationGainM(forSectionAt: $1) }
        let totalLoss = courseIndices.reduce(0) { $0 + draft.elevationLossM(forSectionAt: $1) }

        VStack(alignment: .leading, spacing: 20) {
            Text("프로젝트 개요")
                .font(.title3.weight(.semibold))

            section(title: "기본 정보", icon: "doc.text") {
                infoRow("생성일", value: formatDate(project.createdAt))
                infoRow("파일 경로", value: displayText(project.sourceFilePath))
                infoRow("출처 Route ID", value: displayText(project.sourceRouteID))
            }

            section(title: "주행 요약", icon: "speedometer") {
                infoRow("코스", value: draft.currentCourseName)
                infoRow("총 거리", value: formatRouteDistance(totalKm))
                infoRow("획득고도", value: formatEle(elevation.hasData ? totalGain : nil), valueColor: .red)
                infoRow("누적 하강", value: formatEle(elevation.hasData ? totalLoss : nil), valueColor: .blue)
                infoRow("상승 밀도", value: formatElevationDensity(elevation.hasData ? totalGain : nil, totalKm: totalKm))
            }

            if let surfaceStatus {
                section(title: "노면", icon: "road.lanes") {
                    surfaceRows(surfaceStatus)
                }
            }

            section(title: "고도 범위", icon: "mountain.2") {
                infoRow("시작 고도", value: formatEle(pts.first?.ele))
                infoRow("종료 고도", value: formatEle(pts.last?.ele))
                infoRow("최저 고도", value: formatEle(elevation.min))
                infoRow("최고 고도", value: formatEle(elevation.max))
                infoRow("최고-최저", value: formatEle(elevation.span))
            }

            section(title: "경로 구성", icon: "point.3.connected.trianglepath.dotted") {
                infoRow("섹션", value: formatCount(draft.sections.count))
                infoRow("경유지", value: formatCount(draft.sections.reduce(0) { $0 + $1.routePoints.count }))
                infoRow("트랙 구간", value: formatCount(draft.sections.reduce(0) { $0 + $1.legs.count }))
                infoRow("트랙 포인트", value: formatCount(pts.count))
                infoRow("고도 데이터", value: elevation.hasData ? "있음" : "없음")
            }

            section(title: "큐시트 요약", icon: "list.bullet.rectangle") {
                infoRow("전체 큐", value: formatCount(cues.count))
                infoRow("타입 구성", value: cueTypeSummary(cues))
                if let first = cues.first {
                    infoRow("첫 큐", value: cueSummary(first, trackPoints: pts))
                }
                if let last = cues.last {
                    infoRow("마지막 큐", value: cueSummary(last, trackPoints: pts))
                }
            }
        }
    }

    @ViewBuilder
    private func cueDetail(cue: CourseCuePoint) -> some View {
        let pts = trackPoints
        let totalKm = pts.last?.cumKm ?? 0
        let cueIdx = draft.courseTrackIndex(for: cue)
        let cueKm = cueIdx.map { pts[$0].cumKm } ?? (cue.distanceMeters / 1000)
        let cueEle = cueIdx.flatMap { pts[$0].ele }
        let elevationProgress = draft.courseElevationProgress.stats(at: cueIdx)

        let cues = sortedCues
        let pos = cues.firstIndex(where: { $0.id == cue.id })
        let prev = (pos.flatMap { $0 > 0 ? cues[$0 - 1] : nil })
        let next = (pos.flatMap { $0 + 1 < cues.count ? cues[$0 + 1] : nil })

        VStack(alignment: .leading, spacing: 20) {
            // 헤더 (이름 + 타입 + 수정/삭제)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(cuePointLabel(for: cue.pointType))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        onEditCue(cue.id)
                    } label: {
                        Label("수정", systemImage: "pencil")
                    }
                    .controlSize(.small)

                    Button(role: .destructive) {
                        draft.removeCuePoints(ids: [cue.id])
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .help("이 큐 삭제")
                }
            }

            section(title: "위치", icon: "location") {
                infoRow("시작점으로부터", value: formatRouteDistance(cueKm))
                infoRow("종료점까지", value: formatRouteDistance(max(0, totalKm - cueKm)))
                infoRow("고도", value: formatEle(cueEle))
            }

            section(title: "누적 고도", icon: "mountain.2") {
                infoRow("시작점부터 누적 상승", value: formatEle(elevationProgress?.ascentFromStart), valueColor: .red)
                infoRow("시작점부터 누적 하강", value: formatEle(elevationProgress?.descentFromStart), valueColor: .blue)
                infoRow("종료점까지 남은 상승", value: formatEle(elevationProgress?.ascentToEnd), valueColor: .red)
                infoRow("종료점까지 남은 하강", value: formatEle(elevationProgress?.descentToEnd), valueColor: .blue)
            }

            section(title: "이전 큐", icon: "arrow.up.to.line") {
                if let prev {
                    let prevName = prev.name.isEmpty ? cuePointLabel(for: prev.pointType) : prev.name
                    infoRow("이름", value: prevName, valueColor: .primary)
                    infoRow("거리 차이", value: formatRouteDistance(max(0, (cue.distanceMeters - prev.distanceMeters) / 1000)))
                    infoRow("고도 차이", value: formatEleDelta(from: prev, to: cue, pts: pts))
                } else {
                    Text("이전 큐가 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }

            section(title: "다음 큐", icon: "arrow.down.to.line") {
                if let next {
                    let nextName = next.name.isEmpty ? cuePointLabel(for: next.pointType) : next.name
                    infoRow("이름", value: nextName, valueColor: .primary)
                    infoRow("거리 차이", value: formatRouteDistance(max(0, (next.distanceMeters - cue.distanceMeters) / 1000)))
                    infoRow("고도 차이", value: formatEleDelta(from: cue, to: next, pts: pts))
                } else {
                    Text("다음 큐가 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }

            if !cue.notes.isEmpty {
                section(title: "메모", icon: "note.text") {
                    Text(cue.notes)
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }
        }
    }

    @ViewBuilder
    private func surfaceRows(_ status: CourseSurfaceStatus) -> some View {
        switch status {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("지도 파일에서 노면 정보를 읽는 중…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        case .unavailable:
            Text("노면 정보를 가져올 지도 파일을 읽지 못했습니다. 설정 › 지도 파일에서 확인하세요.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        case .ready(let analysis):
            // 정보 없음은 0이면 숨긴다.
            let shown: [RoadSurface] = analysis.unknownKm > 0 ? [.paved, .unpaved, .unknown] : [.paved, .unpaved]
            SurfaceShareBar(analysis: analysis)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 3)
            ForEach(shown, id: \.self) { surface in
                let km = analysis.distanceKm(of: surface)
                let share = analysis.totalKm > 0 ? km / analysis.totalKm * 100 : 0
                infoRow(surface.displayName, value: "\(formatRouteDistance(km)) (\(String(format: "%.1f", share))%)")
            }
        }
    }

    @ViewBuilder
    private func section<Content: View>(title: String, icon: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
            VStack(spacing: 0) { content() }
                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func infoRow(_ label: String, value: String, valueColor: Color = .primary) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 12) }
    }

    private func formatEle(_ ele: Double?) -> String {
        guard let ele else { return "—" }
        return String(format: "%.0f m", ele)
    }

    private func formatCount(_ count: Int) -> String {
        "\(count)개"
    }

    private func formatDate(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute())
    }

    private func formatElevationDensity(_ ascent: Double?, totalKm: Double) -> String {
        guard let ascent, totalKm > 0 else { return "—" }
        return String(format: "%.0f m/km", ascent / totalKm)
    }

    private func displayText(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "—" : trimmed
    }

    private func cueSummary(_ cue: CourseCuePoint, trackPoints pts: [TrackPoint]) -> String {
        let km = cueDistanceKm(cue, trackPoints: pts)
        return "\(formatRouteDistance(km)) · \(cueDisplayName(cue))"
    }

    private func cueDisplayName(_ cue: CourseCuePoint) -> String {
        cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name
    }

    private func cueDistanceKm(_ cue: CourseCuePoint, trackPoints pts: [TrackPoint]) -> Double {
        if let idx = draft.courseTrackIndex(for: cue) {
            return pts[idx].cumKm
        }
        return cue.distanceMeters / 1000
    }

    private func cueTypeSummary(_ cues: [CourseCuePoint]) -> String {
        guard !cues.isEmpty else { return "—" }
        let counts = Dictionary(grouping: cues, by: { cuePointLabel(for: $0.pointType) })
            .mapValues(\.count)
        let sorted = counts.sorted {
            if $0.value == $1.value { return $0.key < $1.key }
            return $0.value > $1.value
        }
        let visible = sorted.prefix(3).map { "\($0.key) \($0.value)" }
        let hiddenCount = max(0, sorted.count - visible.count)
        if hiddenCount > 0 {
            return (visible + ["외 \(hiddenCount)종"]).joined(separator: ", ")
        }
        return visible.joined(separator: ", ")
    }

    private func courseElevationStats(_ pts: [TrackPoint]) -> (
        min: Double?,
        max: Double?,
        span: Double?,
        ascent: Double?,
        descent: Double?,
        hasData: Bool
    ) {
        let elevations = pts.compactMap(\.ele)
        let minEle = elevations.min()
        let maxEle = elevations.max()
        let span = minEle.flatMap { lo in maxEle.map { max(0, $0 - lo) } }

        var ascent: Double = 0
        var descent: Double = 0
        var hasPair = false
        guard pts.count > 1 else {
            return (minEle, maxEle, span, nil, nil, !elevations.isEmpty)
        }

        for i in 1..<pts.count {
            guard let prevEle = pts[i - 1].ele, let currEle = pts[i].ele else { continue }
            hasPair = true
            let diff = currEle - prevEle
            if diff > 0 {
                ascent += diff
            } else {
                descent += -diff
            }
        }

        return (minEle, maxEle, span, hasPair ? ascent : nil, hasPair ? descent : nil, !elevations.isEmpty)
    }

    private func formatEleDelta(from a: CourseCuePoint, to b: CourseCuePoint, pts: [TrackPoint]) -> String {
        guard let aIdx = draft.courseTrackIndex(for: a),
              let bIdx = draft.courseTrackIndex(for: b),
              let aEle = pts[aIdx].ele, let bEle = pts[bIdx].ele else { return "—" }
        let diff = bEle - aEle
        let sign = diff > 0 ? "+" : (diff < 0 ? "" : "")
        return String(format: "%@%.0f m", sign, diff)
    }
}

// MARK: - CourseEditMapView

/// 앱이 비활성일 때 눌러서 앱을 활성화시킨 클릭인지 알려 주는 클릭 인식기.
/// 창 전환만 하려던 클릭으로 지도가 편집되지 않게 할 때 쓴다.
final class ActivationAwareClickGestureRecognizer: NSClickGestureRecognizer {
    private var mouseDownTimestamp: TimeInterval = .infinity

    override init(target: Any?, action: Selector?) {
        AppActivationClock.start()
        super.init(target: target, action: action)
    }

    required init?(coder: NSCoder) {
        AppActivationClock.start()
        super.init(coder: coder)
    }

    /// 인식한 클릭이 앱 활성화보다 먼저 눌린 클릭인지. 액션 안에서 읽는다.
    var isActivationClick: Bool {
        mouseDownTimestamp <= AppActivationClock.lastActivationUptime
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownTimestamp = event.timestamp
        super.mouseDown(with: event)
    }
}

/// 앱이 마지막으로 활성화된 시각(시스템 가동 시간 기준, `NSEvent.timestamp`와 같은 시계)을 기록한다.
private enum AppActivationClock {
    private(set) static var lastActivationUptime: TimeInterval = 0
    private static var observer: NSObjectProtocol?

    static func start() {
        guard observer == nil else { return }
        // queue 를 nil 로 두어 알림을 보낸 시점에 바로 기록한다.
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { _ in
            lastActivationUptime = ProcessInfo.processInfo.systemUptime
        }
    }
}

struct CourseEditMapView: NSViewRepresentable {
    var draft: ProjectEditorDraft
    @Binding var isCalculating: Bool
    @Binding var searchResults: [KakaoLocalResult]
    @Binding var mapViewRef: MKMapView?
    var selectedCueID: UUID?
    /// 코스 전체 기준(km) 선택 구간. 선으로 긋고, 확정되면 그 구간이 보이게 카메라를 옮긴다.
    var rangeSelection: ChartRangeSelection?
    /// 고정한 지점(코스 누적 거리, km).
    var pinnedDistanceKm: Double? = nil
    /// 값이 바뀔 때마다 카메라를 코스 전체 보기로 되돌린다.
    var zoomResetToken: Int = 0
    /// 고도 그래프와 지도가 함께 쓰는 hover 지점. 거리는 코스 전체 기준(km)이다.
    @Binding var hoverInfo: RouteHoverInfo?
    var mapStyle: MapStyleOption = .standard
    /// 기본 지도 위에 덮을 사용자 지도 파일.
    var tileSource: GarminTileSource? = nil
    /// 선을 흐리게 한 섹션의 불투명도(섹션 ID → 0.1...1). 없는 섹션은 불투명하다.
    var sectionOpacities: [UUID: Double] = [:]
    /// 노면 표시를 켰을 때 흰 점선을 그을 비포장 구간. 인덱스는 `draft.allCourseTrackPoints` 기준이다.
    var unpavedRuns: [CourseSurfaceAnalysis.Run]? = nil
    /// 코스에서 뺀 섹션의 비포장 구간(섹션 ID별). 인덱스는 그 섹션의 `trackPoints` 기준이다. 표시하지 않으면 nil.
    var referenceUnpavedRuns: [UUID: [CourseSurfaceAnalysis.Run]]? = nil
    /// 큐시트 핀을 지도에 그릴지.
    var showsCues: Bool = true
    /// 지도에 까는 이미지 레이어들. 섹션 선과의 위아래는 레이어 목록 순서를 따른다.
    var imageLayers: [CourseImageLayer] = []
    /// 지도에서 직접 조절하는 이미지 레이어. nil이면 조절하지 않는다.
    var selectedImageLayerID: UUID? = nil
    /// 지도에서 이미지 레이어의 자리·크기·회전을 바꿨을 때 호출한다.
    var onImageLayerChange: ((CourseImageLayer) -> Void)? = nil
    var routingProfile: RouteRoutingChoice = .defaultChoice
    /// 클릭 동작을 정하는 편집 도구와 키 상태. 클릭 시점의 스페이스·option 상태를 읽는다.
    var toolState: CourseEditToolState
    /// 도구·커서가 바뀌면 지도를 다시 맞추도록 값으로도 받는다.
    var editTool: CourseEditTool = .selection
    var toolCursor: NSCursor? = nil
    var onSelectCue: (UUID) -> Void
    var onDeselectFocus: () -> Void
    var onSearchInVisibleRect: (MKMapRect) -> Void
    /// 선택 모드에서 경로를 누르면 호출. 인자: 코스 누적 거리(km).
    var onSelectRoute: ((Double) -> Void)? = nil
    /// 블레이드 모드에서 경로를 클릭하면 호출. 인자: 코스 누적 거리(km).
    var onBladeSplit: ((Double) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(draft: draft, isCalculatingBinding: $isCalculating,
                    searchResultsBinding: $searchResults,
                    routingProfile: routingProfile,
                    toolState: toolState,
                    onSelectCue: onSelectCue,
                    onDeselectFocus: onDeselectFocus,
                    onSelectRoute: onSelectRoute,
                    onSearchInVisibleRect: onSearchInVisibleRect)
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) {
        if let hover = map as? HoverMapView {
            hover.onRouteMouseMoved = nil
            hover.onRouteMouseExited = nil
            hover.onMouseButtonChanged = nil
            hover.imageManipulator = nil
        }
        coordinator.imageManipulator.detach()
        coordinator.hoverInfoBinding = nil
        coordinator.removeTooltip()
    }

    func makeNSView(context: Context) -> MKMapView {
        let map = HoverMapView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        let coordinator = context.coordinator
        map.onRouteMouseMoved = { [weak coordinator] map, point in
            coordinator?.handleMouseMoved(in: map, point: point)
        }
        map.onRouteMouseExited = { [weak coordinator] map in
            coordinator?.clearHover(in: map)
        }
        map.onMouseButtonChanged = { [weak coordinator] isDown in
            coordinator?.handleMouseButton(isDown: isDown)
        }
        coordinator.imageManipulator.attach(to: map)
        coordinator.imageManipulator.shouldIgnore = { [weak coordinator] point in
            coordinator?.leavesImageDragToMap(at: point) ?? false
        }
        map.imageManipulator = coordinator.imageManipulator
        map.delegate = context.coordinator
        map.showsScale = true
        let style = AppliedMapStyle(style: mapStyle, isFlat: tileSource != nil)
        applyMapStyle(mapStyle, to: map, flat: style.isFlat)
        context.coordinator.appliedMapStyle = style
        context.coordinator.mapView = map
        DispatchQueue.main.async { mapViewRef = map }

        let rightClick = NSClickGestureRecognizer(target: context.coordinator,
                                                   action: #selector(Coordinator.handleRightClick(_:)))
        rightClick.buttonMask = 2
        map.addGestureRecognizer(rightClick)

        let leftClick = ActivationAwareClickGestureRecognizer(target: context.coordinator,
                                                               action: #selector(Coordinator.handleLeftClick(_:)))
        leftClick.buttonMask = 1
        map.addGestureRecognizer(leftClick)

        // 줌 모드에서 드래그하면 시작 지점을 기준으로 끄는 만큼 확대·축소한다.
        let zoomDrag = NSPanGestureRecognizer(target: context.coordinator,
                                              action: #selector(Coordinator.handleZoomDrag(_:)))
        zoomDrag.buttonMask = 1
        zoomDrag.isEnabled = false
        map.addGestureRecognizer(zoomDrag)
        context.coordinator.zoomDragGesture = zoomDrag

        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        let style = AppliedMapStyle(style: mapStyle, isFlat: tileSource != nil)
        if context.coordinator.appliedMapStyle != style {
            applyMapStyle(mapStyle, to: map, flat: style.isFlat)
            context.coordinator.appliedMapStyle = style
        }
        map.syncMapFileOverlay(tileSource)
        let manipulator = context.coordinator.imageManipulator
        manipulator.onCommit = onImageLayerChange
        map.syncImageLayers(imageLayers, live: manipulator.liveLayer, onPlace: onImageLayerChange)
        manipulator.select(
            onImageLayerChange == nil ? nil : imageLayers.first { $0.id == selectedImageLayerID }
        )
        context.coordinator.draft = draft
        context.coordinator.hoverInfoBinding = $hoverInfo
        context.coordinator.onSelectCue = onSelectCue
        context.coordinator.onDeselectFocus = onDeselectFocus
        context.coordinator.onSelectRoute = onSelectRoute
        context.coordinator.onSearchInVisibleRect = onSearchInVisibleRect
        context.coordinator.routingProfile = routingProfile
        context.coordinator.drawsSurface = unpavedRuns != nil || referenceUnpavedRuns != nil
        context.coordinator.showsCues = showsCues
        context.coordinator.sectionOpacities = sectionOpacities
        context.coordinator.toolState = toolState
        context.coordinator.onBladeSplit = onBladeSplit
        context.coordinator.syncTool(in: map, tool: editTool, cursor: toolCursor)
        context.coordinator.refresh()
        context.coordinator.syncSectionOpacities(in: map)
        context.coordinator.syncSectionSelection(in: map)
        context.coordinator.syncUnpaved(in: map, runs: unpavedRuns)
        context.coordinator.syncReferenceUnpaved(in: map, runs: referenceUnpavedRuns)
        context.coordinator.arrangeLayers(in: map)
        context.coordinator.updateSearchAnnotations(map: map, results: searchResults)
        context.coordinator.syncFocusedCue(in: map, focusedID: selectedCueID)
        context.coordinator.syncRangeSelection(in: map, selection: rangeSelection)
        context.coordinator.syncCameraRange(in: map, selection: rangeSelection)
        context.coordinator.syncPinnedLocation(in: map, distanceKm: pinnedDistanceKm)
        context.coordinator.syncZoomReset(in: map, token: zoomResetToken)
        context.coordinator.syncHoverLocation(in: map, info: hoverInfo)
        promoteRangeEndpointAnnotationViews(in: map)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate {
        var draft: ProjectEditorDraft
        var isCalculatingBinding: Binding<Bool>
        var searchResultsBinding: Binding<[KakaoLocalResult]>
        var onSelectCue: (UUID) -> Void
        var onDeselectFocus: () -> Void
        var onSelectRoute: ((Double) -> Void)?
        var onSearchInVisibleRect: (MKMapRect) -> Void
        var routingProfile: RouteRoutingChoice
        var toolState: CourseEditToolState
        var onBladeSplit: ((Double) -> Void)?
        private var appliedTool: CourseEditTool = .selection
        /// 마지막으로 맞춘 때 hover를 끄는 도구(이동·줌)였는지.
        private var appliedHoverSuppressed = false
        var appliedMapStyle: AppliedMapStyle?
        /// 비포장 점선을 긋는지. 그으면 섹션 선을 모두 더 굵게 긋는다.
        var drawsSurface = false
        var showsCues = true
        var sectionOpacities: [UUID: Double] = [:]
        /// 지도의 선에 마지막으로 입힌 불투명도.
        private var appliedSectionOpacities: [UUID: Double] = [:]
        private var appliedSelectedSectionID: UUID?
        /// `directionPolylines`와 같은 순서의 섹션 ID.
        private var directionSectionIDs: [UUID] = []
        weak var mapView: MKMapView?
        let imageManipulator = CourseImageLayerManipulator()
        private var unpavedOverlay: CourseUnpavedMultiPolyline?
        /// 코스에 넣은 섹션마다 하나씩 얹는 진행 방향 화살표.
        private var directionPolylines: [RouteDirectionPolyline] = []
        private var appliedUnpavedRuns: [CourseSurfaceAnalysis.Run]?
        /// 코스에서 뺀 섹션의 비포장 점선(섹션 ID별). 그 섹션 선 바로 위에 둔다.
        private var referenceUnpavedOverlays: [UUID: CourseUnpavedMultiPolyline] = [:]
        private var appliedReferenceUnpavedRuns: [UUID: [CourseSurfaceAnalysis.Run]]?

        /// 섹션 선 두께. 비포장 점선을 그을 때는 점선이 들어가도록 더 굵게 긋는다.
        private var routeLineWidth: CGFloat { drawsSurface ? 5 : 4 }

        private var draggingIndex: Int?
        private var needsFitOnFirstLoad = true
        private var builtRouteSignature: String = ""
        /// 지금 얹은 RoutePoint 핸들이 어느 섹션의 어떤 경유지인지. 섹션만 바꿔 고르면 핸들만 바꿔 끼운다.
        private var builtHandleSignature: String = ""
        private var builtSearchSignature: String = ""
        /// 코스의 시작점(S)·종료점(F) 핀.
        private var endpointAnnotations: [EndpointAnnotation] = []
        private var lastFocusedCueID: UUID?
        /// 카메라를 맞춰 준 큐. 어노테이션을 다시 만들어도 지우지 않아, 같은 큐로 카메라를 또 옮기지 않는다.
        private var centeredCueID: UUID?
        private var rangePolyline: RangeSelectionPolyline?
        private var rangeEndpointAnnotations: [RangeEndpointAnnotation] = []
        private var lastRangeSignature: String = ""
        private var lastCameraRangeSignature: String = ""
        private var appliedZoomResetToken = 0
        private var hoverAnnotation: HoverAnnotation?
        var hoverInfoBinding: Binding<RouteHoverInfo?>?
        private let tooltip = RouteHoverTooltip()
        /// 지도 위 마우스로 hover 중이면 true. 이때는 말풍선을 마우스 옆에 둔다.
        private var mapMouseHoverActive = false
        /// 코스에 넣은 모든 섹션을 이은 코스 트랙(km는 코스 전체 기준)과 섹션 경계 인덱스.
        /// 마우스가 움직일 때마다 다시 만들지 않도록 경로가 바뀔 때만 갱신한다.
        private var courseTrackPoints: [TrackPoint] = []
        private var courseSectionBreaks: Set<Int> = []
        private let distanceMarkers = DistanceMarkerController()

        init(draft: ProjectEditorDraft, isCalculatingBinding: Binding<Bool>,
             searchResultsBinding: Binding<[KakaoLocalResult]>,
             routingProfile: RouteRoutingChoice,
             toolState: CourseEditToolState,
             onSelectCue: @escaping (UUID) -> Void,
             onDeselectFocus: @escaping () -> Void,
             onSelectRoute: ((Double) -> Void)?,
             onSearchInVisibleRect: @escaping (MKMapRect) -> Void) {
            self.draft = draft
            self.isCalculatingBinding = isCalculatingBinding
            self.searchResultsBinding = searchResultsBinding
            self.routingProfile = routingProfile
            self.toolState = toolState
            self.onSelectCue = onSelectCue
            self.onDeselectFocus = onDeselectFocus
            self.onSelectRoute = onSelectRoute
            self.onSearchInVisibleRect = onSearchInVisibleRect
        }

        // MARK: 맵 갱신

        func refresh() {
            guard let map = mapView else { return }
            // 모든 섹션 형상을 담는다. 고른 섹션은 핸들과 흰 테두리에만 쓰이므로 `builtHandleSignature`와 `appliedSelectedSectionID`에 따로 둔다.
            let routeSig = draft.sections.map { section in
                let legs = section.legs.map { leg in
                    let first = leg.trackPoints.first
                    let last = leg.trackPoints.last
                    // 경사도 색은 고도에 따라 달라지므로 고도 채우기 뒤에도 다시 그리게 한다.
                    let hasEle = first?.ele != nil && last?.ele != nil
                    return "\(leg.kind.rawValue):\(leg.trackPoints.count):\(first?.lat ?? 0),\(first?.lon ?? 0):\(last?.lat ?? 0),\(last?.lon ?? 0):\(hasEle)"
                }.joined(separator: ",")
                return "\(section.id):\(section.colorHex ?? ""):\(section.colorMode.rawValue):\(section.isHidden):\(section.isCourse):\(legs)"
            }.joined(separator: "|") + "#surface=\(drawsSurface)"
            let cueSig = !showsCues ? "hidden" : draft.allCourseCuePoints.map { "\($0.id):\($0.lat),\($0.lon),\($0.pointType),\($0.name)" }.joined(separator: "|")
            let sig = routeSig + "##" + cueSig
            guard sig != builtRouteSignature else {
                syncRoutePointHandles(in: map)
                return
            }
            builtRouteSignature = sig
            // 선을 새로 얹으면 렌더러가 지금의 불투명도로 만들어진다.
            appliedSectionOpacities = sectionOpacities
            rebuildCourseTrack()
            syncCourseEndpoints(in: map)
            distanceMarkers.setTrack(courseTrackPoints, in: map)

            // 사용자 지도 파일 오버레이는 경로와 상관없으므로 남겨 둔다.
            map.removeOverlays(map.routeOverlays)
            unpavedOverlay = nil
            appliedUnpavedRuns = nil
            referenceUnpavedOverlays = [:]
            appliedReferenceUnpavedRuns = nil
            map.removeAnnotations(map.annotations.compactMap { $0 as? CuePointAnnotation })
            // 경로를 다시 그릴 때는 핸들도 늘 새로 얹는다. 끌다 만 핸들이 제자리로 돌아오게 한다.
            builtHandleSignature = ""
            syncRoutePointHandles(in: map)
            // 위아래 순서는 그린 뒤 `arrangeLayers`가 레이어 목록 순서대로 맞춘다.
            // 코스에 넣은 섹션은 테두리를 두른 실선, 코스에서 뺀 섹션은 테두리 없는 실선이다.
            // 고른 섹션은 어느 쪽이든 흰 테두리를 두르므로 테두리 선은 모든 섹션에 깔아 둔다.
            appliedSelectedSectionID = draft.highlightedSectionID
            for section in draft.sections where !section.isHidden {
                let color = SectionPalette.nsColor(section.colorHex)
                do {
                    let casingCoords = section.legs.flatMap { leg in
                        leg.trackPoints.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                    }
                    if casingCoords.count >= 2 {
                        let casing = RouteCasingPolyline(coordinates: casingCoords, count: casingCoords.count)
                        casing.sectionID = section.id
                        casing.drawsWhenUnselected = section.isCourse
                        // 경사도 방식은 선 색이 여럿이라 무채색으로 두른다.
                        casing.color = section.colorMode == .grade
                            ? NSColor(white: 0.2, alpha: 1)
                            : RouteCasingPolyline.color(for: color)
                        map.addOverlay(casing, level: .aboveRoads)
                    }
                }
                for leg in section.legs {
                    guard leg.trackPoints.count >= 2 else { continue }
                    let coords = leg.trackPoints.map {
                        CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
                    }
                    if section.isCourse, section.colorMode == .grade {
                        // 구간(leg)마다 경사도 구간을 나눠 그 경사 색으로 긋는다. 직선 구간의 점선은 그대로다.
                        let points = leg.trackPoints.map {
                            TrackPoint(lat: $0.lat, lon: $0.lon, ele: $0.ele, time: nil, cumKm: $0.cumKm)
                        }
                        for run in RouteGradeColoring.runs(for: points) {
                            let runCoords = Array(coords[run.startIndex...run.endIndex])
                            let polyline = CourseLegPolyline(coordinates: runCoords, count: runCoords.count)
                            polyline.kind = leg.kind
                            polyline.color = run.band.color
                            polyline.sectionID = section.id
                            map.addOverlay(polyline, level: .aboveRoads)
                        }
                        continue
                    }
                    let polyline = CourseLegPolyline(coordinates: coords, count: coords.count)
                    polyline.kind = leg.kind
                    polyline.color = color
                    polyline.sectionID = section.id
                    map.addOverlay(polyline, level: .aboveRoads)
                }
            }
            // 진행 방향 화살표. 섹션마다 구간(leg)을 이어 한 줄로 만들어 그 섹션 선 바로 위에 둔다.
            // 코스에서 뺀 섹션에는 긋지 않는다.
            directionPolylines = []
            directionSectionIDs = []
            for section in draft.sections where !section.isHidden && section.isCourse {
                let coords = section.legs.flatMap { leg in
                    leg.trackPoints.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                }
                guard coords.count >= 2 else { continue }
                let direction = RouteDirectionPolyline.make(coords)
                direction.sectionIndex = directionPolylines.count
                directionPolylines.append(direction)
                directionSectionIDs.append(section.id)
            }
            map.addOverlays(directionPolylines, level: .aboveRoads)
            // 큐는 코스에 넣은 모든 섹션의 것을 보여 준다.
            if showsCues {
                for cue in draft.allCourseCuePoints where cue.lat != 0 || cue.lon != 0 {
                    map.addAnnotation(CuePointAnnotation(cue: cue))
                }
            }

            // refresh로 cue annotation을 새로 만들었으니, 선택 동기화 트리거
            lastFocusedCueID = nil
            // range overlay와 고정 지점은 각 sync가 새 경로 기준으로 다시 만든다.
            lastRangeSignature = ""
            lastPinnedSignature = ""
            // hover 지점은 다음 sync에서 새 경로 기준으로 다시 놓는다.
            if let hoverAnnotation { map.removeAnnotation(hoverAnnotation) }
            hoverAnnotation = nil

            // 처음 열 때 이미 있는 경로에만 화면을 맞춘다. 빈 코스에서 찍은 첫 지점에 맞추면
            // 점 하나짜리 영역으로 최대 배율까지 확대되어 다음 지점을 찍을 수 없다.
            if needsFitOnFirstLoad {
                needsFitOnFirstLoad = false
                if draft.sections.contains(where: { !$0.isHidden && !$0.routePoints.isEmpty }) {
                    fitMap(map: map)
                }
            }
        }

        /// RoutePoint 핸들은 고른 섹션에만 표시한다. 가렸거나 선택을 푼 섹션은 핸들도 그리지 않는다.
        /// 고른 섹션이나 그 경유지가 바뀌었을 때만 핸들을 바꿔 끼운다.
        private func syncRoutePointHandles(in map: MKMapView) {
            let points = draft.isSelectedSectionEditLocked ? [] : draft.routePoints
            let signature = "\(draft.selectedSectionID)#" + points.map { "\($0.id):\($0.lat),\($0.lon)" }.joined(separator: "|")
            guard signature != builtHandleSignature else { return }
            builtHandleSignature = signature
            map.removeAnnotations(map.annotations.compactMap { $0 as? RoutePointAnnotation })
            for (i, rp) in points.enumerated() {
                map.addAnnotation(RoutePointAnnotation(routePoint: rp, index: i))
            }
        }

        // MARK: 레이어 순서

        /// 이미지와 섹션 선(그 섹션의 테두리·진행 화살표 포함)을 레이어 목록 순서대로 쌓는다.
        /// 목록 앞쪽이 위에 오되 고른 섹션은 늘 맨 위에 오고, 모두 지도 파일 바로 위에 놓인다. 코스의 비포장·구간 선택 같은 표시는 그 위에 남는다.
        /// 이미 순서가 맞으면 아무것도 하지 않는다.
        func arrangeLayers(in map: MKMapView) {
            let level = map.overlays(in: .aboveRoads)
            var images: [UUID: MKOverlay] = [:]
            var lines: [UUID: [MKOverlay]] = [:]
            var casings: [UUID: MKOverlay] = [:]
            for overlay in level {
                if let image = overlay as? CourseImageOverlay {
                    images[image.layer.id] = image
                } else if let line = overlay as? CourseLegPolyline, let id = line.sectionID {
                    lines[id, default: []].append(line)
                } else if let casing = overlay as? RouteCasingPolyline, let id = casing.sectionID {
                    casings[id] = casing
                }
            }
            for direction in directionPolylines where directionSectionIDs.indices.contains(direction.sectionIndex) {
                lines[directionSectionIDs[direction.sectionIndex], default: []].append(direction)
            }

            var desired: [MKOverlay] = []
            // 고른 섹션은 목록 순서와 상관없이 맨 위에 쌓는다.
            let selectedID = draft.highlightedSectionID
            let stackOrder = draft.layerIDs.reversed().filter { $0 != selectedID } + (selectedID.map { [$0] } ?? [])
            for id in stackOrder {
                if let image = images[id] { desired.append(image) }
                if let casing = casings[id] { desired.append(casing) }
                desired.append(contentsOf: lines[id] ?? [])
                if let unpaved = referenceUnpavedOverlays[id] { desired.append(unpaved) }
            }
            let managed = level.filter { overlay in
                if overlay is CourseImageOverlay || overlay is CourseLegPolyline { return true }
                if overlay is RouteCasingPolyline { return true }
                if let unpaved = overlay as? CourseUnpavedMultiPolyline { return unpaved.sectionID != nil }
                return overlay is RouteDirectionPolyline
            }
            guard !managed.elementsEqual(desired, by: { $0 === $1 }) else { return }

            map.removeOverlays(desired)
            let base = map.mapUnderlayCount
            for (offset, overlay) in desired.enumerated() {
                map.insertOverlay(overlay, at: base + offset, level: .aboveRoads)
            }
        }

        /// 이미지 위에서 눌렀어도 지도에 넘겨야 하는 경우. RoutePoint 끌기, 화면 이동(이동 도구·스페이스), 줌 드래그가 먼저다.
        func leavesImageDragToMap(at point: CGPoint) -> Bool {
            guard let map = mapView else { return false }
            if toolState.isPanActive || toolState.tool == .zoom { return true }
            return toolState.tool.allowsRoutePointDrag && hitsRoutePoint(point, in: map)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            imageManipulator.refreshHandles()
            distanceMarkers.update(in: mapView)
        }

        // MARK: 비포장 표시

        /// 비포장 구간의 흰 점선을 코스 선 위에 긋는다. 노면 표시를 껐으면(runs가 nil) 걷어 낸다.
        /// 섹션이 바뀌는 곳에서는 점선을 끊는다.
        func syncUnpaved(in map: MKMapView, runs: [CourseSurfaceAnalysis.Run]?) {
            guard runs != appliedUnpavedRuns else { return }
            appliedUnpavedRuns = runs
            if let unpavedOverlay {
                map.removeOverlay(unpavedOverlay)
                self.unpavedOverlay = nil
            }
            guard let runs, !runs.isEmpty else { return }
            var breaks = Set<Int>()
            var end = -1
            for points in draft.allCourseSectionTrackPoints {
                end += points.count
                breaks.insert(end)
            }
            guard let overlay = CourseUnpavedMultiPolyline.make(
                runs: runs,
                trackPoints: draft.allCourseTrackPoints,
                breakAfter: breaks
            ) else { return }
            // 레이어(이미지·섹션 선·화살표)보다 위, 구간 선택 선보다 아래에 둔다.
            if let range = rangePolyline {
                map.insertOverlay(overlay, below: range)
            } else {
                map.addOverlay(overlay, level: .aboveRoads)
            }
            unpavedOverlay = overlay
        }

        /// 코스에서 뺀 섹션의 비포장 점선을 바꿔 얹는다. 위아래 순서는 `arrangeLayers`가 맞춘다.
        func syncReferenceUnpaved(in map: MKMapView, runs: [UUID: [CourseSurfaceAnalysis.Run]]?) {
            guard runs != appliedReferenceUnpavedRuns else { return }
            appliedReferenceUnpavedRuns = runs
            map.removeOverlays(Array(referenceUnpavedOverlays.values))
            referenceUnpavedOverlays = [:]
            let tracks = draft.referenceTrackPoints
            for (id, sectionRuns) in runs ?? [:] {
                guard let points = tracks[id], let overlay = CourseUnpavedMultiPolyline.make(
                    runs: sectionRuns, trackPoints: points, breakAfter: []
                ) else { continue }
                overlay.sectionID = id
                referenceUnpavedOverlays[id] = overlay
                map.addOverlay(overlay, level: .aboveRoads)
            }
        }

        // MARK: 검색 결과 어노테이션

        func updateSearchAnnotations(map: MKMapView, results: [KakaoLocalResult]) {
            let sig = results.map(\.id).joined(separator: ",")
            guard sig != builtSearchSignature else { return }
            builtSearchSignature = sig

            let existing = map.annotations.compactMap { $0 as? SearchResultAnnotation }
            map.removeAnnotations(existing)
            for r in results {
                map.addAnnotation(SearchResultAnnotation(result: r))
            }
        }

        // MARK: 큐 포커스 동기화

        func syncFocusedCue(in map: MKMapView, focusedID: UUID?) {
            let cueAnns = map.annotations.compactMap { $0 as? CuePointAnnotation }
            guard let id = focusedID,
                  let annotation = cueAnns.first(where: { $0.cue.id == id }) else {
                if let selected = map.selectedAnnotations.first as? CuePointAnnotation {
                    map.deselectAnnotation(selected, animated: false)
                }
                lastFocusedCueID = nil
                centeredCueID = nil
                return
            }
            let alreadySelected = (map.selectedAnnotations.first as? CuePointAnnotation)?.cue.id == id
            if lastFocusedCueID == id, alreadySelected { return }
            lastFocusedCueID = id

            // 어노테이션을 다시 만든 뒤 같은 큐의 선택 표시만 되살릴 때는 카메라를 옮기지 않는다.
            let isNewFocus = centeredCueID != id
            centeredCueID = id
            if isNewFocus {
                // 화면 밖이거나 가장자리면 중심을 이동 (10% 인셋)
                let mapPoint = MKMapPoint(annotation.coordinate)
                let rect = map.visibleMapRect
                let inset = rect.insetBy(dx: rect.size.width * 0.1, dy: rect.size.height * 0.1)
                if !inset.contains(mapPoint) {
                    map.setCenter(annotation.coordinate, animated: true)
                }
            }
            map.selectAnnotation(annotation, animated: isNewFocus)
        }

        // MARK: 드래그 구간 동기화

        func syncRangeSelection(in map: MKMapView, selection: ChartRangeSelection?) {
            let sig: String = {
                guard let s = selection, s.lengthKm > 0 else { return "" }
                return String(format: "%.6f|%.6f|%d", s.lowerKm, s.upperKm, s.isDragging ? 1 : 0)
            }()
            guard sig != lastRangeSignature else { return }
            lastRangeSignature = sig

            if let line = rangePolyline { map.removeOverlay(line) }
            rangePolyline = nil
            if !rangeEndpointAnnotations.isEmpty {
                map.removeAnnotations(rangeEndpointAnnotations)
                rangeEndpointAnnotations = []
            }

            guard let selection, selection.lengthKm > 0 else { return }

            // 구간은 코스 전체 기준이라 선택한 섹션 밖에 걸쳐 있어도 그린다.
            let allPts = courseTrackPoints
            guard allPts.count >= 2 else { return }

            let rangePts = trackPointsInRange(allPts, range: selection)
            guard rangePts.count >= 2 else { return }
            let coords = rangePts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            let line = RangeSelectionPolyline(coordinates: coords, count: coords.count)
            map.addOverlay(line, level: .aboveRoads)
            rangePolyline = line

            let lo = selection.lowerKm
            let hi = selection.upperKm
            let startInfo = routeHoverInfo(trackPoints: allPts, nearestToDistanceKm: lo)
            let endInfo = routeHoverInfo(trackPoints: allPts, nearestToDistanceKm: hi)
            var anns: [RangeEndpointAnnotation] = []
            if let s = startInfo {
                anns.append(RangeEndpointAnnotation(
                    kind: .start, lat: s.lat, lon: s.lon,
                    distanceKm: lo, elevationMeters: s.elevationMeters
                ))
            }
            if let e = endInfo {
                anns.append(RangeEndpointAnnotation(
                    kind: .end, lat: e.lat, lon: e.lon,
                    distanceKm: hi, elevationMeters: e.elevationMeters
                ))
            }
            map.addAnnotations(anns)
            rangeEndpointAnnotations = anns
            promoteRangeEndpointAnnotationViews(in: map)
        }

        func syncZoomReset(in map: MKMapView, token: Int) {
            guard token != appliedZoomResetToken else { return }
            appliedZoomResetToken = token
            fitMap(map: map)
        }

        // MARK: 고정 지점

        private var pinnedAnnotation: PinnedLocationAnnotation?
        private var lastPinnedSignature = ""
        private var lastRevealedPinnedKm: Double?

        /// 고정한 지점에 핀을 놓는다. 새로 고정했을 때만 그 지점이 보이게 지도를 옮긴다.
        func syncPinnedLocation(in map: MKMapView, distanceKm: Double?) {
            let sig: String = distanceKm.map { String(format: "%.6f", $0) } ?? ""
            guard sig != lastPinnedSignature else { return }
            lastPinnedSignature = sig

            if let existing = pinnedAnnotation {
                map.removeAnnotation(existing)
                pinnedAnnotation = nil
            }

            let shouldReveal = distanceKm != lastRevealedPinnedKm
            lastRevealedPinnedKm = distanceKm

            guard let km = distanceKm,
                  let info = routeHoverInfo(trackPoints: courseTrackPoints, nearestToDistanceKm: km) else { return }

            let annotation = PinnedLocationAnnotation(
                lat: info.lat, lon: info.lon,
                distanceKm: info.distanceKm,
                elevationMeters: info.elevationMeters
            )
            map.addAnnotation(annotation)
            pinnedAnnotation = annotation
            if shouldReveal {
                revealCoordinateIfNeeded(annotation.coordinate, in: map)
            }
        }

        /// 코스 전체 기준 선택 구간이 새로 확정되면 그 구간이 보이도록 카메라를 이동한다.
        func syncCameraRange(in map: MKMapView, selection: ChartRangeSelection?) {
            guard let selection, !selection.isDragging, selection.lengthKm > 0 else {
                lastCameraRangeSignature = ""
                return
            }
            let sig = String(format: "%.6f|%.6f", selection.lowerKm, selection.upperKm)
            guard sig != lastCameraRangeSignature else { return }
            lastCameraRangeSignature = sig

            let rangePts = trackPointsInRange(courseTrackPoints, range: selection)
            guard rangePts.count >= 2 else { return }
            var rect = MKMapRect.null
            for pt in rangePts {
                let p = MKMapPoint(CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lon))
                rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
            }
            fitMapCamera(map, to: rect)
        }

        // MARK: 호버 위치 동기화

        func syncHoverLocation(in map: MKMapView, info: RouteHoverInfo?) {
            guard let info else {
                mapMouseHoverActive = false
                removeHoverDot(in: map)
                tooltip.hide()
                return
            }
            updateHoverDot(in: map, info: info)
            // 고도 그래프에서 hover하면 경로 위 지점 옆에 말풍선을 띄운다.
            if !mapMouseHoverActive {
                tooltip.show(in: map, atRoutePointOf: info)
            }
        }

        /// 지도 위 마우스가 경로 가까이 오면 그 지점을 잡아 고도 그래프와 함께 표시한다.
        func handleMouseMoved(in map: HoverMapView, point: CGPoint) {
            // 이동·줌 도구는 화면만 다루므로 경로 위 지점을 잡지 않는다.
            if toolState.suppressesRouteInteraction {
                clearHover(in: map)
                return
            }
            // 경로 모드는 경로에 붙지 않으므로 경로 위 지점도 잡지 않는다.
            if appliedTool == .route {
                clearHover(in: map)
                // 경로를 이을 수 없는 상태면 포인터 옆에 까닭을 적는다.
                if let caption = routeBlockCaption, !toolState.isPanActive {
                    tooltip.show(in: map, at: point, caption: caption)
                }
                return
            }
            guard courseTrackPoints.count >= 2,
                  let projection = nearestProjectionOnMap(
                      map, pts: courseTrackPoints, to: point, breakAfter: courseSectionBreaks
                  ),
                  projection.screenDistance <= Self.hoverHitThreshold,
                  let info = routeHoverInfo(
                      trackPoints: courseTrackPoints,
                      segmentStartIndex: projection.segmentStartIndex,
                      fraction: projection.fraction
                  ) else {
                clearHover(in: map)
                return
            }
            mapMouseHoverActive = true
            hoverInfoBinding?.wrappedValue = info
            updateHoverDot(in: map, info: info)
            tooltip.show(in: map, at: point, info: info)
        }

        /// 경로 도구로 지도를 편집할 수 없는 까닭. 편집할 수 있으면 nil.
        private var routeBlockCaption: String? {
            if draft.isSectionSelectionCleared { return "레이어를 선택해야 사용 가능합니다" }
            if draft.isSelectedSectionHidden { return "가린 레이어는 편집할 수 없습니다" }
            return nil
        }

        func clearHover(in map: MKMapView) {
            let wasMapHover = mapMouseHoverActive
            mapMouseHoverActive = false
            // 경로에서 먼 곳을 지나는 동안 매번 nil을 써서 화면을 다시 그리지 않게 한다.
            if wasMapHover || hoverAnnotation != nil {
                hoverInfoBinding?.wrappedValue = nil
            }
            removeHoverDot(in: map)
            tooltip.hide()
        }

        func removeTooltip() {
            tooltip.remove()
        }

        private static let hoverHitThreshold: CGFloat = 10

        private func updateHoverDot(in map: MKMapView, info: RouteHoverInfo) {
            let coord = CLLocationCoordinate2D(latitude: info.lat, longitude: info.lon)
            if let existing = hoverAnnotation {
                existing.coordinate = coord
            } else {
                let annotation = HoverAnnotation()
                annotation.coordinate = coord
                map.addAnnotation(annotation)
                hoverAnnotation = annotation
            }
        }

        private func removeHoverDot(in map: MKMapView) {
            if let existing = hoverAnnotation {
                map.removeAnnotation(existing)
                hoverAnnotation = nil
            }
        }

        private func rebuildCourseTrack() {
            let sections = draft.allCourseSectionTrackPoints
            courseTrackPoints = sections.flatMap { $0 }
            var breaks = Set<Int>()
            var end = -1
            for points in sections.dropLast() {
                end += points.count
                breaks.insert(end)
            }
            courseSectionBreaks = breaks
        }

        /// 코스에 넣은 섹션을 이은 경로의 처음과 끝에 S·F 핀을 놓는다. 자리가 그대로면 건드리지 않는다.
        private func syncCourseEndpoints(in map: MKMapView) {
            var points: [TrackPoint] = []
            if courseTrackPoints.count >= 2, let first = courseTrackPoints.first, let last = courseTrackPoints.last {
                points = [first, last]
            }
            let isUnchanged = points.count == endpointAnnotations.count
                && zip(points, endpointAnnotations).allSatisfy {
                    $0.lat == $1.coordinate.latitude && $0.lon == $1.coordinate.longitude
                }
            guard !isUnchanged else { return }
            map.removeAnnotations(endpointAnnotations)
            endpointAnnotations = zip([EndpointAnnotation.Kind.start, .end], points).map {
                EndpointAnnotation(kind: $0, point: $1)
            }
            map.addAnnotations(endpointAnnotations)
        }

        private func fitMap(map: MKMapView) {
            // 보이는 모든 섹션의 점을 포함하는 rect로 fit.
            let visibleSections = draft.sections.filter { !$0.isHidden }
            let allCoords: [CLLocationCoordinate2D] = {
                let segPts = visibleSections.flatMap { section in
                    section.legs.flatMap(\.trackPoints)
                }
                if !segPts.isEmpty {
                    return segPts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                }
                return visibleSections.flatMap(\.routePoints).map {
                    CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
                }
            }()
            guard !allCoords.isEmpty else { return }

            var rect = MKMapRect.null
            for coord in allCoords {
                let mp = MKMapPoint(coord)
                rect = rect.union(MKMapRect(x: mp.x, y: mp.y, width: 0, height: 0))
            }
            // 점이 하나뿐이면 맞출 범위가 없으므로 배율은 그대로 두고 그 점이 보이게만 옮긴다.
            guard rect.width > 0 || rect.height > 0 else {
                if !map.visibleMapRect.contains(rect.origin) {
                    map.setCenter(rect.origin.coordinate, animated: true)
                }
                return
            }
            let padded = rect.insetBy(dx: -rect.width * 0.15, dy: -rect.height * 0.15)
            if map.frame.size == .zero {
                DispatchQueue.main.async { map.setVisibleMapRect(padded, animated: true) }
            } else {
                map.setVisibleMapRect(padded, animated: true)
            }
        }

        // MARK: 편집 도구

        /// 도구가 바뀌면 커서·RoutePoint 드래그 가능 여부·hover 표시를 맞춘다.
        func syncTool(in map: MKMapView, tool: CourseEditTool, cursor: NSCursor?) {
            if let hover = map as? HoverMapView {
                toolState.registerCursorHost(hover)
                hover.setToolCursor(cursor)
            }
            // 줌 모드의 드래그는 확대·축소에 쓰므로 지도를 끌어 옮기지 않는다. 스페이스를 누르면 다시 옮긴다.
            let zoomDrags = tool == .zoom && !toolState.isPanActive
            if map.isScrollEnabled == zoomDrags { map.isScrollEnabled = !zoomDrags }
            if zoomDragGesture?.isEnabled != zoomDrags {
                zoomDragGesture?.isEnabled = zoomDrags
                if !zoomDrags { zoomDragStart = nil }
            }
            // 이동·줌 도구로 바뀌면(스페이스를 누른 때도) 떠 있던 hover 지점과 말풍선을 걷는다.
            let suppressed = toolState.suppressesRouteInteraction
            if suppressed, !appliedHoverSuppressed { clearHover(in: map) }
            appliedHoverSuppressed = suppressed
            guard tool != appliedTool else { return }
            // 경로 도구의 사용 불가 안내는 다른 도구로 바꾸면 지운다.
            if appliedTool == .route { tooltip.hide() }
            appliedTool = tool
            for ann in map.annotations.compactMap({ $0 as? RoutePointAnnotation }) {
                map.view(for: ann)?.isDraggable = tool.allowsRoutePointDrag
            }
            if tool == .route {
                clearHover(in: map)
            }
        }

        weak var zoomDragGesture: NSPanGestureRecognizer?
        /// 줌 드래그를 시작할 때의 화면 범위와 기준 지점(시작 지점의 지도 좌표).
        private var zoomDragStart: (rect: MKMapRect, anchor: MKMapPoint)?
        /// 이만큼(pt) 오른쪽이나 위로 끌면 배율이 두 배가 된다.
        private static let zoomDragPointsPerDoubling: CGFloat = 120

        /// 줌 모드 드래그: 시작 지점을 고정한 채 오른쪽·위로 끌수록 확대, 왼쪽·아래로 끌수록 축소한다.
        /// option을 누르고 있으면 방향이 반대다.
        @objc func handleZoomDrag(_ gesture: NSPanGestureRecognizer) {
            guard let map = mapView else { return }
            switch gesture.state {
            case .began:
                let translation = gesture.translation(in: map)
                let location = gesture.location(in: map)
                let startPoint = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                zoomDragStart = (
                    rect: map.visibleMapRect,
                    anchor: MKMapPoint(map.convert(startPoint, toCoordinateFrom: map))
                )
                applyZoomDrag(gesture, in: map)
            case .changed:
                applyZoomDrag(gesture, in: map)
            default:
                zoomDragStart = nil
            }
        }

        private func applyZoomDrag(_ gesture: NSPanGestureRecognizer, in map: MKMapView) {
            guard let (rect, anchor) = zoomDragStart, rect.width > 0, rect.height > 0 else { return }
            let translation = gesture.translation(in: map)
            // 위로 끈 만큼도 확대로 친다. 뷰 좌표가 뒤집혀 있으면 위쪽이 -y다.
            let up = map.isFlipped ? -translation.y : translation.y
            var dx = translation.x + up
            if toolState.isOptionDown { dx = -dx }
            // 확대할수록 보이는 범위가 줄어든다.
            let sizeFactor = pow(2, -Double(dx / Self.zoomDragPointsPerDoubling))
            // 시작 지점이 화면에서 같은 자리에 머물도록 범위를 그 지점 기준으로 줄이고 늘린다.
            let fx = (anchor.x - rect.minX) / rect.width
            let fy = (anchor.y - rect.minY) / rect.height
            let width = rect.width * sizeFactor
            let height = rect.height * sizeFactor
            map.setVisibleMapRect(
                MKMapRect(x: anchor.x - fx * width, y: anchor.y - fy * height, width: width, height: height),
                animated: false
            )
        }

        func handleMouseButton(isDown: Bool) {
            toolState.isPanning = isDown && toolState.isPanActive
        }

        /// 지도 중심과 클릭 지점의 가운데를 새 중심으로 삼아 한 단계(2배) 확대·축소한다.
        private func zoomMap(_ map: MKMapView, at point: CGPoint, zoomIn: Bool) {
            let rect = map.visibleMapRect
            let click = MKMapPoint(map.convert(point, toCoordinateFrom: map))
            let centerX = (rect.midX + click.x) / 2
            let centerY = (rect.midY + click.y) / 2
            let factor = zoomIn ? 0.5 : 2.0
            let width = rect.width * factor
            let height = rect.height * factor
            map.setVisibleMapRect(
                MKMapRect(x: centerX - width / 2, y: centerY - height / 2, width: width, height: height),
                animated: true
            )
        }

        /// 클릭 지점에서 가장 가까운 코스 위 지점의 코스 누적 거리(km). 경로에서 멀면 nil.
        private func courseDistanceKm(at point: CGPoint, in map: MKMapView) -> Double? {
            guard courseTrackPoints.count >= 2,
                  let projection = nearestProjectionOnMap(
                      map, pts: courseTrackPoints, to: point, breakAfter: courseSectionBreaks
                  ),
                  projection.screenDistance <= Self.hoverHitThreshold,
                  let info = routeHoverInfo(
                      trackPoints: courseTrackPoints,
                      segmentStartIndex: projection.segmentStartIndex,
                      fraction: projection.fraction
                  ) else { return nil }
            return info.distanceKm
        }

        // MARK: 클릭 핸들러

        @objc func handleLeftClick(_ gesture: NSClickGestureRecognizer) {
            guard let map = mapView else { return }
            // 다른 앱에서 넘어오며 누른 클릭은 창 전환용이므로 지도를 편집하지 않는다.
            if (gesture as? ActivationAwareClickGestureRecognizer)?.isActivationClick == true { return }
            // 이동 도구를 골랐거나 스페이스를 누르고 있으면 화면 이동만 한다.
            guard toolState.acceptsToolClicks else { return }
            let pt = gesture.location(in: map)

            switch toolState.tool {
            case .zoom:
                zoomMap(map, at: pt, zoomIn: !toolState.isOptionDown)
            case .blade:
                guard let km = courseDistanceKm(at: pt, in: map) else { return }
                onBladeSplit?(km)
            case .selection:
                handleSelectionClick(at: pt, in: map)
            case .route:
                handleRouteClick(at: pt, in: map)
            case .pan:
                break
            }
        }

        /// RoutePoint 핸들 위 클릭인지. 경로 도구에서는 핸들을 MKMapView가 드래그로 처리하므로 클릭을 무시한다.
        private func hitsRoutePoint(_ pt: CGPoint, in map: MKMapView) -> Bool {
            let hitRadius: CGFloat = 20
            return map.annotations.compactMap({ $0 as? RoutePointAnnotation }).contains { ann in
                let annPt = map.convert(ann.coordinate, toPointTo: map)
                return abs(annPt.x - pt.x) < hitRadius && abs(annPt.y - pt.y) < hitRadius
            }
        }

        /// 선택 모드: 큐·검색 결과 위 클릭은 그쪽에 맡기고, 경로 위 클릭은 그 섹션을 고른다(이미 고른 섹션이면 지점을 고정한다).
        /// 빈 곳을 클릭하면 큐·구간·고정 지점·레이어 선택을 모두 푼다(경로를 만들지 않는다).
        private func handleSelectionClick(at pt: CGPoint, in map: MKMapView) {
            let hitRadius: CGFloat = 20

            // CuePoint annotation 위 클릭 → 선택만 (RoutePoint 추가 안 함)
            for ann in map.annotations.compactMap({ $0 as? CuePointAnnotation }) {
                let annPt = map.convert(ann.coordinate, toPointTo: map)
                if abs(annPt.x - pt.x) < hitRadius && abs(annPt.y - pt.y) < hitRadius {
                    onSelectCue(ann.cue.id)
                    return
                }
            }

            // 검색 결과 핀 위 클릭도 무시 (MKMapView 콜아웃이 처리)
            for ann in map.annotations.compactMap({ $0 as? SearchResultAnnotation }) {
                let annPt = map.convert(ann.coordinate, toPointTo: map)
                if abs(annPt.x - pt.x) < hitRadius && abs(annPt.y - pt.y) < hitRadius { return }
            }

            // 경로(트랙) 위 클릭 → 그 섹션을 고르고, 이미 고른 섹션이면 지점을 고정한다 (RoutePoint 추가하지 않음).
            // 선택하지 않은 섹션의 경로도 누를 수 있게 코스에 넣은 모든 섹션에서 찾는다.
            if let onSelectRoute, let courseKm = courseDistanceKm(at: pt, in: map) {
                onSelectRoute(courseKm)
                return
            }

            // 빈 영역 → 큐·구간·고정 지점·레이어 선택 해제
            onDeselectFocus()
        }

        /// 경로 모드: 경로에 붙지 않고 클릭한 자리에 RoutePoint를 더해 경로를 잇는다.
        private func handleRouteClick(at pt: CGPoint, in map: MKMapView) {
            // 가렸거나 선택을 푼 섹션은 맵에서 편집하지 않는다.
            guard !draft.isSelectedSectionEditLocked else {
                NSSound.beep()
                return
            }
            if hitsRoutePoint(pt, in: map) { return }

            let coord = map.convert(pt, toCoordinateFrom: map)
            // 선택 해제는 선택 모드에서만 한다. 여기서 풀면 경로를 이을 레이어 선택까지 풀린다.

            let newRP = CourseRoutePoint(lat: coord.latitude, lon: coord.longitude)
            let prevCount = draft.routePoints.count

            if prevCount == 0 {
                draft.appendRoutePoint(newRP)
                builtRouteSignature = ""; refresh()
                return
            }

            let prev = draft.routePoints[prevCount - 1]
            let profile = routingProfile
            let sectionID = draft.selectedSectionID
            isCalculatingBinding.wrappedValue = true
            Task {
                let seg = await CourseRouter.route(from: prev, to: newRP, profile: profile)
                await MainActor.run {
                    guard draft.selectedSectionID == sectionID else {
                        isCalculatingBinding.wrappedValue = false
                        return
                    }
                    guard draft.routePoints.count == prevCount,
                          draft.routePoints.last?.id == prev.id else {
                        isCalculatingBinding.wrappedValue = false
                        return
                    }
                    draft.appendRoutePoint(newRP, segment: seg)
                    isCalculatingBinding.wrappedValue = false
                    builtRouteSignature = ""; refresh()
                }
            }
        }

        @objc func handleRightClick(_ gesture: NSClickGestureRecognizer) {
            guard let map = mapView else { return }
            let pt = gesture.location(in: map)
            let coord = map.convert(pt, toCoordinateFrom: map)

            // 경로 도구에서 RoutePoint 위 우클릭 → 삭제 메뉴. 다른 도구에서는 일반 메뉴를 띄운다.
            let hitRadius: CGFloat = 20
            if toolState.activeTool == .route {
                for ann in map.annotations.compactMap({ $0 as? RoutePointAnnotation }) {
                    let annPt = map.convert(ann.coordinate, toPointTo: map)
                    if abs(annPt.x - pt.x) < hitRadius && abs(annPt.y - pt.y) < hitRadius {
                        showDeleteMenu(for: ann, in: map)
                        return
                    }
                }
            }

            // 이동·줌 도구에서는 경로를 고치는 항목(RoutePoint 추가·섹션 분할·큐시트 추가)을 빼고 띄운다.
            let onRoute = toolState.suppressesRouteInteraction ? nil : nearestRoutePoint(at: pt, in: map)

            showContextMenu(coord: coord, onRoute: onRoute, in: map)
        }

        /// 우클릭한 자리에 걸린 경로 위 지점과 그 섹션. 경로 hover와 같은 화면 거리 안일 때만 잡는다.
        /// 선택한 섹션이 아니어도, 선택을 풀었어도 찾는다. 가린 섹션에는 스냅하지 않는다.
        /// 거리가 같으면 선택한 섹션을 고른다.
        private func nearestRoutePoint(at point: CGPoint, in map: MKMapView) -> CueMenuInfo? {
            let selectedID = draft.highlightedSectionID
            let candidates = draft.sections.filter { !$0.isHidden }
                .sorted { ($0.id == selectedID ? 0 : 1) < ($1.id == selectedID ? 0 : 1) }
            var best: (info: CueMenuInfo, distance: CGFloat)?
            for section in candidates {
                let points = section.trackPoints
                guard let projection = nearestProjectionOnMap(map, pts: points, to: point),
                      projection.screenDistance <= Self.hoverHitThreshold,
                      projection.screenDistance < (best?.distance ?? .infinity),
                      let info = routeHoverInfo(
                          trackPoints: points,
                          segmentStartIndex: projection.segmentStartIndex,
                          fraction: projection.fraction
                      ) else { continue }
                best = (CueMenuInfo(sectionID: section.id, snapLat: info.lat,
                                    snapLon: info.lon, cumKm: info.distanceKm), projection.screenDistance)
            }
            return best?.info
        }

        private func showDeleteMenu(for ann: RoutePointAnnotation, in map: MKMapView) {
            let menu = NSMenu()
            let item = NSMenuItem(title: "RoutePoint 삭제",
                                   action: #selector(deleteSelectedRoutePoint(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ann
            menu.addItem(item)
            NSMenu.popUpContextMenu(menu, with: NSApp.currentEvent ?? NSEvent(), for: map)
        }

        private func showContextMenu(coord: CLLocationCoordinate2D,
                                     onRoute: CueMenuInfo?,
                                     in map: MKMapView) {
            let menu = NSMenu()

            // 경로 위일 때만 큐시트 추가
            if let snap = onRoute {
                // 경유지 추가는 경로 도구에서, 선택한 섹션의 경로 위에서만 한다.
                if toolState.tool == .route, snap.sectionID == draft.highlightedSectionID {
                    let insertItem = NSMenuItem(title: "여기에 RoutePoint 추가",
                                                action: #selector(insertRoutePointFromMenu(_:)), keyEquivalent: "")
                    insertItem.target = self
                    insertItem.representedObject = snap
                    menu.addItem(insertItem)
                }

                // 분할·큐시트는 섹션을 선택했는지와 상관없이 우클릭한 경로의 섹션에 한다.
                let splitItem = NSMenuItem(title: "여기서 섹션 분할",
                                           action: #selector(splitSectionFromMenu(_:)), keyEquivalent: "")
                splitItem.target = self
                splitItem.representedObject = snap
                menu.addItem(splitItem)

                // 큐시트는 코스에 넣은 섹션에만 더한다.
                if draft.sections.first(where: { $0.id == snap.sectionID })?.isCourse == true {
                    let cueItem = NSMenuItem(title: "큐시트 추가하기",
                                             action: #selector(addCueFromMenu(_:)), keyEquivalent: "")
                    cueItem.target = self
                    cueItem.representedObject = snap
                    menu.addItem(cueItem)
                }
                menu.addItem(.separator())
            }

            // 카카오 검색 (항상)
            let searchItem = NSMenuItem(title: "이 위치에서 카카오 검색",
                                        action: #selector(kakaoSearchHere(_:)), keyEquivalent: "")
            searchItem.target = self
            searchItem.representedObject = coord
            menu.addItem(searchItem)

            menu.addItem(.separator())

            // 카카오맵에서 보기
            let mapItem = NSMenuItem(title: "카카오맵에서 보기",
                                      action: #selector(openKakaoMap(_:)), keyEquivalent: "")
            mapItem.target = self
            mapItem.representedObject = coord
            menu.addItem(mapItem)

            // 카카오맵 로드뷰에서 보기
            let rvItem = NSMenuItem(title: "카카오맵 로드뷰에서 보기",
                                     action: #selector(openKakaoRoadview(_:)), keyEquivalent: "")
            rvItem.target = self
            rvItem.representedObject = coord
            menu.addItem(rvItem)

            menu.addItem(.separator())

            // 구글 맵에서 보기
            let googleMapItem = NSMenuItem(title: "구글 맵에서 보기",
                                           action: #selector(openGoogleMap(_:)), keyEquivalent: "")
            googleMapItem.target = self
            googleMapItem.representedObject = coord
            menu.addItem(googleMapItem)

            // 구글 맵에서 로드뷰 보기
            let googleRoadviewItem = NSMenuItem(title: "구글 맵에서 로드뷰 보기",
                                                action: #selector(openGoogleRoadview(_:)), keyEquivalent: "")
            googleRoadviewItem.target = self
            googleRoadviewItem.representedObject = coord
            menu.addItem(googleRoadviewItem)

            menu.addItem(.separator())

            let naverMapItem = NSMenuItem(title: "네이버지도에서 보기",
                                          action: #selector(openNaverMap(_:)), keyEquivalent: "")
            naverMapItem.target = self
            naverMapItem.representedObject = coord
            menu.addItem(naverMapItem)

            #if DEBUG
            let naverRoadviewItem = NSMenuItem(title: "네이버지도에서 로드뷰 보기",
                                               action: #selector(openNaverRoadview(_:)), keyEquivalent: "")
            naverRoadviewItem.target = self
            naverRoadviewItem.representedObject = coord
            menu.addItem(naverRoadviewItem)
            #endif

            NSMenu.popUpContextMenu(menu, with: NSApp.currentEvent ?? NSEvent(), for: map)
        }

        @objc private func deleteSelectedRoutePoint(_ sender: NSMenuItem) {
            guard let ann = sender.representedObject as? RoutePointAnnotation else { return }
            let idx = ann.routeIndex
            guard idx < draft.routePoints.count else { return }

            let prevRP = idx > 0 ? draft.routePoints[idx - 1] : nil
            let currRP = draft.routePoints[idx]
            let nextRP = idx < draft.routePoints.count - 1 ? draft.routePoints[idx + 1] : nil
            let sectionID = draft.selectedSectionID
            Task {
                if let p = prevRP { await CourseRouter.invalidate(from: p, to: currRP) }
                if let n = nextRP { await CourseRouter.invalidate(from: currRP, to: n) }
            }

            // 중간 삭제이면 인접 구간 재계산
            if let prev = prevRP, let next = nextRP {
                let profile = routingProfile
                let legs = draft.sections[draft.selectedSectionIndex].legs
                let joiningKind: CourseLeg.Kind = (
                    legs[idx - 1].kind == .straight || legs[idx].kind == .straight
                ) ? .straight : .routed
                isCalculatingBinding.wrappedValue = joiningKind == .routed
                Task {
                    let segment = joiningKind == .straight
                        ? Self.straightSegment(from: prev, to: next)
                        : await CourseRouter.route(from: prev, to: next, profile: profile)
                    await MainActor.run {
                        guard draft.selectedSectionID == sectionID else {
                            isCalculatingBinding.wrappedValue = false
                            return
                        }
                        guard draft.routePoints.indices.contains(idx),
                              draft.routePoints[idx].id == currRP.id else {
                            isCalculatingBinding.wrappedValue = false
                            return
                        }
                        draft.removeRoutePoint(
                            at: idx,
                            joiningSegment: segment,
                            joiningKind: joiningKind
                        )
                        isCalculatingBinding.wrappedValue = false
                        builtRouteSignature = ""; refresh()
                    }
                }
            } else {
                draft.removeRoutePoint(at: idx)
                builtRouteSignature = ""; refresh()
            }
        }

        @objc private func kakaoSearchHere(_ sender: NSMenuItem) {
            guard let map = mapView else { return }
            onSearchInVisibleRect(map.visibleMapRect)
        }

        @objc private func splitSectionFromMenu(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? CueMenuInfo,
                  selectSection(of: info),
                  draft.splitSelectedSection(atDistanceKm: info.cumKm) else {
                NSSound.beep()
                return
            }
            builtRouteSignature = ""
            refresh()
        }

        /// 메뉴를 띄운 경로의 섹션을 편집 대상으로 고른다. 그 사이 섹션이 없어졌으면 false.
        private func selectSection(of info: CueMenuInfo) -> Bool {
            guard draft.sections.contains(where: { $0.id == info.sectionID }) else { return false }
            draft.selectSection(info.sectionID)
            return true
        }

        @objc private func insertRoutePointFromMenu(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? CueMenuInfo,
                  draft.insertRoutePoint(atDistanceKm: info.cumKm) else {
                NSSound.beep()
                return
            }
            builtRouteSignature = ""
            refresh()
        }

        @objc private func openKakaoMap(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            NSWorkspace.shared.open(KakaoLocalSearch.webURL(lat: coord.latitude, lon: coord.longitude))
        }

        @objc private func openKakaoRoadview(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            NSWorkspace.shared.open(KakaoLocalSearch.roadviewURL(lat: coord.latitude, lon: coord.longitude))
        }

        @objc private func openGoogleMap(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            NSWorkspace.shared.open(GoogleMapsLink.webURL(lat: coord.latitude, lon: coord.longitude))
        }

        @objc private func openGoogleRoadview(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            NSWorkspace.shared.open(GoogleMapsLink.roadviewURL(lat: coord.latitude, lon: coord.longitude))
        }

        @objc private func openNaverMap(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            NSWorkspace.shared.open(NaverMapLink.webURL(lat: coord.latitude, lon: coord.longitude))
        }

        #if DEBUG
        @objc private func openNaverRoadview(_ sender: NSMenuItem) {
            guard let coord = sender.representedObject as? CLLocationCoordinate2D else { return }
            Task { await NaverMapLink.openRoadview(lat: coord.latitude, lon: coord.longitude) }
        }
        #endif

        @objc private func addCueFromMenu(_ sender: NSMenuItem) {
            guard let info = sender.representedObject as? CueMenuInfo else { return }

            let alert = NSAlert()
            alert.messageText = "큐시트 추가"
            alert.addButton(withTitle: "추가")
            alert.addButton(withTitle: "취소")

            let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 260, height: 60))
            stack.orientation = .vertical; stack.spacing = 8
            let nameField = NSTextField(frame: .zero)
            nameField.placeholderString = "이름"
            let typePopup = NSPopUpButton()
            for t in cuePointTypes { typePopup.addItem(withTitle: t.label) }
            typePopup.selectItem(withTitle: cuePointLabel(for: "Generic"))
            stack.addArrangedSubview(nameField)
            stack.addArrangedSubview(typePopup)
            alert.accessoryView = stack

            guard alert.runModal() == .alertFirstButtonReturn else { return }

            let selectedLabel = typePopup.titleOfSelectedItem ?? ""
            let selectedValue = cuePointTypes.first { $0.label == selectedLabel }?.value ?? "Generic"
            let cue = CourseCuePoint(lat: info.snapLat, lon: info.snapLon,
                                     name: nameField.stringValue,
                                     pointType: selectedValue,
                                     notes: "",
                                     distanceMeters: info.cumKm * 1000)
            guard selectSection(of: info) else { NSSound.beep(); return }
            draft.appendCuePoint(cue)
            builtRouteSignature = ""; refresh()
        }

        // MARK: MKMapViewDelegate

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let rp = annotation as? RoutePointAnnotation {
                let v = MKAnnotationView(annotation: annotation, reuseIdentifier: "routePoint")
                v.image = RoutePointAnnotation.image(for: rp.routeIndex + 1)
                v.centerOffset = .zero
                v.isDraggable = appliedTool.allowsRoutePointDrag
                v.canShowCallout = false
                // S·F 핀의 끝이 경유지 번호를 덮지 않게 핀보다 위에 둔다.
                v.zPriority = MKAnnotationViewZPriority(rawValue: 600)
                return v
            }
            if let v = endpointAnnotationView(for: annotation, in: mapView, clickThrough: true) {
                v.zPriority = MKAnnotationViewZPriority(rawValue: 550)
                return v
            }
            if let v = distanceMarkerAnnotationView(for: annotation, in: mapView) { return v }
            if let cp = annotation as? CuePointAnnotation {
                let v = CueMarkerAnnotationView(annotation: annotation, reuseIdentifier: "cuePoint")
                let glyph = cuePointGlyph(for: cp.cue.pointType)
                v.markerTintColor = glyph.color
                if let text = glyph.text {
                    v.glyphText = text
                } else if let symbol = glyph.symbol {
                    v.glyphImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                }
                v.canShowCallout = true
                v.titleVisibility = .visible
                // 기본값(.defaultLow)이면 축소했을 때 경유지 핸들이나 다른 큐와 겹쳐 숨는다.
                v.displayPriority = .required
                return v
            }
            if let range = annotation as? RangeEndpointAnnotation {
                let identifier = range.kind == .start ? "rangeStart" : "rangeEnd"
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                let label = range.kind == .start ? "구간 시작" : "구간 종료"
                let labelText = "\(label) · \(formatRouteDistance(range.distanceKm)) · \(formatRouteElevation(range.elevationMeters))"
                let image = Self.rangeEndpointImage(text: labelText)
                v.annotation = annotation
                v.image = image
                v.centerOffset = CGPoint(x: 0, y: -image.size.height / 2)
                configureRangeEndpointAnnotationViewAsTopMost(v)
                return v
            }
            if annotation is SearchResultAnnotation {
                let v = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "searchResult")
                v.markerTintColor = .systemPink
                v.glyphImage = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
                v.canShowCallout = true
                v.titleVisibility = .visible
                // 경유지 핸들·큐와 겹쳐도 숨거나 가려지지 않게 한다.
                v.displayPriority = .required
                v.zPriority = .max
                return v
            }
            if annotation is PinnedLocationAnnotation {
                // 클릭을 가로채지 않게 해, 밑의 경로를 다시 눌러 지점을 옮길 수 있게 한다.
                let identifier = "pinnedLocation"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? ClickThroughAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.image = Self.pinnedDotImage
                view.displayPriority = .required
                view.canShowCallout = false
                view.isEnabled = false
                view.zPriority = .max
                return view
            }
            if annotation is HoverAnnotation {
                // 마우스 바로 밑에 놓이므로 클릭을 가로채지 않게 해, 밑의 RoutePoint 드래그·큐 선택이 그대로 되게 한다.
                let identifier = "hoverPoint"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                    ?? ClickThroughAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.image = Self.hoverDotImage
                view.displayPriority = .required
                view.canShowCallout = false
                view.isEnabled = false
                view.zPriority = .max
                return view
            }
            return nil
        }

        private static let hoverDotImage: NSImage = makeHoverDotImage()
        private static let pinnedDotImage: NSImage = makePinnedDotImage()

        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                     didChange newState: MKAnnotationView.DragState,
                     fromOldState oldState: MKAnnotationView.DragState) {
            guard let ann = view.annotation as? RoutePointAnnotation else { return }
            if newState == .starting { draggingIndex = ann.routeIndex }
            if newState == .ending || newState == .canceling {
                guard let idx = draggingIndex else { return }
                draggingIndex = nil

                let newCoord = ann.coordinate
                let oldRP = draft.routePoints[idx]
                Task {
                    if idx > 0 { await CourseRouter.invalidate(from: draft.routePoints[idx-1], to: oldRP) }
                    if idx < draft.routePoints.count - 1 { await CourseRouter.invalidate(from: oldRP, to: draft.routePoints[idx+1]) }
                }

                let newRP = CourseRoutePoint(lat: newCoord.latitude, lon: newCoord.longitude)
                let profile = routingProfile
                let sectionID = draft.selectedSectionID
                let routePoints = draft.routePoints
                let currentSegments = draft.trackSegments
                let currentLegKinds = draft.sections[draft.selectedSectionIndex].legs.map(\.kind)
                isCalculatingBinding.wrappedValue = true
                Task {
                    var segs = currentSegments
                    if idx > 0 && idx - 1 < segs.count {
                        segs[idx - 1] = currentLegKinds[idx - 1] == .straight
                            ? Self.straightSegment(from: routePoints[idx - 1], to: newRP)
                            : await CourseRouter.route(
                                from: routePoints[idx - 1], to: newRP, profile: profile
                            )
                    }
                    if idx < routePoints.count - 1 && idx < segs.count {
                        segs[idx] = currentLegKinds[idx] == .straight
                            ? Self.straightSegment(from: newRP, to: routePoints[idx + 1])
                            : await CourseRouter.route(
                                from: newRP, to: routePoints[idx + 1], profile: profile
                            )
                    }
                    await MainActor.run {
                        guard draft.selectedSectionID == sectionID else {
                            isCalculatingBinding.wrappedValue = false
                            return
                        }
                        guard draft.routePoints.indices.contains(idx),
                              draft.routePoints[idx].id == oldRP.id else {
                            isCalculatingBinding.wrappedValue = false
                            return
                        }
                        draft.moveRoutePoint(at: idx, to: newRP, updatedSegments: segs)
                        isCalculatingBinding.wrappedValue = false
                        builtRouteSignature = ""; refresh()
                    }
                }
            }
        }

        private static func straightSegment(
            from: CourseRoutePoint,
            to: CourseRoutePoint
        ) -> [TrackPointCodable] {
            [
                TrackPointCodable(lat: from.lat, lon: from.lon, ele: nil, cumKm: 0),
                TrackPointCodable(
                    lat: to.lat, lon: to.lon, ele: nil,
                    cumKm: Geo.haversineKm(from.lat, from.lon, to.lat, to.lon)
                ),
            ]
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let cue = view.annotation as? CuePointAnnotation else { return }
            // 동일 cue를 syncFocusedCue가 다시 select하는 경우 콜백 발생을 피한다.
            if lastFocusedCueID == cue.cue.id { return }
            lastFocusedCueID = cue.cue.id
            centeredCueID = cue.cue.id
            onSelectCue(cue.cue.id)
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            if views.contains(where: { $0.annotation is RangeEndpointAnnotation }) || !rangeEndpointAnnotations.isEmpty {
                promoteRangeEndpointAnnotationViews(in: mapView)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? OpenStreetMapTileOverlay {
                return tiles.makeRenderer()
            }
            if let tiles = overlay as? GarminTileOverlay {
                return MapOverlayTone.makeRenderer(for: tiles)
            }
            if let image = overlay as? CourseImageOverlay {
                return mapView.makeImageLayerRenderer(for: image)
            }
            if let unpaved = overlay as? CourseUnpavedMultiPolyline {
                let renderer = CourseUnpavedMultiPolyline.renderer(for: unpaved, routeWidth: routeLineWidth)
                renderer.alpha = unpaved.sectionID.flatMap { sectionOpacities[$0] } ?? 1
                return renderer
            }
            if let casing = overlay as? RouteCasingPolyline {
                let renderer = RouteCasingRenderer(polyline: casing, routeLineWidth: routeLineWidth)
                applyStyle(to: renderer, for: casing)
                return renderer
            }
            if let direction = overlay as? RouteDirectionPolyline {
                let renderer = RouteDirectionRenderer(polyline: direction, routeLineWidth: routeLineWidth)
                renderer.opacity = directionOpacity(for: direction)
                return renderer
            }
            if let poly = overlay as? RangeSelectionPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = NSColor.systemIndigo
                r.lineWidth = 6
                r.lineCap = .round; r.lineJoin = .round
                return r
            }
            if let poly = overlay as? CourseLegPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                // 섹션마다 지정한 색으로 그린다. 선택 여부로 흐리게 하거나 굵기를 바꾸지 않는다.
                r.strokeColor = strokeColor(for: poly)
                r.lineWidth = routeLineWidth
                if poly.kind == .straight {
                    r.lineDashPattern = [7, 5]
                }
                r.lineCap = .round; r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: 섹션 투명도

        private func strokeColor(for polyline: CourseLegPolyline) -> NSColor {
            let opacity = polyline.sectionID.flatMap { sectionOpacities[$0] } ?? 1
            return polyline.color.withAlphaComponent(polyline.color.alphaComponent * opacity)
        }

        /// 고른 섹션은 흰색으로 훨씬 굵게(한쪽 5pt), 나머지는 섹션 색에 맞춘 어두운 색으로 두른다.
        private func applyStyle(to renderer: RouteCasingRenderer, for casing: RouteCasingPolyline) {
            let isSelected = casing.sectionID != nil && casing.sectionID == draft.highlightedSectionID
            let opacity = casing.sectionID.flatMap { sectionOpacities[$0] } ?? 1
            if isSelected {
                renderer.strokeColor = RouteCasingPolyline.selectedColor.withAlphaComponent(opacity)
                renderer.borderWidth = RouteCasingPolyline.selectedBorderWidth
            } else {
                renderer.strokeColor = casing.drawsWhenUnselected ? casing.color.withAlphaComponent(opacity) : .clear
                renderer.borderWidth = RouteCasingPolyline.borderWidth
            }
        }

        /// 고른 섹션이 바뀌었으면 선을 다시 얹지 않고 테두리 렌더러만 바꾼다.
        func syncSectionSelection(in map: MKMapView) {
            guard appliedSelectedSectionID != draft.highlightedSectionID else { return }
            appliedSelectedSectionID = draft.highlightedSectionID
            for overlay in map.overlays {
                guard let casing = overlay as? RouteCasingPolyline,
                      let renderer = map.renderer(for: casing) as? RouteCasingRenderer else { continue }
                applyStyle(to: renderer, for: casing)
                renderer.setNeedsDisplay()
            }
        }

        private func directionOpacity(for polyline: RouteDirectionPolyline) -> CGFloat {
            guard directionSectionIDs.indices.contains(polyline.sectionIndex) else { return 1 }
            return sectionOpacities[directionSectionIDs[polyline.sectionIndex]] ?? 1
        }

        /// 투명도만 바뀌었으면 선을 다시 얹지 않고 렌더러의 색만 바꾼다.
        func syncSectionOpacities(in map: MKMapView) {
            guard appliedSectionOpacities != sectionOpacities else { return }
            appliedSectionOpacities = sectionOpacities
            for overlay in map.overlays {
                if let line = overlay as? CourseLegPolyline,
                   let renderer = map.renderer(for: line) as? MKPolylineRenderer {
                    renderer.strokeColor = strokeColor(for: line)
                    renderer.setNeedsDisplay()
                } else if let casing = overlay as? RouteCasingPolyline,
                          let renderer = map.renderer(for: casing) as? RouteCasingRenderer {
                    applyStyle(to: renderer, for: casing)
                    renderer.setNeedsDisplay()
                } else if let unpaved = overlay as? CourseUnpavedMultiPolyline, let id = unpaved.sectionID {
                    map.renderer(for: unpaved)?.alpha = sectionOpacities[id] ?? 1
                } else if let direction = overlay as? RouteDirectionPolyline,
                          let renderer = map.renderer(for: direction) as? RouteDirectionRenderer {
                    renderer.opacity = directionOpacity(for: direction)
                    renderer.setNeedsDisplay()
                }
            }
        }

        // MARK: 구간 끝점 라벨 이미지 (RouteMapView와 동일 디자인)

        static func rangeEndpointImage(text: String) -> NSImage {
            let bg = NSColor.systemIndigo
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let width = ceil(textSize.width) + 18
            let size = NSSize(width: width, height: 30)
            let image = NSImage(size: size)
            image.lockFocus()
            let midX = size.width / 2
            let pointer = NSBezierPath()
            pointer.move(to: NSPoint(x: midX, y: 0))
            pointer.line(to: NSPoint(x: midX - 6, y: 7))
            pointer.line(to: NSPoint(x: midX + 6, y: 7))
            pointer.close()
            bg.setFill()
            pointer.fill()
            let pillRect = NSRect(x: 1, y: 7, width: size.width - 2, height: 22)
            let pill = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
            bg.setFill()
            pill.fill()
            NSColor.white.withAlphaComponent(0.85).setStroke()
            pill.lineWidth = 1
            pill.stroke()
            let tRect = NSRect(
                x: (size.width - textSize.width) / 2,
                y: pillRect.midY - textSize.height / 2,
                width: textSize.width, height: textSize.height
            )
            (text as NSString).draw(in: tRect, withAttributes: attrs)
            image.unlockFocus()
            return image
        }
    }
}

// MARK: - 헬퍼 클래스

final class RoutePointAnnotation: MKPointAnnotation {
    var routeIndex: Int
    var routePoint: CourseRoutePoint

    init(routePoint: CourseRoutePoint, index: Int) {
        self.routePoint = routePoint
        self.routeIndex = index
        super.init()
        coordinate = CLLocationCoordinate2D(latitude: routePoint.lat, longitude: routePoint.lon)
        title = "P\(index + 1)"
    }

    /// 숫자가 표시된 작은 원형 핀 이미지 (지름 22pt)
    static func image(for number: Int) -> NSImage {
        let size = CGSize(width: 22, height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            // 원 배경
            NSColor.systemBlue.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            // 테두리
            NSColor.white.setStroke()
            let border = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
            border.lineWidth = 1.5
            border.stroke()
            // 숫자
            let label = "\(number)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: number < 10 ? 10 : 8),
                .foregroundColor: NSColor.white,
            ]
            let str = NSAttributedString(string: label, attributes: attrs)
            let strSize = str.size()
            str.draw(at: NSPoint(x: (size.width - strSize.width) / 2,
                                 y: (size.height - strSize.height) / 2))
            return true
        }
        return image
    }
}

final class CuePointAnnotation: MKPointAnnotation {
    var cue: CourseCuePoint
    init(cue: CourseCuePoint) {
        self.cue = cue
        super.init()
        coordinate = CLLocationCoordinate2D(latitude: cue.lat, longitude: cue.lon)
        title = cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name
    }
}

final class CourseLegPolyline: MKPolyline {
    var kind: CourseLeg.Kind = .routed
    var color: NSColor = SectionPalette.nsColor(nil)
    /// 이 선이 속한 섹션. 섹션별 투명도와 레이어 순서를 찾는 데 쓴다.
    var sectionID: UUID?
}

extension SectionPalette {
    /// 팔레트 hex를 맵·스와치용 색으로 바꾼다. 형식이 틀리면 기본색.
    static func nsColor(_ hex: String?) -> NSColor {
        let c = rgb(fromHex: hex) ?? rgb(fromHex: defaultHex) ?? (0, 0.48, 1)
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
}

/// 지도 우클릭 메뉴가 가리키는 경로 위 지점. `cumKm`은 `sectionID` 섹션 시작 기준 거리다.
private struct CueMenuInfo {
    let sectionID: UUID
    let snapLat, snapLon, cumKm: Double
}

final class SearchResultAnnotation: MKPointAnnotation {
    let result: KakaoLocalResult
    init(result: KakaoLocalResult) {
        self.result = result
        super.init()
        coordinate = CLLocationCoordinate2D(latitude: result.lat, longitude: result.lon)
        title = result.name
        subtitle = result.address.isEmpty ? result.category : result.address
    }
}
