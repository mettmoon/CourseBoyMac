import SwiftUI
import CourseBoyKit

struct CourseCommands: Commands {
    @FocusedValue(\.courseCommandHandler) private var handler
    @FocusedValue(\.courseElevationCommandHandler) private var elevationHandler
    @FocusedValue(\.courseSectionCommandHandler) private var sectionHandler

    var body: some Commands {
        CommandMenu("프로젝트") {
            Button("공유 이미지 만들기…") {
                handler?.share()
            }
            .disabled(handler?.canShare != true)

            Divider()

            Button("구간정보 복사하기") {
                handler?.copySegmentInfo()
            }
            .disabled(handler?.canCopySegmentInfo != true)

            Divider()

            Menu("섹션") {
                // 모든 섹션의 선 색을 한 가지로 맞춘다. 프로젝트에 저장되고 실행 취소할 수 있다.
                Menu("모든 섹션 색상 설정") {
                    ForEach(SectionPalette.entries) { entry in
                        Button(entry.name) {
                            sectionHandler?.setAllColors(entry.hex)
                        }
                    }
                    Divider()
                    Button("다른 색…") {
                        guard let sectionHandler else { return }
                        RouteLineColorPanel.shared.show(
                            initial: SectionPalette.nsColor(sectionHandler.initialColorHex)
                        ) { picked in
                            sectionHandler.setAllColors(RouteColorMode.hex(from: picked))
                        }
                    }
                }
                .disabled(sectionHandler?.canSetColors != true)
            }

            Divider()

            // 코스 전체의 고도를 고른 소스에서 다시 받아 덮어쓴다. 섹션 하나만 받으려면 레이어 목록에서 그 섹션의 컨텍스트 메뉴를 쓴다.
            // 소스는 설정에서 추가한 지도 파일 중 DEM이 있는 것들, 그리고 온라인 소스다.
            // 지도 파일은 평활화 세기를 골라 새로고침한다.
            Menu("고도 새로고침") {
                ElevationSourceMenuItems { source in
                    elevationHandler?.refresh(source)
                }
            }
            .disabled(elevationHandler?.canRefresh != true)
        }
    }
}

/// 고도를 받아 올 소스를 고르는 메뉴 항목. 프로젝트 메뉴와 섹션의 컨텍스트 메뉴가 함께 쓴다.
/// 소스는 설정에서 추가한 지도 파일 중 DEM이 있는 것들(평활화 세기를 고른다)과 온라인 소스다.
struct ElevationSourceMenuItems: View {
    var onPick: (ElevationSource) -> Void

    var body: some View {
        let mapFiles = ElevationSource.mapFiles
        if !mapFiles.isEmpty {
            Section("지도 파일") {
                ForEach(mapFiles) { file in
                    Menu(file.name) {
                        ForEach(ElevationSmoothing.Level.allCases) { level in
                            let source = ElevationSource.mapFile(file, smoothing: level)
                            Button(source.menuTitle) { onPick(source) }
                        }
                    }
                }
            }
        }
        Section("온라인") {
            Button(ElevationSource.openMeteo.menuTitle) { onPick(.openMeteo) }
        }
    }
}
