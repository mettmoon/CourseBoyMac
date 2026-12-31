import SwiftUI

/// 메뉴 막대의 '도구' 메뉴. 프로젝트 창의 편집 도구(선택·블레이드·줌·이동·경로)를 고른다.
///
/// 단축키(S·B·Z·H·R)는 메뉴 키 조합으로 걸지 않고 제목에만 적는다. 수식키 없는 키를 메뉴에 걸면
/// 텍스트 필드에 글자를 칠 때도 메뉴가 먼저 가로채므로, 키는 CourseEditKeyMonitor가 계속 맡는다.
struct CourseEditToolCommands: Commands {
    @FocusedValue(\.courseEditToolState) private var state

    var body: some Commands {
        CommandMenu("도구") {
            Picker("편집 도구", selection: Binding(
                get: { state?.tool ?? .selection },
                set: { state?.tool = $0 }
            )) {
                ForEach(CourseEditTool.allCases) { tool in
                    Text("\(tool.title) (\(String(tool.shortcut)))").tag(tool)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(state == nil)
        }
    }
}
