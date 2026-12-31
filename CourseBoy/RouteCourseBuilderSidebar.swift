import SwiftUI
import CourseBoyKit

struct RouteCourseBuilderSidebar: View {
    let route: Route
    @Binding var selectedSegmentIDs: Set<String>
    /// 체크박스와 별개로 "행 선택"으로 강조 표시할 세그먼트. 지도/고도표 하이라이트에 사용.
    var highlightedSegmentID: Binding<String?> = .constant(nil)
    var createButtonTitle = "프로젝트 만들기"
    var createDisabled = false
    var onCreate: () -> Void
    var onCancel: (() -> Void)?

    @State private var selectedBatchKinds: Set<CourseSegmentBatchKind> = []

    private let batchColumns = [
        GridItem(.adaptive(minimum: 58), spacing: 8, alignment: .leading)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Divider()

            batchControls
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            Divider()

            segmentList

            Divider()

            footer
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("프로젝트 만들기")
                .font(.title3.weight(.semibold))
            Text("포함할 구간")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(route.title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var batchControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("일괄 처리")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: batchColumns, alignment: .leading, spacing: 6) {
                    ForEach(CourseSegmentBatchKind.allCases) { kind in
                        Toggle(kind.title, isOn: batchBinding(for: kind))
                            .toggleStyle(.checkbox)
                    }
                }

                HStack(alignment: .center, spacing: 8) {
                    Button("전체 선택") {
                        selectAllSegments()
                    }

                    Button("전체 해제") {
                        deselectAllSegments()
                    }
                }

                HStack(alignment: .center, spacing: 8) {
                    Button("일괄 체크") {
                        applyBatch(selected: true)
                    }
                    .disabled(selectedBatchKinds.isEmpty)

                    Button("일괄 해제") {
                        applyBatch(selected: false)
                    }
                    .disabled(selectedBatchKinds.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var segmentList: some View {
        if route.segments.isEmpty {
            ContentUnavailableView {
                Label("구간 없음", systemImage: "mountain.2")
            } description: {
                Text("이 경로에서 가져온 구간이 없습니다.")
            }
        } else {
            List(selection: highlightedSegmentID) {
                ForEach(route.segments, id: \.segmentID) { segment in
                    SegmentSelectionRow(
                        segment: segment,
                        isSelected: Binding(
                            get: { selectedSegmentIDs.contains(segment.segmentID) },
                            set: { setSegment(segment, selected: $0) }
                        )
                    )
                    .tag(segment.segmentID)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(selectedSegmentIDs.count) / \(route.segments.count)개 선택")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                if let onCancel {
                    Button("취소", role: .cancel) {
                        onCancel()
                    }
                    .keyboardShortcut(.cancelAction)
                }

                Spacer()

                Button(createButtonTitle) {
                    onCreate()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(createDisabled)
            }
        }
    }

    private func batchBinding(for kind: CourseSegmentBatchKind) -> Binding<Bool> {
        Binding(
            get: { selectedBatchKinds.contains(kind) },
            set: { isSelected in
                if isSelected {
                    selectedBatchKinds.insert(kind)
                } else {
                    selectedBatchKinds.remove(kind)
                }
            }
        )
    }

    private func setSegment(_ segment: SegmentInfo, selected: Bool) {
        if selected {
            selectedSegmentIDs.insert(segment.segmentID)
        } else {
            selectedSegmentIDs.remove(segment.segmentID)
        }
    }

    private func selectAllSegments() {
        selectedSegmentIDs = Set(route.segments.map(\.segmentID))
    }

    private func deselectAllSegments() {
        selectedSegmentIDs.removeAll()
    }

    private func applyBatch(selected: Bool) {
        let ids = route.segments
            .filter { segment in
                selectedBatchKinds.contains { kind in kind.matches(segment) }
            }
            .map(\.segmentID)

        for id in ids {
            if selected {
                selectedSegmentIDs.insert(id)
            } else {
                selectedSegmentIDs.remove(id)
            }
        }
    }
}

private enum CourseSegmentBatchKind: String, CaseIterable, Identifiable, Hashable {
    case hc
    case category1
    case category2
    case category3
    case category4
    case up
    case flat
    case down

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hc: return "HC"
        case .category1: return "1"
        case .category2: return "2"
        case .category3: return "3"
        case .category4: return "4"
        case .up: return "오르막"
        case .flat: return "평지"
        case .down: return "내리막"
        }
    }

    func matches(_ segment: SegmentInfo) -> Bool {
        let category = Classification.normalizeClimbCategory(segment.climbCategory)
        switch self {
        case .hc:
            return category == "HC"
        case .category1:
            return category == "1"
        case .category2:
            return category == "2"
        case .category3:
            return category == "3"
        case .category4:
            return category == "4"
        case .up:
            return category == nil && Classification.gradeClass(segment.avgGrade) == .up
        case .flat:
            return category == nil && Classification.gradeClass(segment.avgGrade) == .flat
        case .down:
            return category == nil && Classification.gradeClass(segment.avgGrade) == .down
        }
    }
}

private struct SegmentSelectionRow: View {
    let segment: SegmentInfo
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()

            VStack(alignment: .trailing, spacing: 2) {
                Text(segment.order.map(String.init) ?? "-")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let startText = startKmText {
                    Text(startText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 60, alignment: .trailing)

            VStack(alignment: .leading, spacing: 4) {
                Text(segment.name)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(segment.distanceText ?? "-")
                    Text(gradeText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Text(kindText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(kindColor)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 5)
    }

    private var startKmText: String? {
        guard let km = segment.startKm else { return nil }
        return formatRouteDistance(km)
    }

    private var gradeText: String {
        let gradeClass = Classification.gradeClass(segment.avgGrade)
        return "\(gradeClass.arrow) \(segment.avgGrade ?? "-")"
    }

    private var kindText: String {
        if let category = Classification.normalizeClimbCategory(segment.climbCategory) {
            return categoryLabel(category)
        }

        switch Classification.gradeClass(segment.avgGrade) {
        case .up:
            return "오르막"
        case .flat:
            return "평지"
        case .down:
            return "내리막"
        }
    }

    private var kindColor: Color {
        if Classification.normalizeClimbCategory(segment.climbCategory) != nil {
            return .orange
        }

        switch Classification.gradeClass(segment.avgGrade) {
        case .up:
            return .red
        case .flat:
            return .secondary
        case .down:
            return .blue
        }
    }
}
