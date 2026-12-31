import AppKit
import Observation
import SwiftUI

/// 프로젝트 화면 지도·고도 그래프에서 클릭이 하는 일을 정하는 도구. 한 번에 하나만 고른다.
enum CourseEditTool: String, CaseIterable, Identifiable {
    /// 경로 위 클릭은 섹션 고르기와 지점 고정, 빈 곳 클릭은 선택 해제만 한다.
    case selection
    /// 경로를 클릭하면 그 자리에서 섹션을 나눈다.
    case blade
    /// 클릭하면 한 단계 확대, option을 누른 채 클릭하면 한 단계 축소한다.
    case zoom
    /// 끌어서 화면만 옮긴다. 클릭은 아무 일도 하지 않는다.
    /// 다른 도구를 쓰다가도 스페이스를 누르고 있는 동안은 이 도구로 잠깐 바뀐다.
    case pan
    /// 지도를 클릭하면 그 자리까지 경로를 잇는다. 경로에 붙지 않는다.
    case route

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selection: "선택"
        case .blade: "블레이드"
        case .zoom: "줌"
        case .pan: "이동"
        case .route: "경로"
        }
    }

    var symbol: String {
        switch self {
        case .selection: "cursorarrow"
        case .blade: "scissors"
        case .zoom: "plus.magnifyingglass"
        case .pan: "hand.raised"
        case .route: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }

    var shortcut: Character {
        switch self {
        case .selection: "S"
        case .blade: "B"
        case .zoom: "Z"
        case .pan: "H"
        case .route: "R"
        }
    }

    /// 버튼에 마우스를 올리면 뜨는 힌트. 단축키는 화면에 따로 적지 않고 여기에만 둔다.
    var helpText: String {
        let detail = switch self {
        case .selection: "경로를 클릭해 섹션을 고르고 지점을 고정한다"
        case .blade: "지도·고도 그래프의 경로를 클릭해 섹션을 나눈다"
        case .zoom: "클릭·오른쪽(지도는 위쪽도) 드래그로 확대, option을 누르면 축소"
        case .pan: "끌어서 화면을 옮긴다\n다른 도구에서도 스페이스를 누르고 있는 동안 이 도구로 바뀐다"
        case .route: "지도를 클릭한 자리까지 경로를 잇는다\n경유지: 끌어서 이동, 우클릭으로 추가·삭제"
        }
        let header = "\(title) (\(shortcut))\n\(detail)"
        return self == .pan ? header : header + "\n스페이스+드래그: 화면 이동"
    }

    /// 하드웨어 키 코드(입력 소스와 상관없이 같은 키). 한글 입력 중에도 단축키가 먹게 한다.
    fileprivate var keyCode: UInt16 {
        switch self {
        case .selection: 1   // S
        case .blade: 11      // B
        case .zoom: 6        // Z
        case .pan: 4         // H
        case .route: 15      // R
        }
    }

    /// RoutePoint 핸들을 끌어 옮길 수 있는지. 경로 도구에서만 옮긴다.
    var allowsRoutePointDrag: Bool { self == .route }
}

/// 편집 도구와 도구에 영향을 주는 키(option·스페이스) 상태. 지도와 고도 그래프가 함께 읽는다.
@MainActor
@Observable
final class CourseEditToolState {
    var tool: CourseEditTool = .selection
    /// option 키를 누르고 있는지. 줌 모드에서 축소로 바꾼다.
    var isOptionDown = false
    /// 스페이스 바를 누르고 있는지. 누르는 동안은 고른 도구 대신 이동 도구가 된다.
    var isSpaceDown = false
    /// 이동 도구로 드래그하는 중인지. 커서를 쥔 손으로 바꾼다.
    var isPanning = false

    /// 지금 실제로 듣는 도구. 스페이스를 누르고 있는 동안은 고른 도구와 상관없이 이동 도구다.
    var activeTool: CourseEditTool { isSpaceDown ? .pan : tool }
    /// 이동 도구가 듣는 중인지(이동 도구를 골랐거나 스페이스를 누르고 있다). 드래그는 화면 이동만 한다.
    var isPanActive: Bool { activeTool == .pan }

    /// 경로 위 hover 표시(점·말풍선)와 경로를 고치는 우클릭 항목을 끌지. 화면만 다루는 이동·줌 도구에서 끈다.
    var suppressesRouteInteraction: Bool { isPanActive || tool == .zoom }

    /// 지금 지도·고도 그래프 위에 보일 커서. nil이면 기본 화살표.
    /// 경로 도구의 마커 커서는 지도에서만 보이므로 여기서는 nil이다(`mapCursor`).
    var cursor: NSCursor? {
        if isPanActive { return isPanning ? .closedHand : .openHand }
        switch tool {
        case .selection, .route, .pan: return nil
        case .blade: return EditToolCursors.blade
        case .zoom: return isOptionDown ? EditToolCursors.zoomOut : EditToolCursors.zoomIn
        }
    }

    /// 지도 위에 보일 커서. 경로 도구에서는 마커 모양이며, 편집할 레이어가 없으면(`routeBlocked`)
    /// 대각선을 그은 사용 불가 마커를 보인다.
    func mapCursor(routeBlocked: Bool) -> NSCursor? {
        guard tool == .route, !isSpaceDown else { return cursor }
        return routeBlocked ? EditToolCursors.routeBlocked : EditToolCursors.route
    }

    /// 마우스가 가만히 있어도 키 이벤트 뒤에 커서를 다시 맞춰야 하는지. 도구 커서를 쓰는 동안이다.
    var usesToolCursor: Bool { cursor != nil || tool == .route }

    /// SwiftUI 뷰(고도 그래프) 위에 보일 포인터. `cursor`와 같은 모양이며 nil이면 기본 화살표.
    /// SwiftUI ScrollView 안에서는 NSView 커서 사각형이 먹히지 않아 pointerStyle로 바꾼다.
    var pointerStyle: PointerStyle? {
        if isPanActive { return isPanning ? .grabActive : .grabIdle }
        guard let cursor else { return nil }
        let size = cursor.image.size
        guard size.width > 0, size.height > 0 else { return nil }
        return .image(Image(nsImage: cursor.image),
                      hotSpot: UnitPoint(x: cursor.hotSpot.x / size.width,
                                         y: cursor.hotSpot.y / size.height))
    }

    /// 클릭으로 도구 동작을 해도 되는지. 이동 도구가 듣는 중이면 화면 이동만 한다.
    var acceptsToolClicks: Bool { !isPanActive }

    /// 스페이스를 뗐을 때의 처리. 이동 도구를 고른 채라면 끌던 드래그는 그대로 이어진다.
    func releaseSpace() {
        isSpaceDown = false
        if !isPanActive { isPanning = false }
    }

    /// 스페이스 keyUp을 받지 못한 채 키가 이미 떨어져 있으면 실제 키보드 상태에 맞춘다. 맞췄으면 true.
    /// 마우스를 누르고 있는 동안 뗀 스페이스의 keyUp은 오지 않을 수 있어 마우스 이벤트 때 확인한다.
    @discardableResult
    func releaseSpaceIfKeyIsUp() -> Bool {
        guard isSpaceDown,
              !CGEventSource.keyState(.combinedSessionState, key: CourseEditKeyMonitor.spaceKeyCode) else { return false }
        releaseSpace()
        return true
    }

    func resetTransientKeys() {
        isOptionDown = false
        isSpaceDown = false
        isPanning = false
    }

    /// 도구 커서를 보이는 뷰(지도, 고도 그래프). 마우스가 움직이지 않을 때 커서를 직접 바꾸려고 둔다.
    @ObservationIgnored private let cursorHosts = NSHashTable<NSView>.weakObjects()

    func registerCursorHost(_ view: NSView) {
        cursorHosts.add(view)
    }

    /// 마우스가 도구 커서를 쓰는 뷰 위에 있으면 지금 커서로 바꾼다.
    /// 단축키로 도구를 바꾸면 마우스 이벤트가 없어 커서가 그대로 남으므로 키 이벤트 뒤에 부른다.
    func applyCursorUnderMouse() {
        for view in cursorHosts.allObjects {
            guard let window = view.window, window.isKeyWindow, !view.isHiddenOrHasHiddenAncestor else { continue }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if view.visibleRect.contains(point) {
                // 지도는 경로 도구의 마커 커서처럼 지도에서만 쓰는 커서를 따로 가진다.
                if let map = view as? HoverMapView {
                    // 지도 위에 띄운 다른 UI(장소 검색 칸 등) 위에서는 그 UI의 커서를 둔다.
                    if map.isPointerOnMap { (map.toolCursor ?? .arrow).set() }
                } else {
                    (cursor ?? .arrow).set()
                }
                return
            }
        }
    }
}

/// 고도 그래프처럼 SwiftUI로 그린 영역 위에 도구 커서를 보이는 투명 뷰. 클릭은 받지 않는다.
///
/// AppKit은 화면을 그릴 때마다 마우스 아래 커서를 다시 정하며, 이때 cursorUpdate 추적 영역을 가진
/// 가장 안쪽 뷰에 묻는다. 이 뷰가 없으면 SwiftUI NSHostingView가 받아 화살표로 되돌리므로,
/// 마우스를 움직이지 않으면 단축키로 바꾼 도구 커서가 곧바로 사라진다.
struct EditToolCursorHost: NSViewRepresentable {
    var state: CourseEditToolState

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.state = state
        state.registerCursorHost(view)
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.state = state
        state.registerCursorHost(view)
    }

    final class HostView: NSView {
        weak var state: CourseEditToolState?
        private var cursorArea: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            if let cursorArea { removeTrackingArea(cursorArea) }
            let area = NSTrackingArea(rect: .zero,
                                      options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            cursorArea = area
            super.updateTrackingAreas()
        }

        override func cursorUpdate(with event: NSEvent) {
            (state?.cursor ?? .arrow).set()
        }
    }
}

/// 편집 창이 키 창일 때 도구 단축키(S·B·Z·H·R)와 option·스페이스를 가로챈다.
/// 텍스트를 입력하는 중이면 키를 그대로 흘려 보낸다.
/// 창이 처음 열릴 때 AppKit이 첫 텍스트 칸(장소 검색)에 커서를 넣는 것을 걷어 내고,
/// 텍스트 칸 밖을 누르면 입력을 끝내 단축키가 다시 듣게 한다.
@MainActor
final class CourseEditKeyMonitor {
    /// 스페이스 바의 하드웨어 키 코드.
    nonisolated static let spaceKeyCode: UInt16 = 49
    /// ESC의 하드웨어 키 코드.
    nonisolated static let escapeKeyCode: UInt16 = 53
    private var monitor: Any?
    private var mouseMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var becomeKeyObserver: NSObjectProtocol?
    /// 창이 열리며 저절로 잡힌 입력 포커스를 이미 걷어 냈는지.
    private var didClearInitialFocus = false

    /// `onEscape`는 텍스트 입력 중이 아닐 때 ESC를 누르면 부른다. true를 돌려주면 ESC를 여기서 끝내고,
    /// false면 그대로 흘려 보낸다.
    func start(state: CourseEditToolState, window: @escaping () -> NSWindow?,
               onEscape: @escaping @MainActor () -> Bool = { false }) {
        stop()
        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { event in
            MainActor.assumeIsolated {
                guard let editWindow = window(), event.window === editWindow else { return event }
                switch event.type {
                case .leftMouseDown, .rightMouseDown:
                    Self.endTypingIfClickedOutsideText(event, in: editWindow)
                default:
                    // 끄는 동안 스페이스를 떼면 keyUp을 놓쳐 이동 도구에 머물 수 있다. 실제 키 상태에 맞춘다.
                    let released = state.releaseSpaceIfKeyIsUp()
                    // 드래그가 끝나면 고른 도구의 커서로 되돌린다.
                    if released || (event.type == .leftMouseUp && state.usesToolCursor) {
                        DispatchQueue.main.async { state.applyCursorUnderMouse() }
                    }
                }
                return event
            }
        }
        if !didClearInitialFocus {
            if let editWindow = window() {
                clearInitialFocus(in: editWindow)
            }
            becomeKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let editWindow = window(), note.object as? NSWindow === editWindow else { return }
                    self.clearInitialFocus(in: editWindow)
                }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                let editWindow = window()
                let cursorBefore = state.cursor
                let toolBefore = state.tool
                let result = Self.handle(event, state: state, window: editWindow, onEscape: onEscape)
                // 키로 커서가 바뀌었거나 도구 커서를 쓰는 중이면, 이벤트 처리와 커서 영역 재계산이
                // 끝난 뒤 마우스 아래 커서를 다시 맞춘다. 마우스를 움직이지 않아도 바로 보이게 한다.
                if let editWindow, event.window === editWindow,
                   state.usesToolCursor || state.cursor !== cursorBefore || state.tool != toolBefore {
                    DispatchQueue.main.async { state.applyCursorUnderMouse() }
                }
                return result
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
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        removeBecomeKeyObserver()
    }

    private func removeBecomeKeyObserver() {
        if let becomeKeyObserver { NotificationCenter.default.removeObserver(becomeKeyObserver) }
        becomeKeyObserver = nil
    }

    /// 창이 열리며 AppKit이 첫 텍스트 칸에 넣은 커서를 한 번만 걷어 낸다.
    /// 창이 키 창이 된 뒤에 포커스를 정하므로 다음 런루프에서 확인한다.
    private func clearInitialFocus(in window: NSWindow) {
        guard window.isKeyWindow else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window, !self.didClearInitialFocus else { return }
                self.didClearInitialFocus = true
                self.removeBecomeKeyObserver()
                if window.firstResponder is NSText {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }

    /// 텍스트를 입력하는 중에 텍스트 칸이 아닌 곳(지도·그래프·목록)을 누르면 입력을 끝낸다.
    private static func endTypingIfClickedOutsideText(_ event: NSEvent, in window: NSWindow) {
        guard window.firstResponder is NSText,
              let frameView = window.contentView?.superview else { return }
        // 창의 맨 위 뷰는 superview가 없으니 hitTest 좌표가 창 좌표와 같다.
        var view = frameView.hitTest(event.locationInWindow)
        while let current = view {
            if current is NSText || current is NSTextField { return }
            view = current.superview
        }
        window.makeFirstResponder(nil)
    }

    private static func handle(_ event: NSEvent, state: CourseEditToolState, window: NSWindow?,
                               onEscape: @MainActor () -> Bool) -> NSEvent? {
        guard let window, event.window === window else { return event }

        if event.type == .flagsChanged {
            state.isOptionDown = event.modifierFlags.contains(.option)
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        // 텍스트 입력 중(필드 편집기가 first responder)이면 손대지 않는다.
        let isTyping = window.firstResponder is NSText

        if event.keyCode == spaceKeyCode {
            if event.type == .keyUp {
                guard state.isSpaceDown else { return event }
                state.releaseSpace()
                return nil
            }
            guard !isTyping, modifiers.isEmpty else { return event }
            state.isSpaceDown = true
            return nil
        }

        if event.keyCode == escapeKeyCode {
            // 입력 중의 ESC는 그 칸(이름 바꾸기·검색 취소)이 받는다.
            guard event.type == .keyDown, !isTyping, modifiers.isEmpty, !event.isARepeat, onEscape() else {
                return event
            }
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

    /// 경로 도구 커서. 지도 마커 모양이며 뾰족한 끝이 클릭 지점이다.
    static let route = makeMarker(blocked: false)
    /// 편집할 레이어가 없어 경로를 이을 수 없을 때의 커서. 흐린 마커에 대각선을 긋는다.
    static let routeBlocked = makeMarker(blocked: true)

    private static func makeMarker(blocked: Bool) -> NSCursor {
        let size = NSSize(width: 24, height: 30)
        let tip = CGPoint(x: 12, y: 1.5)
        let image = NSImage(size: size, flipped: false) { _ in
            let center = CGPoint(x: 12, y: 19.5)
            let radius: CGFloat = 8.5
            let pin = NSBezierPath()
            pin.move(to: tip)
            pin.curve(to: CGPoint(x: center.x - radius, y: center.y),
                      controlPoint1: CGPoint(x: 11, y: 7), controlPoint2: CGPoint(x: center.x - radius, y: 11))
            pin.appendArc(withCenter: center, radius: radius, startAngle: 180, endAngle: 0, clockwise: true)
            pin.curve(to: tip,
                      controlPoint1: CGPoint(x: center.x + radius, y: 11), controlPoint2: CGPoint(x: 13, y: 7))
            pin.close()
            pin.lineJoinStyle = .round
            pin.lineWidth = 3
            NSColor.white.setStroke()
            pin.stroke()
            (blocked ? NSColor(white: 0.55, alpha: 1) : NSColor.black).setFill()
            pin.fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)).fill()

            if blocked {
                // 왼쪽 위에서 오른쪽 아래로 긋는 사용 불가 표시. 흰 테두리로 지도 위에서도 보이게 한다.
                let slash = NSBezierPath()
                slash.move(to: CGPoint(x: 3, y: 27))
                slash.line(to: CGPoint(x: 21, y: 5))
                slash.lineCapStyle = .round
                slash.lineWidth = 5
                NSColor.white.setStroke()
                slash.stroke()
                slash.lineWidth = 2.5
                NSColor.systemRed.setStroke()
                slash.stroke()
            }
            return true
        }
        // NSCursor의 hotSpot은 왼쪽 위가 원점이다.
        return NSCursor(image: image, hotSpot: CGPoint(x: tip.x, y: size.height - tip.y))
    }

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

/// 지도와 고도 그래프 사이에 두는 편집 도구 막대.
struct CourseEditToolBar: View {
    @Bindable var state: CourseEditToolState

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CourseEditTool.allCases) { tool in
                toolButton(tool)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(.bar)
    }

    private func toolButton(_ tool: CourseEditTool) -> some View {
        // 스페이스를 누르고 있는 동안은 이동 버튼이 잠깐 켜지고, 떼면 고른 도구로 돌아온다.
        let isSelected = state.activeTool == tool
        let symbol = tool == .zoom && state.isOptionDown ? "minus.magnifyingglass" : tool.symbol
        return Button {
            state.tool = tool
        } label: {
            // 이름·단축키는 마우스를 올리면 뜨는 힌트(help)로만 보여 준다.
            Image(systemName: symbol)
                .font(.callout)
                .frame(width: 28, height: 22)
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .help(tool.helpText)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
