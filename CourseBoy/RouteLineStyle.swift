import AppKit
import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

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

/// 레이어 목록의 이미지 한 줄. 보임/숨김, 모양 팝오버(투명도·크기·회전), 지도에서 조절, 빼기.
struct CourseImageLayerRow: View {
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
