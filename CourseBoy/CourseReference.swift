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

/// 지도 선을 닮은 색 견본. 선 색과 투명도를 그대로 보여 준다.
struct RouteLineSwatch: View {
    /// nil이면 경사도처럼 여러 색으로 칠하는 선이다.
    var color: Color?
    var opacity: Double = 1

    private static let gradeColors: [Color] = [.green, .yellow, .orange, .red]

    var body: some View {
        Capsule()
            .fill(
                color.map { AnyShapeStyle($0) }
                    ?? AnyShapeStyle(LinearGradient(colors: Self.gradeColors, startPoint: .leading, endPoint: .trailing))
            )
            .opacity(opacity)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
            .frame(width: 30, height: 6)
    }
}

/// 선 모양 견본 버튼. 누르면 선 색과 투명도를 한곳에서 고르는 팝오버가 뜬다.
/// `mode`를 주면 팝오버 맨 위에서 경로 색 방식(경사도·섹션 색)도 고른다.
struct RouteLineStyleButton: View {
    /// 코스 선을 칠하는 방식. 모든 섹션이 함께 쓰는 설정이다. nil이면 방식을 고르지 않는다.
    var mode: Binding<RouteColorMode>? = nil
    /// 비포장 구간에 점선을 그을지. 모든 섹션이 함께 쓰는 설정이다. nil이면(노면 정보 없음) 체크박스를 숨긴다.
    var showsSurface: Binding<Bool>? = nil
    /// nil이면 색을 고를 수 없고(경사도 방식) 투명도만 바꾼다.
    var color: Binding<Color>?
    @Binding var opacity: Double
    /// 색 줄 위에 붙이는 설명. 예: "섹션 선 색 (저장되지 않음)".
    var colorCaption: String = "선 색"
    /// 색을 고를 수 없을 때 대신 보여 줄 설명.
    var lockedCaption: String = ""

    @State private var isPresented = false

    private var percentText: String { "\(Int((opacity * 100).rounded()))%" }

    private var helpText: String {
        if let mode { return "경로 색(\(mode.wrappedValue.label))·투명도 \(percentText)" }
        return color == nil ? "선 투명도 \(percentText)" : "선 색·투명도 \(percentText)"
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            RouteLineSwatch(color: color?.wrappedValue, opacity: opacity)
                .frame(width: 40, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(mode != nil ? "경로 색과 투명도" : color == nil ? "선 투명도" : "선 색과 투명도")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 14) {
                if let mode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("경로 색 (모든 섹션 공통)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("경로 색", selection: mode) {
                            ForEach(RouteColorMode.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        if let showsSurface {
                            Toggle("노면 표시 (비포장 구간 점선)", isOn: showsSurface)
                        }
                    }
                }

                if let color {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(colorCaption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        palette(color)
                    }
                } else if !lockedCaption.isEmpty {
                    Text(lockedCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("투명도")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Slider(value: $opacity, in: 0.1...1)
                            .controlSize(.small)
                        Text(percentText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }
            .padding(14)
            .frame(width: 300)
        }
    }

    private func palette(_ color: Binding<Color>) -> some View {
        let currentHex = RouteColorMode.hex(from: NSColor(color.wrappedValue))
        return HStack(spacing: 10) {
            ForEach(SectionPalette.entries) { entry in
                let isCurrent = entry.hex.caseInsensitiveCompare(currentHex) == .orderedSame
                Button {
                    color.wrappedValue = Color(nsColor: SectionPalette.nsColor(entry.hex))
                } label: {
                    Circle()
                        .fill(Color(nsColor: SectionPalette.nsColor(entry.hex)))
                        .frame(width: 22, height: 22)
                        .overlay {
                            if isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(entry.name)
                .accessibilityLabel(entry.name)
            }

            Button {
                isPresented = false
                RouteLineColorPanel.shared.show(initial: NSColor(color.wrappedValue)) { picked in
                    color.wrappedValue = Color(nsColor: picked)
                }
            } label: {
                Image(systemName: "eyedropper")
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("다른 색 고르기…")
            .accessibilityLabel("다른 색 고르기")
        }
    }
}

/// 팔레트에 없는 색을 고를 때 쓰는 시스템 색 패널. 팝오버가 닫힌 뒤에도 고른 색을 이어서 받는다.
@MainActor
final class RouteLineColorPanel: NSObject {
    static let shared = RouteLineColorPanel()

    private var onChange: ((NSColor) -> Void)?
    private var closeObserver: NSObjectProtocol?

    func show(initial: NSColor, onChange: @escaping (NSColor) -> Void) {
        let panel = NSColorPanel.shared
        // 앞서 연결된 대상에 새 색이 들어가지 않게 먼저 끊고 색을 맞춘다.
        self.onChange = nil
        panel.showsAlpha = false
        panel.color = initial
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        self.onChange = onChange

        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange = nil }
            }
        }
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        onChange?(sender.color)
    }
}

/// 이미지 레이어 목록에서 일어난 변경. 문서에 반영하고 실행 취소에 올리는 데 쓴다.
struct CourseImageLayerEdit {
    var layers: [CourseImageLayer]
    var actionName: String
    /// 슬라이더처럼 잇달아 오는 변경을 실행 취소 한 번으로 묶는 열쇠.
    var coalescingKey: String? = nil
}

/// 코스 보기 화면 왼쪽 창의 '외부파일' 목록. 지도에 참고로 함께 그릴 다른 코스 파일과 이미지를 레이어처럼 다룬다.
/// 코스 파일마다 보임/숨김, 선 색, 투명도를 정하고 뺄 수 있다(창이 열려 있는 동안만 유지).
/// 이미지는 보임/숨김, 투명도, 크기, 회전을 정하고 지도에서 직접 끌어 맞출 수 있다(코스 파일에 저장).
struct CourseReferenceSectionView: View {
    @Binding var references: [CourseReferenceRoute]
    /// 보고 있는 코스의 파일. 자기 자신은 참고 코스로 넣지 않는다.
    var hostFileURL: URL?
    /// 코스 선 밑에 깔아 보는 이미지들.
    var imageLayers: [CourseImageLayer] = []
    /// 지도에서 직접 조절하고 있는 이미지.
    var selectedImageLayerID: Binding<UUID?> = .constant(nil)
    /// nil이면 이미지를 넣을 수 없다.
    var onImageLayersEdit: ((CourseImageLayerEdit) -> Void)? = nil

    private var itemCount: Int { references.count + imageLayers.count }

    private static let rowHeight: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("외부파일")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(itemCount)개")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    addCourses()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help(onImageLayersEdit == nil ? "지도에 함께 볼 코스 파일 추가" : "지도에 함께 볼 코스 파일·이미지 추가")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if itemCount == 0 {
                Text(onImageLayersEdit == nil
                     ? "다른 코스 파일을 추가하면 지도에 함께 그립니다."
                     : "다른 코스 파일이나 이미지를 추가하면 지도에 함께 그립니다.")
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
                        ForEach(imageLayers) { layer in
                            CourseImageLayerRow(
                                layer: layer,
                                isAdjusting: selectedImageLayerID.wrappedValue == layer.id,
                                onChange: { updated, actionName, key in updateImageLayer(updated, actionName, key) },
                                onToggleAdjust: {
                                    selectedImageLayerID.wrappedValue =
                                        selectedImageLayerID.wrappedValue == layer.id ? nil : layer.id
                                },
                                onRelink: { relinkImageLayer(layer) },
                                onRemove: { removeImageLayer(layer) }
                            )
                            .frame(height: Self.rowHeight)
                            .padding(.horizontal, 6)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(height: min(CGFloat(itemCount) * Self.rowHeight, 140))
                .padding(.bottom, 6)
            }
        }
    }

    /// 색 패널은 행이 빠진 뒤에도 값을 보낼 수 있어, 위치가 아니라 id로 찾아 쓴다.
    private func colorBinding(id: UUID) -> Binding<Color> {
        Binding(
            get: { references.first { $0.id == id }?.color ?? .clear },
            set: { color in
                if let index = references.firstIndex(where: { $0.id == id }) { references[index].color = color }
            }
        )
    }

    private func opacityBinding(id: UUID) -> Binding<Double> {
        Binding(
            get: { references.first { $0.id == id }?.opacity ?? 1 },
            set: { opacity in
                if let index = references.firstIndex(where: { $0.id == id }) { references[index].opacity = opacity }
            }
        )
    }

    private func row(_ reference: Binding<CourseReferenceRoute>) -> some View {
        let route = reference.wrappedValue
        return HStack(spacing: 8) {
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

            RouteLineStyleButton(
                color: colorBinding(id: route.id),
                opacity: opacityBinding(id: route.id)
            )
            .disabled(!route.isVisible)

            Text(route.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(route.isVisible ? 1 : 0.45)
                .help(route.fileURL.path)

            Spacer(minLength: 4)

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
        .padding(.horizontal, 6)
    }

    @MainActor
    private func addCourses() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = CourseDocument.readableContentTypes + (onImageLayersEdit == nil ? [] : [.image])
        panel.prompt = "추가"
        panel.message = onImageLayersEdit == nil
            ? "지도에 함께 볼 코스 파일을 고르세요."
            : "지도에 함께 볼 코스 파일이나 이미지를 고르세요."

        guard panel.runModal() == .OK else { return }

        let hostURL = hostFileURL?.standardizedFileURL
        var failed: [String] = []
        var addedImages: [CourseImageLayer] = []
        for url in panel.urls {
            let standardized = url.standardizedFileURL
            if onImageLayersEdit != nil, CourseImageLayer.isImageFile(url) {
                if let layer = CourseImageLayer.make(from: url) {
                    addedImages.append(layer)
                } else {
                    failed.append(url.lastPathComponent)
                }
                continue
            }
            guard standardized != hostURL,
                  !references.contains(where: { $0.fileURL == standardized }) else { continue }
            let colorIndex = CourseReferenceRoute.nextColorIndex(used: references.map(\.colorIndex))
            if let route = try? CourseReferenceRoute.load(from: url, colorIndex: colorIndex) {
                references.append(route)
            } else {
                failed.append(url.lastPathComponent)
            }
        }

        if !addedImages.isEmpty {
            // 새로 넣은 이미지가 맨 위에 오게 앞에 넣고, 바로 지도에서 맞출 수 있게 고른다.
            onImageLayersEdit?(CourseImageLayerEdit(layers: addedImages + imageLayers, actionName: "이미지 추가"))
            selectedImageLayerID.wrappedValue = addedImages.first?.id
        }

        if !failed.isEmpty {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "파일을 불러올 수 없습니다."
            alert.informativeText = failed.joined(separator: "\n")
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}

// MARK: - 이미지 레이어

extension CourseReferenceSectionView {
    fileprivate func updateImageLayer(_ updated: CourseImageLayer, _ actionName: String, _ coalescingKey: String?) {
        var layers = imageLayers
        guard let index = layers.firstIndex(where: { $0.id == updated.id }) else { return }
        layers[index] = updated
        onImageLayersEdit?(CourseImageLayerEdit(layers: layers, actionName: actionName, coalescingKey: coalescingKey))
    }

    fileprivate func removeImageLayer(_ layer: CourseImageLayer) {
        if selectedImageLayerID.wrappedValue == layer.id { selectedImageLayerID.wrappedValue = nil }
        onImageLayersEdit?(CourseImageLayerEdit(
            layers: imageLayers.filter { $0.id != layer.id },
            actionName: "이미지 빼기"
        ))
    }

    /// 옮겼거나 지운 이미지 파일을 다시 고른다. 배치는 그대로 두고 비율만 새 그림에 맞춘다.
    @MainActor
    fileprivate func relinkImageLayer(_ layer: CourseImageLayer) {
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
}

/// '외부파일' 목록의 이미지 한 줄. 보임/숨김, 모양 팝오버(투명도·크기·회전), 지도에서 조절, 빼기.
private struct CourseImageLayerRow: View {
    var layer: CourseImageLayer
    var isAdjusting: Bool
    /// 인자: 바뀐 레이어, 실행 취소 이름, 잇단 변경을 묶는 열쇠.
    var onChange: (CourseImageLayer, String, String?) -> Void
    var onToggleAdjust: () -> Void
    var onRelink: () -> Void
    var onRemove: () -> Void

    @State private var showsStyle = false

    private var isMissing: Bool { CourseImageLayerStore.shared.isMissing(layer) }

    private var percentText: String { "\(Int((layer.opacity * 100).rounded()))%" }

    private var widthText: String {
        guard layer.isPlaced else { return "-" }
        return layer.widthMeters >= 1000
            ? String(format: "%.2f km", layer.widthMeters / 1000)
            : String(format: "%.0f m", layer.widthMeters)
    }

    var body: some View {
        let missing = isMissing
        HStack(spacing: 8) {
            Button {
                var updated = layer
                updated.isVisible.toggle()
                onChange(updated, updated.isVisible ? "이미지 보이기" : "이미지 숨기기", nil)
            } label: {
                Image(systemName: layer.isVisible ? "eye" : "eye.slash")
                    .foregroundStyle(layer.isVisible ? .secondary : .tertiary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(layer.isVisible ? "숨기기" : "보이기")

            if missing {
                Button(action: onRelink) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .frame(width: 40, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("이미지 파일을 찾을 수 없습니다. 눌러서 다시 연결합니다.\n\(layer.filePath)")
            } else {
                Button {
                    showsStyle = true
                } label: {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                        .opacity(max(layer.opacity, 0.3))
                        .frame(width: 40, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!layer.isVisible)
                .help("투명도 \(percentText)·크기·회전")
                .accessibilityLabel("이미지 투명도와 크기, 회전")
                .popover(isPresented: $showsStyle, arrowEdge: .trailing) { stylePopover }
            }

            Text(layer.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(layer.isVisible && !missing ? 1 : 0.45)
                .help(layer.filePath)

            Spacer(minLength: 4)

            if !missing {
                Button(action: onToggleAdjust) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .foregroundStyle(isAdjusting ? Color.accentColor : .secondary)
                        .frame(width: 20, height: 20)
                        .background(
                            isAdjusting ? Color.accentColor.opacity(0.18) : .clear,
                            in: RoundedRectangle(cornerRadius: 4)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!layer.isVisible)
                .help(isAdjusting ? "지도에서 조절 끝내기" : "지도에서 끌어서 위치·크기·회전 조절")
                .accessibilityLabel("지도에서 조절")
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("빼기")
        }
    }

    private var opacityBinding: Binding<Double> {
        Binding(
            get: { layer.opacity },
            set: { value in
                var updated = layer
                updated.opacity = value
                onChange(updated, "이미지 투명도 변경", "opacity:\(layer.id)")
            }
        )
    }

    /// 크기는 10 m부터 수천 km까지 넓어서 슬라이더는 로그 눈금으로 움직인다.
    private var logWidthBinding: Binding<Double> {
        Binding(
            get: { log10(max(layer.widthMeters, CourseImageLayer.widthRange.lowerBound)) },
            set: { value in
                var updated = layer
                updated.widthMeters = pow(10, value)
                onChange(updated, "이미지 크기 변경", "width:\(layer.id)")
            }
        )
    }

    private var rotationBinding: Binding<Double> {
        Binding(
            get: { layer.rotationDegrees },
            set: { value in
                var updated = layer
                updated.rotationDegrees = value.rounded()
                onChange(updated, "이미지 회전", "rotation:\(layer.id)")
            }
        )
    }

    private var stylePopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            sliderRow("투명도", valueText: percentText) {
                Slider(value: opacityBinding, in: CourseImageLayer.opacityRange)
            }
            sliderRow("크기 (가로)", valueText: widthText) {
                Slider(
                    value: logWidthBinding,
                    in: log10(CourseImageLayer.widthRange.lowerBound)...log10(CourseImageLayer.widthRange.upperBound)
                )
                .disabled(!layer.isPlaced)
            }
            sliderRow("회전", valueText: "\(Int(layer.rotationDegrees.rounded()))°") {
                Slider(value: rotationBinding, in: -180...180)
            }

            HStack {
                Button("화면에 맞추기") {
                    var updated = layer
                    // 크기를 비우면 지도가 지금 보이는 화면 가운데에 다시 놓는다.
                    updated.widthMeters = 0
                    onChange(updated, "이미지를 화면에 맞추기", nil)
                }
                .help("지금 지도에 보이는 화면 가운데에 맞춰 다시 놓습니다.")
                Button("회전 초기화") {
                    var updated = layer
                    updated.rotationDegrees = 0
                    onChange(updated, "이미지 회전", nil)
                }
                .disabled(layer.rotationDegrees == 0)
                Spacer()
            }
            .controlSize(.small)

            Text("위치는 목록의 조절 버튼을 켜고 지도에서 끌어서 맞춥니다. 배치는 코스 파일에 저장됩니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func sliderRow(
        _ title: String, valueText: String, @ViewBuilder slider: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                slider()
                    .controlSize(.small)
                Text(valueText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            }
        }
    }
}

/// 이미지 레이어를 지도에서 조절하는 동안 지도 위에 띄우는 안내. 보기·편집 지도가 함께 쓴다.
struct CourseImageAdjustBanner: View {
    var layer: CourseImageLayer
    var onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("‘\(layer.name)’ 조절 중")
                    .font(.caption.bold())
                    .lineLimit(1)
                Text(layer.isVisible
                     ? "안쪽을 끌면 이동 · 모서리는 크기 · 위 손잡이는 회전(shift: 15°)"
                     : "숨긴 이미지입니다. 목록에서 보이게 하면 조절할 수 있습니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button("완료", action: onDone)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .padding(.top, 8)
        .frame(maxWidth: 460)
    }
}
