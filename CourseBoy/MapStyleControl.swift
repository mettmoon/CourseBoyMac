import SwiftUI
import MapKit

/// 지도 스타일 옵션. MapKit이 제공하는 표준 / 하이브리드 / 위성 모드를 감싸고,
/// Apple 지도 대신 타일을 까는 OpenStreetMap을 더한다.
/// 표준 지도는 시스템 화면 모드와 상관없이 밝은 것과 어두운 것을 따로 고른다.
enum MapStyleOption: String, CaseIterable, Identifiable {
    /// 밝은 표준 지도. 전에 저장한 값("standard")을 그대로 읽으려고 이름을 바꾸지 않는다.
    case standard
    case standardDark
    case hybrid
    case imagery
    case openStreetMap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "표준(밝은)"
        case .standardDark: return "표준(어두운)"
        case .hybrid:   return "하이브리드"
        case .imagery:  return "위성"
        case .openStreetMap: return "OpenStreetMap"
        }
    }

    var symbol: String {
        switch self {
        case .standard: return "map"
        case .standardDark: return "map.fill"
        case .hybrid:   return "globe.americas.fill"
        case .imagery:  return "globe"
        case .openStreetMap: return "map.circle"
        }
    }

    /// - Parameter flat: 지형 기복을 끈다. 평면인 지도 파일을 덮을 때 쓴다.
    func makeConfiguration(flat: Bool = false) -> MKMapConfiguration {
        let elevation: MKMapConfiguration.ElevationStyle = flat ? .flat : .realistic
        switch self {
        case .standard, .standardDark:
            return MKStandardMapConfiguration(elevationStyle: elevation)
        case .hybrid:   return MKHybridMapConfiguration(elevationStyle: elevation)
        case .imagery:  return MKImageryMapConfiguration(elevationStyle: elevation)
        // 타일은 평면 그림이라 지형 기복을 늘 끈다.
        case .openStreetMap: return MKStandardMapConfiguration(elevationStyle: .flat)
        }
    }

    /// 지도에 고정할 화면 모드. nil이면 시스템 설정을 따른다.
    var appearance: NSAppearance? {
        switch self {
        // OpenStreetMap 타일은 밝은 것뿐이라, 축척 같은 지도 위 표시도 밝은 쪽에 맞춘다.
        case .standard, .openStreetMap: return NSAppearance(named: .aqua)
        case .standardDark: return NSAppearance(named: .darkAqua)
        case .hybrid, .imagery: return nil
        }
    }
}

/// AppStorage에서 공유하는 지도 스타일 키.
enum MapStyleStorageKey {
    static let main = "mapStyle.main"
    static let editor = "mapStyle.editor"
}

/// MKMapView에 선택한 스타일을 적용한다.
/// - Parameter flat: 지도 파일 오버레이를 덮은 동안에는 지형 기복을 끈다.
func applyMapStyle(_ style: MapStyleOption, to map: MKMapView, flat: Bool = false) {
    map.appearance = style.appearance
    map.preferredConfiguration = style.makeConfiguration(flat: flat)
    map.syncOpenStreetMapOverlay(style == .openStreetMap)
    map.placeCompass(aboveAttribution: style == .openStreetMap)
}

/// 지도에 마지막으로 적용한 스타일. 같은 값이면 다시 적용하지 않는다.
struct AppliedMapStyle: Equatable {
    var style: MapStyleOption
    var isFlat: Bool
}

/// 지도 우상단에 띄우는 전체 보기 버튼. 누르면 코스 전체가 지도에 들어오게 카메라를 맞춘다.
struct MapFitButton: View {
    /// 무엇을 맞추는지("코스", "경로").
    var subject: String = "코스"
    let action: () -> Void

    var body: some View {
        let helpText = "\(subject) 전체 보기"
        // 옆의 지도 종류 버튼과 같은 모양으로 둔다.
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

/// 지도 우상단에 띄우는 스타일 전환 메뉴. 부모 ZStack 위에 overlay로 사용한다.
struct MapStylePicker: View {
    @Binding var selection: MapStyleOption
    /// 있으면 '경로 색' 섹션을 보여준다. 레이어 목록이 없는 경로·세그먼트 화면에서 쓴다.
    var routeColor: Binding<RouteColorMode>? = nil

    var body: some View {
        Menu {
            // 고른 항목에 체크 표시가 붙도록 켜고 끄는 항목으로 둔다. 메뉴 안의 Label 아이콘은
            // 메뉴가 처음 만들어질 때의 값으로 남아, 고른 뒤에도 체크가 옮겨 가지 않았다.
            // 이미 고른 것을 다시 눌러도 꺼지지 않고 그대로 둔다.
            Section("바탕 지도") {
                ForEach(MapStyleOption.allCases) { option in
                    Toggle(option.label, isOn: Binding(
                        get: { selection == option },
                        set: { if $0 { selection = option } }
                    ))
                }
            }
            MapOverlayMenuSection()
            if let routeColor {
                Section("경로 색") {
                    ForEach(RouteColorMode.allCases) { mode in
                        // 섹션이 없는 경로에서는 단일색상이 곧 기본색이다.
                        Toggle(mode == .solid ? "기본" : mode.label, isOn: Binding(
                            get: { routeColor.wrappedValue == mode },
                            set: { if $0 { routeColor.wrappedValue = mode } }
                        ))
                    }
                }
            }
        } label: {
            Image(systemName: "map")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .help("지도 종류")
    }
}
