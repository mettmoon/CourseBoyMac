import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let coursePlan = UTType(exportedAs: "com.wejoapps.courseboy.course-plan", conformingTo: .xml)
    static var coursePlanFileExtension: UTType {
        UTType(filenameExtension: "csb", conformingTo: .xml) ?? .coursePlan
    }
}

final class CourseDocument: ReferenceFileDocument, @unchecked Sendable {
    typealias Snapshot = Data

    static let readableFilenameExtensions = ["csb", "tcx", "gpx"]
    static let coursePlanFilenameExtensions = ["csb"]

    static var readableContentTypes: [UTType] {
        [.coursePlan, .coursePlanFileExtension, .tcx, .gpx, .xmlGPX]
    }
    static var writableContentTypes: [UTType] { [.coursePlan] }

    static func normalizedReadableFileURL(_ url: URL) -> URL? {
        normalizedFileURL(url, allowedExtensions: readableFilenameExtensions)
    }

    private static func normalizedFileURL(_ url: URL, allowedExtensions: [String]) -> URL? {
        let fileURL: URL
        if (url as NSURL).isFileReferenceURL(), let resolvedURL = (url as NSURL).filePathURL {
            fileURL = resolvedURL
        } else {
            fileURL = url
        }

        guard fileURL.isFileURL else { return nil }
        guard allowedExtensions.contains(fileURL.pathExtension.lowercased()) else { return nil }

        return fileURL.standardizedFileURL
    }

    @Published var course: CourseRecord {
        didSet { observeCourse() }
    }

    private var courseCancellable: AnyCancellable?

    /// 이 문서의 편집 상태. 섹션·제목을 바꾸면 곧바로 `course`에 반영하고 문서의 실행 취소에 올린다.
    /// 문서와 수명이 같아야 실행 취소 기록이 창을 다시 그려도 끊기지 않는다.
    private(set) lazy var editor = CourseEditorDraft(from: course)

    init(course: CourseRecord = CourseRecord(title: "새 코스")) {
        self.course = course
        observeCourse()
    }

    required init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let filename = configuration.file.preferredFilename ?? configuration.file.filename ?? ""
        let fallbackTitle = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension.lowercased()
        let contentType = configuration.contentType

        if ext == "tcx" || contentType.conforms(to: .tcx) {
            course = try CourseTCXFileCoder.makeRecord(from: data, fallbackTitle: fallbackTitle, sourceFilePath: nil)
        } else if ext == "gpx" || contentType.conforms(to: .gpx) || contentType.conforms(to: .xmlGPX) {
            course = try CourseGPXFileCoder.makeRecord(from: data, fallbackTitle: fallbackTitle, sourceFilePath: nil)
        } else {
            course = try CoursePlanFileCoder.makeRecord(from: data)
        }

        observeCourse()
    }

    func snapshot(contentType: UTType) throws -> Data {
        try CoursePlanFileCoder.data(from: course)
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }

    // MARK: - 이미지 레이어

    private var lastImageLayerUndoKey: String?
    private var lastImageLayerUndoTime = Date.distantPast

    /// 이미지 레이어를 바꾸고 실행 취소에 올린다(문서도 변경된 것으로 표시된다).
    /// 슬라이더처럼 잇달아 오는 변경은 `coalescingKey`가 같으면 실행 취소 한 번으로 묶는다.
    func setImageLayers(
        _ layers: [CourseImageLayer],
        undoManager: UndoManager?,
        actionName: String,
        coalescingKey: String? = nil
    ) {
        let old = course.imageLayers
        guard old != layers else { return }
        course.imageLayers = layers
        guard let undoManager else { return }

        let now = Date()
        let isReplaying = undoManager.isUndoing || undoManager.isRedoing
        if !isReplaying, let coalescingKey, coalescingKey == lastImageLayerUndoKey,
           now.timeIntervalSince(lastImageLayerUndoTime) < 1 {
            // 앞서 올린 실행 취소가 이미 처음 상태를 들고 있다.
            lastImageLayerUndoTime = now
            return
        }
        lastImageLayerUndoKey = isReplaying ? nil : coalescingKey
        lastImageLayerUndoTime = now
        undoManager.registerUndo(withTarget: self) { document in
            document.setImageLayers(old, undoManager: undoManager, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    private func observeCourse() {
        courseCancellable = course.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}
