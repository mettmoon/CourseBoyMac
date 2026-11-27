import AppKit
import Observation
import SwiftUI

/// 편집 화면 지도·고도 그래프에서 클릭이 하는 일을 정하는 도구. 한 번에 하나만 고른다.
enum CourseEditTool: String, CaseIterable, Identifiable {
    /// 경로 위 클릭은 지점 고정, 빈 곳 클릭은 선택 해제만 한다.
    case selection
    /// 경로를 클릭하면 그 자리에서 섹션을 나눈다.
    case blade
    /// 클릭하면 한 단계 확대, option을 누른 채 클릭하면 한 단계 축소한다.
    case zoom
    /// 지도를 클릭하면 그 자리까지 경로를 잇는다. 경로에 붙지 않는다.
    case route

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selection: "선택"
        case .blade: "블레이드"
        case .zoom: "줌"
        case .route: "경로"
        }
    }

    var symbol: String {
        switch self {
        case .selection: "cursorarrow"
        case .blade: "scissors"
        case .zoom: "plus.magnifyingglass"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    var shortcut: Character {
        switch self {
        case .selection: "S"
        case .blade: "B"
        case .zoom: "Z"
        case .route: "R"
        }
    }

    var helpText: String {
        switch self {
        case .selection: "선택 모드 (S): 경로를 클릭해 지점을 고른다"
        case .blade: "블레이드 모드 (B): 지도·고도 그래프의 경로를 클릭해 섹션을 나눈다"
        case .zoom: "줌 모드 (Z): 클릭하면 확대, option+클릭하면 축소"
        case .route: "경로 모드 (R): 지도를 클릭한 자리까지 경로를 잇는다"
        }
    }

    /// 하드웨어 키 코드(입력 소스와 상관없이 같은 키). 한글 입력 중에도 단축키가 먹게 한다.
    fileprivate var keyCode: UInt16 {
        switch self {
        case .selection: 1   // S
        case .blade: 11      // B
        case .zoom: 6        // Z
        case .route: 15      // R
        }
    }

    /// RoutePoint 핸들을 끌어 옮길 수 있는지.
    var allowsRoutePointDrag: Bool { self == .selection || self == .route }
}

/// 편집 도구와 도구에 영향을 주는 키(option·스페이스) 상태. 지도와 고도 그래프가 함께 읽는다.
@MainActor
@Observable
final class CourseEditToolState {
    var tool: CourseEditTool = .selection
    /// option 키를 누르고 있는지. 줌 모드에서 축소로 바꾼다.
    var isOptionDown = false
    /// 스페이스 바를 누르고 있는지. 누르는 동안 드래그는 화면 이동만 한다.
    var isSpaceDown = false
    /// 스페이스를 누른 채 드래그하는 중인지. 커서를 쥔 손으로 바꾼다.
    var isPanning = false

    /// 지금 지도·고도 그래프 위에 보일 커서. nil이면 기본 화살표.
    var cursor: NSCursor? {
        if isSpaceDown { return isPanning ? .closedHand : .openHand }
        switch tool {
        case .selection, .route: return nil
        case .blade: return EditToolCursors.blade
        case .zoom: return isOptionDown ? EditToolCursors.zoomOut : EditToolCursors.zoomIn
        }
    }

    /// 클릭으로 도구 동작을 해도 되는지. 스페이스를 누르고 있으면 화면 이동만 한다.
    var acceptsToolClicks: Bool { !isSpaceDown }

    func resetTransientKeys() {
        isOptionDown = false
        isSpaceDown = false
        isPanning = false
    }
}

/// 편집 창이 키 창일 때 도구 단축키(S·B·Z·R)와 option·스페이스를 가로챈다.
/// 텍스트를 입력하는 중이면 키를 그대로 흘려 보낸다.
@MainActor
final class CourseEditKeyMonitor {
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    func start(state: CourseEditToolState, window: @escaping () -> NSWindow?) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                Self.handle(event, state: state, window: window())
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { state.resetTransientKeys() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    private static func handle(_ event: NSEvent, state: CourseEditToolState, window: NSWindow?) -> NSEvent? {
        guard let window, event.window === window else { return event }

        if event.type == .flagsChanged {
            state.isOptionDown = event.modifierFlags.contains(.option)
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        // 텍스트 입력 중(필드 편집기가 first responder)이면 손대지 않는다.
        let isTyping = window.firstResponder is NSText
        let spaceKeyCode: UInt16 = 49

        if event.keyCode == spaceKeyCode {
            if event.type == .keyUp {
                guard state.isSpaceDown else { return event }
                state.isSpaceDown = false
                state.isPanning = false
                return nil
            }
            guard !isTyping, modifiers.isEmpty else { return event }
            state.isSpaceDown = true
            return nil
        }

        guard event.type == .keyDown, !isTyping, modifiers.isEmpty, !event.isARepeat,
              let tool = CourseEditTool.allCases.first(where: { $0.keyCode == event.keyCode }) else {
            return event
        }
        state.tool = tool
        return nil
    }
}

/// 편집 도구 커서. SF Symbol에 흰 테두리를 둘러 어떤 지도 위에서도 보이게 한다.
@MainActor
enum EditToolCursors {
    static let blade = make(symbol: "scissors", hotSpot: CGPoint(x: 0.5, y: 0.5))
    static let zoomIn = make(symbol: "plus.magnifyingglass", hotSpot: CGPoint(x: 0.42, y: 0.42))
    static let zoomOut = make(symbol: "minus.magnifyingglass", hotSpot: CGPoint(x: 0.42, y: 0.42))

    private static func make(symbol: String, hotSpot: CGPoint) -> NSCursor {
        let side: CGFloat = 24
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return .crosshair }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let size = base.size
            let origin = CGPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2)
            func draw(_ color: NSColor, dx: CGFloat, dy: CGFloat) {
                let tinted = NSImage(size: size, flipped: false) { r in
                    base.draw(in: r)
                    color.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(at: CGPoint(x: origin.x + dx, y: origin.y + dy),
                            from: .zero, operation: .sourceOver, fraction: 1)
            }
            for dx in [-1.5, 0, 1.5] as [CGFloat] {
                for dy in [-1.5, 0, 1.5] as [CGFloat] where dx != 0 || dy != 0 {
                    draw(.white, dx: dx, dy: dy)
                }
            }
            draw(.black, dx: 0, dy: 0)
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: side * hotSpot.x, y: side * hotSpot.y))
    }
}

/// 덮은 영역 위에서 커서를 바꾸는 투명 뷰. 클릭은 받지 않는다.
struct EditToolCursorArea: NSViewRepresentable {
    var cursor: NSCursor?

    func makeNSView(context: Context) -> CursorView { CursorView() }

    func updateNSView(_ view: CursorView, context: Context) {
        guard view.cursor !== cursor else { return }
        view.cursor = cursor
        view.window?.invalidateCursorRects(for: view)
        // 이미 영역 위에 있으면 커서 사각형이 다시 계산될 때까지 기다리지 않고 바로 바꾼다.
        if let window = view.window {
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if view.bounds.contains(point) { (cursor ?? .arrow).set() }
        }
    }

    final class CursorView: NSView {
        var cursor: NSCursor?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() {
            if let cursor { addCursorRect(bounds, cursor: cursor) }
        }
    }
}

/// 지도와 고도 그래프 사이에 두는 편집 도구 막대.
struct CourseEditToolBar: View {
    @Bindable var state: CourseEditToolState

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CourseEditTool.allCases) { tool in
                toolButton(tool)
            }
            Spacer(minLength: 0)
            if state.tool == .zoom {
                Text(state.isOptionDown ? "클릭해서 축소" : "클릭해서 확대 · option+클릭 축소")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("스페이스+드래그로 화면 이동")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.leading, 8)
        }
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(.bar)
    }

    private func toolButton(_ tool: CourseEditTool) -> some View {
        let isSelected = state.tool == tool
        let symbol = tool == .zoom && state.isOptionDown ? "minus.magnifyingglass" : tool.symbol
        return Button {
            state.tool = tool
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .frame(width: 16)
                Text(tool.title)
                Text(String(tool.shortcut))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(tool.helpText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
