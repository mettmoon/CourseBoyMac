import SwiftUI

struct CourseCommands: Commands {
    @FocusedValue(\.courseCommandHandler) private var handler
    @FocusedValue(\.courseElevationCommandHandler) private var elevationHandler

    var body: some Commands {
        CommandMenu("코스") {
            Button("편집…") {
                handler?.edit()
            }
            .disabled(handler == nil)
            .keyboardShortcut("E", modifiers: [.command])

            Button("공유 이미지 만들기…") {
                handler?.share?()
            }
            .disabled(handler?.canShare != true)

            Divider()

            Button("구간정보 복사하기") {
                handler?.copySegmentInfo()
            }
            .disabled(handler?.canCopySegmentInfo != true)

            Divider()

            // 편집 중인 코스 전체의 고도를 고른 소스에서 다시 받아 덮어쓴다.
            // 소스는 설정에서 추가한 지도 파일 중 DEM이 있는 것들, 그리고 온라인 소스다.
            // 지도 파일은 평활화 세기를 골라 새로고침한다.
            Menu("고도 새로고침") {
                let mapFiles = ElevationSource.mapFiles
                if !mapFiles.isEmpty {
                    Section("지도 파일") {
                        ForEach(mapFiles) { file in
                            Menu(file.name) {
                                ForEach(ElevationSmoothing.Level.allCases) { level in
                                    let source = ElevationSource.mapFile(file, smoothing: level)
                                    Button(source.menuTitle) {
                                        elevationHandler?.refresh(source)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("온라인") {
                    Button(ElevationSource.openMeteo.menuTitle) {
                        elevationHandler?.refresh(.openMeteo)
                    }
                }
            }
            .disabled(elevationHandler?.canRefresh != true)
        }
    }
}
