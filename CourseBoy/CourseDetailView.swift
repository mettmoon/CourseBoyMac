import AppKit
import SwiftUI
import CourseBoyKit
import CourseBoyMapFile

// MARK: - CourseCuesheetSidebar

/// 코스 워크스페이스 좌측 사이드바.
/// 위에서부터 섹션 목록, 외부파일(지도에 겹쳐 보는 다른 코스 파일) 목록, 큐시트를 차례로 둔다.
/// 큐시트 항목은 거리 순서로 나열하고 선택을 바인딩한다.
struct CourseCuesheetSidebar: View {
    var course: CourseRecord
    /// 섹션마다 잠깐 입힌 선 모양(섹션 ID → 모양).
    @Binding var sectionStyles: [UUID: CourseSectionLineStyle]
    /// 지도에 참고로 함께 그리는 다른 코스 파일들.
    @Binding var referenceRoutes: [CourseReferenceRoute]
    /// 코스에 노면 정보가 있는지. 있어야 경로 색을 `노면`으로 고를 수 있다.
    var hasSurface: Bool = false
    /// 보고 있는 코스의 파일.
    var fileURL: URL? = nil
    @Binding var selectedCueIDs: Set<UUID>
    /// 섹션 행을 눌렀을 때 그 섹션의 코스 거리 범위(km)를 넘긴다.
    var onSelectSectionRange: (ClosedRange<Double>) -> Void = { _ in }
    /// 임시 가림을 바꾼 직후 호출. 누적 거리가 달라지므로 거리 기반 선택을 비우는 데 쓴다.
    var onVisibilityChange: () -> Void = {}

    private var sortedCues: [CourseCuePoint] {
        course.cuePoints.sorted { $0.distanceMeters < $1.distanceMeters }
    }

    var body: some View {
        let pts = course.allTrackPoints
        let elevationProgress = RouteElevationProgress(trackPoints: pts)

        VStack(spacing: 0) {
            CourseSectionListView(
                course: course,
                styles: $sectionStyles,
                hasSurface: hasSurface,
                onSelectSectionRange: onSelectSectionRange,
                onVisibilityChange: onVisibilityChange
            )

            Divider()

            CourseReferenceSectionView(references: $referenceRoutes, hostFileURL: fileURL)

            Divider()

            HStack {
                Text("큐시트")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(course.cuePoints.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if course.cuePoints.isEmpty {
                ContentUnavailableView {
                    Label("큐시트 없음", systemImage: "list.bullet")
                } description: {
                    Text("이 코스에는 큐시트 항목이 없습니다.")
                        .font(.caption)
                }
                // macOS에서는 내용 크기만 차지해 사이드바 전체가 세로 가운데로 내려가므로,
                // 남는 높이를 채워 섹션 목록이 큐시트가 있을 때처럼 위에 붙게 한다.
                .frame(maxHeight: .infinity)
            } else {
                List(selection: $selectedCueIDs) {
                    ForEach(sortedCues) { cue in
                        let progress = cueElevationProgress(for: cue, trackPoints: pts, progress: elevationProgress)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name)
                                    .font(.body)
                                    .lineLimit(1)
                                HStack {
                                    Text(cuePointLabel(for: cue.pointType))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            VStack {
                                if let progress {
                                    HStack(spacing: 2) {
                                        Image(systemName: "arrow.up.right")
                                        Text("\(formatAccumulatedElevation(progress.ascentFromStart))")
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }
                                if cue.distanceMeters > 0 {
                                    Text(String(format: "%.1f km", cue.distanceMeters / 1000))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(cue.id)
                    }
                }
            }
        }
    }

    private func cueElevationProgress(
        for cue: CourseCuePoint,
        trackPoints pts: [TrackPoint],
        progress: RouteElevationProgress
    ) -> RouteElevationProgressStats? {
        progress.stats(at: cueTrackIndex(cue, in: pts))
    }

    private func formatAccumulatedElevation(_ meters: Double) -> String {
        String(format: "%.0f m", meters)
    }
}

// MARK: - CourseSectionListView

/// 보기 화면의 섹션(레이어) 목록. 순서·이름은 바꿀 수 없다.
/// 머리줄에서 지도 메뉴와 같은 경로 색 방식을 고르고, 섹션마다 선 투명도와(경사도 방식이 아닐 때) 색을 정한다.
/// 눈 버튼·투명도·섹션 색은 이 창에서만 유효하고 파일에 저장하지 않는다. 단색·노면 방식의 색은 앱 설정이다.
struct CourseSectionListView: View {
    var course: CourseRecord
    /// 섹션마다 잠깐 입힌 선 모양(섹션 ID → 모양).
    @Binding var styles: [UUID: CourseSectionLineStyle]
    /// 코스에 노면 정보가 있는지. 있어야 경로 색을 `노면`으로 고를 수 있다.
    var hasSurface: Bool = false
    var onSelectSectionRange: (ClosedRange<Double>) -> Void
    var onVisibilityChange: () -> Void

    /// 지도 메뉴의 '경로 색'과 같은 설정. 어느 쪽에서 바꿔도 함께 바뀐다.
    @AppStorage(RouteColorMode.storageKey) private var routeColorRaw: String = RouteColorMode.section.rawValue
    @AppStorage(RouteColorMode.solidColorStorageKey) private var solidColorHex: String = RouteColorMode.defaultSolidColorHex
    @AppStorage(RouteColorMode.surfaceColorStorageKey) private var surfaceColorHex: String = RouteColorMode.defaultSurfaceColorHex

    private static let rowHeight: CGFloat = 28

    /// 실제로 칠하는 방식. 노면을 골랐어도 노면 정보가 없으면 지도처럼 섹션 색이다.
    private var routeColor: Binding<RouteColorMode> {
        Binding(
            get: {
                let mode = RouteColorMode(rawValue: routeColorRaw) ?? .section
                return mode == .surface && !hasSurface ? .section : mode
            },
            set: { routeColorRaw = $0.rawValue }
        )
    }

    /// 섹션 행의 색. 섹션 색 방식이면 그 섹션의 색(이 창에서만), 단색·노면 방식이면 모든 섹션이 함께 쓰는 색이다.
    private func colorBinding(sectionID: UUID, fileHex: String) -> Binding<Color> {
        Binding(
            get: {
                let hex: String
                switch routeColor.wrappedValue {
                case .solid: hex = solidColorHex
                case .surface: hex = surfaceColorHex
                case .section, .grade: hex = styles[sectionID]?.colorHex ?? fileHex
                }
                return Color(nsColor: SectionPalette.nsColor(hex))
            },
            set: { color in
                let hex = RouteColorMode.hex(from: NSColor(color))
                switch routeColor.wrappedValue {
                case .solid: solidColorHex = hex
                case .surface: surfaceColorHex = hex
                case .section:
                    var style = styles[sectionID] ?? CourseSectionLineStyle()
                    style.colorHex = hex.caseInsensitiveCompare(fileHex) == .orderedSame ? nil : hex
                    setStyle(style, for: sectionID)
                case .grade: break
                }
            }
        )
    }

    private func opacityBinding(sectionID: UUID) -> Binding<Double> {
        Binding(
            get: { styles[sectionID]?.opacity ?? 1 },
            set: { opacity in
                var style = styles[sectionID] ?? CourseSectionLineStyle()
                style.opacity = opacity
                setStyle(style, for: sectionID)
            }
        )
    }

    /// 기본 모양과 같아지면 값을 지운다.
    private func setStyle(_ style: CourseSectionLineStyle, for sectionID: UUID) {
        styles[sectionID] = style == CourseSectionLineStyle() ? nil : style
    }

    /// 되돌릴 것이 있는지. 이 창에서 바꾼 섹션 모양이나, 지금 방식의 단색·노면 색을 바꿨으면 참.
    private var isStyleChanged: Bool {
        if !styles.isEmpty { return true }
        switch routeColor.wrappedValue {
        case .solid: return solidColorHex != RouteColorMode.defaultSolidColorHex
        case .surface: return surfaceColorHex != RouteColorMode.defaultSurfaceColorHex
        case .section, .grade: return false
        }
    }

    private func resetStyles() {
        styles = [:]
        switch routeColor.wrappedValue {
        case .solid: solidColorHex = RouteColorMode.defaultSolidColorHex
        case .surface: surfaceColorHex = RouteColorMode.defaultSurfaceColorHex
        case .section, .grade: break
        }
    }

    var body: some View {
        let colors = course.resolvedSectionColorHexes
        let ranges = Dictionary(
            course.sectionTracks.map { track in
                (track.id, track.courseStartKm ... (track.courseStartKm + (track.points.last?.cumKm ?? 0)))
            },
            uniquingKeysWith: { first, _ in first }
        )

        VStack(spacing: 0) {
            HStack {
                Text("섹션")
                    .font(.subheadline.bold())
                Text("\(course.sections.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if isStyleChanged {
                    Button {
                        resetStyles()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("섹션 색과 투명도를 기본값으로 되돌리기")
                }
                Picker("경로 색", selection: routeColor) {
                    ForEach(RouteColorMode.options(hasSurface: hasSurface)) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .help("경로 색 (지도 메뉴의 경로 색과 같은 설정)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(course.sections.enumerated()), id: \.element.id) { index, section in
                        row(
                            index: index,
                            section: section,
                            colorHex: colors[index],
                            range: ranges[section.id]
                        )
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: min(CGFloat(course.sections.count) * Self.rowHeight, 190))
            .padding(.bottom, 6)
        }
    }

    private func row(
        index: Int,
        section: CourseSection,
        colorHex: String,
        range: ClosedRange<Double>?
    ) -> some View {
        let isHidden = course.isEffectivelyHidden(section)
        let mode = routeColor.wrappedValue
        return HStack(spacing: 6) {
            Button {
                course.toggleTemporaryHidden(section.id)
                onVisibilityChange()
            } label: {
                Image(systemName: isHidden ? "eye.slash" : "eye")
                    .foregroundStyle(isHidden ? .tertiary : .secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isHidden ? "섹션 보이기 (저장되지 않음)" : "섹션 가리기 (저장되지 않음)")

            if mode == .grade {
                // 경사도 방식은 경사에 따라 칠하므로 색을 고를 수 없다.
                Circle()
                    .fill(Color(nsColor: SectionPalette.nsColor(styles[section.id]?.colorHex ?? colorHex)))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 28)
                    .help("경사도 방식에서는 색을 바꿀 수 없습니다")
            } else {
                ColorPicker(
                    "선 색",
                    selection: colorBinding(sectionID: section.id, fileHex: colorHex),
                    supportsOpacity: false
                )
                .labelsHidden()
                .frame(width: 28)
                .help(mode == .section ? "섹션 선 색 (저장되지 않음)" : "\(mode.label) 방식의 선 색 (모든 섹션 공통)")
            }

            Button {
                if let range, range.upperBound > range.lowerBound {
                    onSelectSectionRange(range)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(section.displayName(at: index))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .opacity(isHidden ? 0.45 : 1)
                    Spacer(minLength: 4)
                    Text(formatRouteDistance(section.distanceKm))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .strikethrough(isHidden)
                        .opacity(isHidden ? 0.6 : 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isHidden || range == nil)
            .help(isHidden ? "" : "이 섹션을 구간으로 선택")

            OpacityPopoverButton(opacity: opacityBinding(sectionID: section.id))
                .disabled(isHidden)
        }
        .frame(height: Self.rowHeight)
        .padding(.horizontal, 4)
    }
}

// MARK: - CourseCueInspectorView

/// 코스 워크스페이스 우측 인스펙터.
/// 선택된 큐 항목의 상세 정보를 표시한다.
/// - 시작점으로부터의 거리, 종료지점까지 거리, 고도
/// - 이전 큐와의 거리/고도 차이
/// - 다음 큐와의 거리/고도 차이
struct CourseCueInspectorView: View {
    var course: CourseRecord
    var selectedCueID: UUID?
    /// 지도 파일로 구한 노면. nil이면 노면 섹션을 보이지 않는다.
    var surfaceStatus: CourseSurfaceStatus? = nil

    private var sortedCues: [CourseCuePoint] {
        course.cuePoints.sorted { $0.distanceMeters < $1.distanceMeters }
    }

    private var trackPoints: [TrackPoint] { course.allTrackPoints }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(course.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let cueID = selectedCueID,
               let cue = course.cuePoints.first(where: { $0.id == cueID }) {
                ScrollView {
                    cueDetail(cue: cue)
                        .padding(16)
                }
            } else {
                ScrollView {
                    courseOverview()
                        .padding(16)
                }
            }
        }
    }

    @ViewBuilder
    private func courseOverview() -> some View {
        let pts = trackPoints
        let cues = sortedCues
        let totalKm = pts.last?.cumKm ?? 0
        let elevation = courseElevationStats(pts)

        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("코스 개요")
                    .font(.title3.weight(.semibold))
                Text("큐시트를 선택하지 않은 상태입니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            section(title: "기본 정보", icon: "doc.text") {
                infoRow("생성일", value: formatDate(course.createdAt))
                infoRow("파일 경로", value: displayText(course.sourceFilePath))
                infoRow("출처 Route ID", value: displayText(course.sourceRouteID))
            }

            section(title: "주행 요약", icon: "speedometer") {
                infoRow("총 거리", value: formatKm(totalKm))
                infoRow("획득고도", value: formatEle(course.totalElevationGainM), valueColor: .red)
                infoRow("누적 하강", value: formatEle(course.totalElevationLossM), valueColor: .blue)
                infoRow("상승 밀도", value: formatElevationDensity(course.totalElevationGainM, totalKm: totalKm))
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
                infoRow("섹션", value: formatCount(course.sections.count))
                infoRow("경유지", value: formatCount(course.routePoints.count))
                infoRow("트랙 구간", value: formatCount(course.trackSegments.count))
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
        let cueIdx = cueTrackIndex(cue, in: pts)
        let cueKm = cueIdx.map { pts[$0].cumKm } ?? (cue.distanceMeters / 1000)
        let cueEle = cueIdx.flatMap { pts[$0].ele }
        let elevationProgress = RouteElevationProgress(trackPoints: pts).stats(at: cueIdx)

        let cues = sortedCues
        let pos = cues.firstIndex(where: { $0.id == cue.id })
        let prev = (pos.flatMap { $0 > 0 ? cues[$0 - 1] : nil })
        let next = (pos.flatMap { $0 + 1 < cues.count ? cues[$0 + 1] : nil })

        VStack(alignment: .leading, spacing: 20) {
            // 헤더 (이름 + 타입)
            VStack(alignment: .leading, spacing: 4) {
                Text(cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text(cuePointLabel(for: cue.pointType))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 요약: 시작/종료/고도
            section(title: "위치", icon: "location") {
                infoRow("시작점으로부터", value: formatKm(cueKm))
                infoRow("종료점까지", value: formatKm(max(0, totalKm - cueKm)))
                infoRow("고도", value: formatEle(cueEle))
            }

            section(title: "누적 고도", icon: "mountain.2") {
                infoRow("시작점부터 누적 상승", value: formatEle(elevationProgress?.ascentFromStart), valueColor: .red)
                infoRow("시작점부터 누적 하강", value: formatEle(elevationProgress?.descentFromStart), valueColor: .blue)
                infoRow("종료점까지 남은 상승", value: formatEle(elevationProgress?.ascentToEnd), valueColor: .red)
                infoRow("종료점까지 남은 하강", value: formatEle(elevationProgress?.descentToEnd), valueColor: .blue)
            }

            // 이전 큐
            section(title: "이전 큐", icon: "arrow.up.to.line") {
                if let prev {
                    let prevName = prev.name.isEmpty ? cuePointLabel(for: prev.pointType) : prev.name
                    infoRow("이름", value: prevName, valueColor: .primary)
                    infoRow("거리 차이", value: formatKm(max(0, (cue.distanceMeters - prev.distanceMeters) / 1000)))
                    infoRow("고도 차이", value: formatEleDelta(from: prev, to: cue, pts: pts))
                } else {
                    Text("이전 큐가 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
            }

            // 다음 큐
            section(title: "다음 큐", icon: "arrow.down.to.line") {
                if let next {
                    let nextName = next.name.isEmpty ? cuePointLabel(for: next.pointType) : next.name
                    infoRow("이름", value: nextName, valueColor: .primary)
                    infoRow("거리 차이", value: formatKm(max(0, (next.distanceMeters - cue.distanceMeters) / 1000)))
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
                infoRow(surface.displayName, value: "\(formatKm(km)) (\(String(format: "%.1f", share))%)")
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

    private func formatKm(_ km: Double) -> String {
        if km < 1 { return String(format: "%.0f m", km * 1000) }
        return String(format: "%.2f km", km)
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
        return "\(formatKm(km)) · \(cueDisplayName(cue))"
    }

    private func cueDisplayName(_ cue: CourseCuePoint) -> String {
        cue.name.isEmpty ? cuePointLabel(for: cue.pointType) : cue.name
    }

    private func cueDistanceKm(_ cue: CourseCuePoint, trackPoints pts: [TrackPoint]) -> Double {
        if let idx = cueTrackIndex(cue, in: pts) {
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
        guard let aIdx = cueTrackIndex(a, in: pts),
              let bIdx = cueTrackIndex(b, in: pts),
              let aEle = pts[aIdx].ele, let bEle = pts[bIdx].ele else { return "—" }
        let diff = bEle - aEle
        let sign = diff > 0 ? "+" : (diff < 0 ? "" : "")
        return String(format: "%@%.0f m", sign, diff)
    }
}
