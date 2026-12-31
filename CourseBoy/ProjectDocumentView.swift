import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CourseBoyKit

struct ProjectDocumentView: View {
    @ObservedObject var document: ProjectDocument
    var container: AppContainer
    var fileURL: URL?

    @State private var showing3D = false
    @State private var showingShare = false
    /// 지도에서 직접 조절하고 있는 이미지 레이어.
    @State private var selectedImageLayerID: UUID?
    @State private var registeredRecentFileURL: URL?

    var body: some View {
        // 보기와 편집이 한 화면이다. 바꾼 내용은 곧바로 문서에 반영되고 실행 취소할 수 있다.
        ProjectEditorView(
            project: document.project,
            draft: document.editor,
            selectedImageLayerID: $selectedImageLayerID,
            onShare: { showingShare = true },
            onShow3D: { showing3D = true }
        )
        // 창 제목은 문서 파일 이름이고, 부제로 지금 고른 코스를 보여 준다.
        .navigationSubtitle(document.project.currentCourseName)
        .onAppear {
            closeWelcomeWindows()
            registerRecentCourseIfNeeded()
            detachFromImportedSourceFileIfNeeded()
        }
        .onChange(of: fileURL) { _, _ in
            registerRecentCourseIfNeeded()
        }
        .sheet(isPresented: $showing3D) {
            Course3DPreview(project: document.project)
        }
        .sheet(isPresented: $showingShare) {
            CourseShareView(project: document.project)
        }
        .focusedSceneValue(
            \.courseCommandHandler,
            CourseCommandHandler(
                share: { showingShare = true },
                copySegmentInfo: { copySegmentInfoToPasteboard() },
                canShare: !document.project.allTrackPoints.isEmpty,
                canCopySegmentInfo: !document.project.segmentSnapshots.isEmpty
            )
        )
    }

    private func copySegmentInfoToPasteboard() {
        let text = document.project.segmentClipboardText
        guard !text.isEmpty else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(text, forType: .string) {
            NSSound.beep()
        }
    }

    private func registerRecentCourseIfNeeded() {
        guard let fileURL,
              let normalizedURL = ProjectDocument.normalizedReadableFileURL(fileURL),
              normalizedURL != registeredRecentFileURL
        else { return }

        NSDocumentController.shared.noteNewRecentDocumentURL(normalizedURL)
        registeredRecentFileURL = normalizedURL
    }

    /// TCX·GPX 는 읽기만 하고 원본을 고쳐 쓰지 않는다. 그런 파일로 열린 문서는 원본과의 연결을 끊어
    /// 저장하지 않은 새 csb 문서로 바꾼다. 그래야 저장할 때 원본을 덮어쓰지 않고 csb 저장 창이 뜬다.
    private func detachFromImportedSourceFileIfNeeded() {
        guard let fileURL,
              let sourceURL = ProjectDocument.normalizedReadableFileURL(fileURL),
              CourseImportFileCoder.readableFilenameExtensions.contains(sourceURL.pathExtension.lowercased())
        else { return }

        // 문서 열기 절차가 끝난 뒤에 바꾼다.
        DispatchQueue.main.async {
            guard let nsDocument = NSDocumentController.shared.documents.first(where: {
                $0.fileURL?.standardizedFileURL == sourceURL
            }) else { return }

            nsDocument.fileURL = nil
            nsDocument.fileType = UTType.courseBoyProject.identifier
            nsDocument.fileModificationDate = nil
            nsDocument.displayName = sourceURL.deletingPathExtension().lastPathComponent

            // 원본과 끊긴 문서는 파일도 자동저장본도 없어서, 그대로 앱이 종료되면 다시 열 때 창만 복원되고
            // 내용은 빈 프로젝트가 된다. 자동저장본을 미리 만들어 두어 프로젝트가 그대로 복원되게 한다.
            // 변경이 없는 문서는 자동저장이 아무 일도 하지 않으므로 변경된 것으로 표시한 뒤 저장하고,
            // 편집 없이 창을 닫을 때 저장 여부를 묻지 않도록 저장이 끝나면 표시를 되돌린다.
            nsDocument.updateChangeCount(.changeDone)
            nsDocument.autosave(withImplicitCancellability: false) { _ in
                nsDocument.updateChangeCount(.changeCleared)
            }
        }
    }

    private func closeWelcomeWindows() {
        closeWelcomeWindowsNow()
        DispatchQueue.main.async {
            closeWelcomeWindowsNow()
        }
    }

    private func closeWelcomeWindowsNow() {
        NSApp.windows
            .filter { $0.identifier?.rawValue == "CourseBoyWelcomeWindow" }
            .forEach { $0.close() }
    }
}

private struct Course3DPreview: View {
    @ObservedObject var project: ProjectRecord

    var body: some View {
        let pts = project.allTrackPoints
        Group {
            if pts.isEmpty {
                ContentUnavailableView {
                    Label("경로 데이터 없음", systemImage: "mountain.2")
                } description: {
                    Text("이 프로젝트에는 아직 경로 데이터가 없습니다.")
                }
            } else {
                Route3DView(trackPoints: pts)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
    }
}
