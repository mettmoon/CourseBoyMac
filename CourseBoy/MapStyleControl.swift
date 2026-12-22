import SwiftUI
import MapKit
import CourseBoyMapFile

/// 지도 종류. MapKit이 제공하는 표준 / 하이브리드 / 위성 모드를 감싸고,
/// Apple 지도 대신 타일을 까는 OpenStreetMap과 사용자가 넣은 지도 파일을 더한다.
/// 표준 지도와 지도 파일은 시스템 화면 모드와 상관없이 밝은 것과 어두운 것을 따로 고른다.
enum MapStyleOption: Hashable, Identifiable {
    case standard
    case standardDark
    case hybrid
    case imagery
    case openStreetMap
    /// 사용자가 넣은 지도 파일. 파일이 덮지 않는 곳과 지명은 같은 밝기의 표준 지도가 채운다.
    case mapFile(UUID, dark: Bool)

    /// 지도 파일 말고, 늘 고를 수 있는 종류.
    static let builtIn: [MapStyleOption] = [.standard, .standardDark, .hybrid, .imagery, .openStreetMap]

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "표준(밝은)"
        case .standardDark: return "표준(어두운)"
        case .hybrid:   return "하이브리드"
        case .imagery:  return "위성"
        case .openStreetMap: return "OpenStreetMap"
        case .mapFile(_, let dark): return dark ? "지도 파일(어두운)" : "지도 파일(밝은)"
        }
    }

    /// 지도 파일이면 그 파일.
    var mapFileID: UUID? {
        if case .mapFile(let id, _) = self { return id }
        return nil
    }

    func makeConfiguration() -> MKMapConfiguration {
        switch self {
        case .standard, .standardDark:
            return MKStandardMapConfiguration(elevationStyle: .realistic)
        case .hybrid:   return MKHybridMapConfiguration(elevationStyle: .realistic)
        case .imagery:  return MKImageryMapConfiguration(elevationStyle: .realistic)
        // 타일과 지도 파일은 평면 그림이라 지형 기복을 끈다.
        case .openStreetMap, .mapFile: return MKStandardMapConfiguration(elevationStyle: .flat)
        }
    }

    /// 지도에 고정할 화면 모드. nil이면 시스템 설정을 따른다.
    /// 지도 파일은 이 화면 모드를 따라 밝은 색이나 어두운 색으로 그려진다.
    var appearance: NSAppearance? {
        switch self {
        // OpenStreetMap 타일은 밝은 것뿐이라, 축척 같은 지도 위 표시도 밝은 쪽에 맞춘다.
        case .standard, .openStreetMap: return NSAppearance(named: .aqua)
        case .standardDark: return NSAppearance(named: .darkAqua)
        case .hybrid, .imagery: return nil
        case .mapFile(_, let dark): return NSAppearance(named: dark ? .darkAqua : .aqua)
        }
    }
}

/// 설정에 저장하는 값. 전에 저장한 값("standard" 등)을 그대로 읽는다.
extension MapStyleOption: RawRepresentable {
    private static let mapFilePrefix = "mapFile:"
    private static let darkSuffix = ":dark"

    init?(rawValue: String) {
        if let builtIn = Self.builtIn.first(where: { $0.rawValue == rawValue }) {
            self = builtIn
            return
        }
        guard rawValue.hasPrefix(Self.mapFilePrefix) else { return nil }
        var rest = rawValue.dropFirst(Self.mapFilePrefix.count)
        let dark = rest.hasSuffix(Self.darkSuffix)
        if dark { rest = rest.dropLast(Self.darkSuffix.count) }
        guard let id = UUID(uuidString: String(rest)) else { return nil }
        self = .mapFile(id, dark: dark)
    }

    var rawValue: String {
        switch self {
        case .standard: return "standard"
        case .standardDark: return "standardDark"
        case .hybrid: return "hybrid"
        case .imagery: return "imagery"
        case .openStreetMap: return "openStreetMap"
        case .mapFile(let id, let dark):
            return Self.mapFilePrefix + id.uuidString + (dark ? Self.darkSuffix : "")
        }
    }
}

extension MapStyleOption {
    /// 저장된 값이 가리키는 지도 종류. 지도 파일을 빼거나 '지도에서 보기'를 껐으면 밝은 표준 지도로 돌아간다.
    @MainActor static func stored(_ rawValue: String) -> MapStyleOption {
        guard let style = MapStyleOption(rawValue: rawValue) else { return .standard }
        if let id = style.mapFileID, !MapFileStore.shared.displayableFiles.contains(where: { $0.id == id }) {
            return .standard
        }
        return style
    }

    /// 전에는 지도 파일을 기본 지도 위에 덮는 오버레이로 따로 골랐다. 그렇게 골라 둔 지도 파일을
    /// 두 화면의 지도 종류로 옮긴다.
    @MainActor static func migrateStoredOverlay(in defaults: UserDefaults = .standard) {
        let toneKey = "mapOverlay.tone"
        let store = MapFileStore.shared
        if let file = store.displayMap {
            let style = MapStyleOption.mapFile(file.id, dark: defaults.string(forKey: toneKey) == "dark")
            defaults.set(style.rawValue, forKey: MapStyleStorageKey.main)
            defaults.set(style.rawValue, forKey: MapStyleStorageKey.editor)
        }
        if store.displayMapID != nil {
            store.displayMapID = nil
        }
        defaults.removeObject(forKey: toneKey)
    }
}

/// AppStorage에서 공유하는 지도 스타일 키.
enum MapStyleStorageKey {
    static let main = "mapStyle.main"
    static let editor = "mapStyle.editor"
}

/// MKMapView에 선택한 스타일을 적용한다. 지도 파일의 그림은 `syncMapFileOverlay`가 따로 깐다.
func applyMapStyle(_ style: MapStyleOption, to map: MKMapView) {
    map.appearance = style.appearance
    map.preferredConfiguration = style.makeConfiguration()
    map.syncOpenStreetMapOverlay(style == .openStreetMap)
}

/// 지도 우상단에 띄우는 스타일 전환 메뉴. 부모 ZStack 위에 overlay로 사용한다.
struct MapStylePicker: View {
    @Binding var selection: MapStyleOption
    /// 있으면 '경로 색' 섹션을 보여준다. 섹션 목록이 없는 경로·세그먼트 화면에서 쓴다.
    var routeColor: Binding<RouteColorMode>? = nil

    var body: some View {
        Menu {
            // 고른 항목에 체크 표시가 붙도록 켜고 끄는 항목으로 둔다. 메뉴 안의 Label 아이콘은
            // 메뉴가 처음 만들어질 때의 값으로 남아, 고른 뒤에도 체크가 옮겨 가지 않았다.
            // 이미 고른 것을 다시 눌러도 꺼지지 않고 그대로 둔다.
            Section("지도") {
                ForEach(MapStyleOption.builtIn) { option in
                    toggle(option.label, for: option)
                }
                // '지도에서 보기'를 켠 지도 파일도 같은 목록에서 고른다.
                ForEach(MapFileStore.shared.displayableFiles) { file in
                    toggle("\(file.name)(밝은)", for: .mapFile(file.id, dark: false))
                    toggle("\(file.name)(어두운)", for: .mapFile(file.id, dark: true))
                }
            }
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

    private func toggle(_ label: String, for option: MapStyleOption) -> some View {
        Toggle(label, isOn: Binding(
            get: { selection == option },
            set: { if $0 { selection = option } }
        ))
    }
}
