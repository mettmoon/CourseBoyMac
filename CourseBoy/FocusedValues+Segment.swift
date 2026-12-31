import SwiftUI
import CourseBoyKit

extension FocusedValues {
    @Entry var routeCommandHandler: RouteCommandHandler? = nil
    @Entry var courseCommandHandler: CourseCommandHandler? = nil
    @Entry var courseFileCommandHandler: CourseFileCommandHandler? = nil
    @Entry var courseElevationCommandHandler: CourseElevationCommandHandler? = nil
    @Entry var courseSectionCommandHandler: CourseSectionCommandHandler? = nil
    /// 프로젝트 창의 편집 도구 상태. 도구 메뉴가 읽고 바꾼다.
    @Entry var courseEditToolState: CourseEditToolState? = nil
    @Entry var createCourseAction: (() -> Void)? = nil
    @Entry var addRouteAction: (() -> Void)? = nil
}

/// Commands 블록에서는 창의 상태와 RouteListViewModel 에 접근할 수 없으므로,
/// 워크스페이스 윈도우가 액션 클로저를 묶어서 FocusedValue 로 주입한다.
struct RouteCommandHandler {
    var export: () -> Void
    var redownload: () -> Void
    var delete: () -> Void
    var makeIntoCourse: () -> Void
    var canExport: Bool
}

struct CourseCommandHandler {
    var share: () -> Void
    var copySegmentInfo: () -> Void
    var canShare: Bool
    var canCopySegmentInfo: Bool
}

struct CourseFileCommandHandler {
    var exportTCX: () -> Void
    var exportGPX: () -> Void
    /// TCX·GPX 공통. 내보낼 경로가 있을 때만 켠다.
    var canExport: Bool
}

/// 프로젝트 창이 넣는 '고도 새로고침' 동작. 코스 전체의 고도를 다시 받는다.
struct CourseElevationCommandHandler {
    var refresh: (ElevationSource) -> Void
    /// 경로가 있고 새로고침 중이 아닐 때만 켠다.
    var canRefresh: Bool
}

/// 프로젝트 창이 넣는 섹션 메뉴 동작. 프로젝트에 저장된다.
struct CourseSectionCommandHandler {
    /// 모든 섹션의 선 색을 한 가지("#RRGGBB")로 맞춘다.
    var setAllColors: (String) -> Void
    /// 색 패널을 열 때 처음 보여 줄 색("#RRGGBB").
    var initialColorHex: String?
    /// 섹션이 있을 때만 켠다.
    var canSetColors: Bool
}
