import AppKit
import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

/// 코스 지도에 참고용으로 함께 그리는 다른 코스 파일 하나. 경로만 보이고 고를 수는 없다.
/// 창이 열려 있는 동안만 유지하고 문서에는 저장하지 않는다.
struct CourseReferenceRoute: Identifiable {
    let id = UUID()
    /// 불러온 파일. 같은 파일을 두 번 넣지 않도록 비교에 쓴다.
    var fileURL: URL
    var title: String
    /// palette에서 고른 색 번호. 다음에 넣을 코스의 기본 색을 고를 때 쓴다.
    var colorIndex: Int
    /// 지도에 그리는 선 색. 처음에는 팔레트 색이고 겹쳐보기 탭에서 바꿀 수 있다.
    var color: Color
    /// 선의 불투명도(0.1...1).
    var opacity: Double = 0.7
    var isVisible = true
    /// 끊긴 곳(섹션 경계)에서 나눈 경로 조각들.
    var pieces: [[CLLocationCoordinate2D]]

    /// 주 경로(주황)·구간 선택(남색)·하이라이트(청록)와 겹치지 않는 색.
    static let palette: [NSColor] = [
        .systemBlue, .systemPurple, .systemGreen, .systemPink, .systemBrown, .systemTeal,
    ]

    static func paletteColor(_ colorIndex: Int) -> NSColor {
        palette[((colorIndex % palette.count) + palette.count) % palette.count]
    }

    /// 투명도까지 입힌, 지도 선의 색.
    var strokeColor: NSColor {
        NSColor(color).withAlphaComponent(opacity)
    }

    /// 가장 덜 쓴 색 번호. 같으면 팔레트 앞쪽 색이다.
    static func nextColorIndex(used: [Int]) -> Int {
        let count = palette.count
        var uses = [Int](repeating: 0, count: count)
        for index in used {
            uses[((index % count) + count) % count] += 1
        }
        return uses.indices.min { uses[$0] < uses[$1] } ?? 0
    }

    /// 코스 파일(.csb/.tcx/.gpx)에서 경로를 읽는다. 그릴 경로가 없으면 nil.
    static func load(from url: URL, colorIndex: Int) throws -> CourseReferenceRoute? {
        let record: CourseRecord
        if url.pathExtension.lowercased() == "csb" {
            record = try CoursePlanFileCoder.makeRecord(from: Data(contentsOf: url))
        } else {
            record = try CourseImportFileCoder.makeRecord(from: url)
        }

        var tracks = record.adjustedSectionTrackPoints.filter { $0.count >= 2 }
        if tracks.isEmpty {
            let all = record.allTrackPoints
            tracks = all.count >= 2 ? [all] : []
        }
        guard !tracks.isEmpty else { return nil }

        let fileName = url.deletingPathExtension().lastPathComponent
        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return CourseReferenceRoute(
            fileURL: url.standardizedFileURL,
            title: title.isEmpty ? fileName : title,
            colorIndex: colorIndex,
            color: Color(nsColor: paletteColor(colorIndex)),
            pieces: tracks.map { $0.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } }
        )
    }
}

/// 보기 화면에서 섹션 하나의 지도 선에 잠깐 입히는 모양. 창이 열려 있는 동안만 유지하고 파일에 저장하지 않는다.
struct CourseSectionLineStyle: Equatable {
    /// 선의 불투명도(0.1...1).
    var opacity: Double = 1
    /// 경로 색이 '섹션 색'일 때 파일의 섹션 색 대신 쓸 색("#RRGGBB"). nil이면 파일의 색.
    var colorHex: String?
}

/// 투명도를 퍼센트로 보여 주는 작은 버튼. 누르면 슬라이더가 뜬다.
struct OpacityPopoverButton: View {
    @Binding var opacity: Double
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text("\(Int((opacity * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(opacity < 1 ? .primary : .tertiary)
                .frame(width: 34, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("투명도")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled")
                    .foregroundStyle(.secondary)
                Slider(value: $opacity, in: 0.1...1)
                    .controlSize(.small)
                    .frame(width: 140)
                Text("\(Int((opacity * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            .padding(12)
        }
    }
}

/// 코스 보기 화면 왼쪽 창의 '외부파일' 목록. 지도에 참고로 함께 그릴 다른 코스 파일을 레이어처럼 다룬다.
/// 파일마다 보임/숨김, 선 색, 투명도를 정하고 뺄 수 있다.
struct CourseReferenceSectionView: View {
    @Binding var references: [CourseReferenceRoute]
    /// 보고 있는 코스의 파일. 자기 자신은 참고 코스로 넣지 않는다.
    var hostFileURL: URL?

    private static let rowHeight: CGFloat = 28

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("외부파일")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(references.count)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    addCourses()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("지도에 함께 볼 코스 파일 추가")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if references.isEmpty {
                Text("다른 코스 파일을 추가하면 지도에 함께 그립니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($references) { $reference in
                            row($reference)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(height: min(CGFloat(references.count) * Self.rowHeight, 140))
                .padding(.bottom, 6)
            }
        }
    }

    private func row(_ reference: Binding<CourseReferenceRoute>) -> some View {
        let route = reference.wrappedValue
        return HStack(spacing: 6) {
            Button {
                reference.wrappedValue.isVisible.toggle()
            } label: {
                Image(systemName: route.isVisible ? "eye" : "eye.slash")
                    .foregroundStyle(route.isVisible ? .secondary : .tertiary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(route.isVisible ? "숨기기" : "보이기")

            ColorPicker("선 색", selection: reference.color, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28)
                .help("선 색")

            Text(route.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(route.isVisible ? 1 : 0.45)
                .help(route.fileURL.path)

            Spacer(minLength: 4)

            OpacityPopoverButton(opacity: reference.opacity)
                .disabled(!route.isVisible)

            Button {
                references.removeAll { $0.id == route.id }
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("빼기")
        }
        .frame(height: Self.rowHeight)
        .padding(.horizontal, 4)
    }

    @MainActor
    private func addCourses() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = CourseDocument.readableContentTypes
        panel.prompt = "추가"
        panel.message = "지도에 함께 볼 코스 파일을 고르세요."

        guard panel.runModal() == .OK else { return }

        let hostURL = hostFileURL?.standardizedFileURL
        var failed: [String] = []
        for url in panel.urls {
            let standardized = url.standardizedFileURL
            guard standardized != hostURL,
                  !references.contains(where: { $0.fileURL == standardized }) else { continue }
            let colorIndex = CourseReferenceRoute.nextColorIndex(used: references.map(\.colorIndex))
            if let route = try? CourseReferenceRoute.load(from: url, colorIndex: colorIndex) {
                references.append(route)
            } else {
                failed.append(url.lastPathComponent)
            }
        }

        if !failed.isEmpty {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "코스 파일을 불러올 수 없습니다."
            alert.informativeText = failed.joined(separator: "\n")
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}
