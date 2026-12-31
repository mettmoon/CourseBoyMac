import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let courseBoyProject = UTType(exportedAs: "com.wejoapps.courseboy.project-plan", conformingTo: .xml)
    static var projectFileExtension: UTType {
        UTType(filenameExtension: "csb", conformingTo: .xml) ?? .courseBoyProject
    }
}

final class ProjectDocument: ReferenceFileDocument, @unchecked Sendable {
    typealias Snapshot = Data

    static let readableFilenameExtensions = ["csb", "tcx", "gpx"]
    static let projectFilenameExtensions = ["csb"]

    static var readableContentTypes: [UTType] {
        [.courseBoyProject, .projectFileExtension, .tcx, .gpx, .xmlGPX]
    }
    static var writableContentTypes: [UTType] { [.courseBoyProject] }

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

    @Published var project: ProjectRecord {
        didSet { observeProject() }
    }

    private var projectCancellable: AnyCancellable?

    /// 이 문서의 편집 상태. 섹션·제목을 바꾸면 곧바로 `project`에 반영하고 문서의 실행 취소에 올린다.
    /// 문서와 수명이 같아야 실행 취소 기록이 창을 다시 그려도 끊기지 않는다.
    private(set) lazy var editor = ProjectEditorDraft(from: project)

    init(project: ProjectRecord = ProjectRecord(courseName: ProjectCourse.defaultName(at: 0))) {
        self.project = project
        observeProject()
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
            project = try CourseTCXFileCoder.makeRecord(from: data, fallbackTitle: fallbackTitle, sourceFilePath: nil)
        } else if ext == "gpx" || contentType.conforms(to: .gpx) || contentType.conforms(to: .xmlGPX) {
            project = try CourseGPXFileCoder.makeRecord(from: data, fallbackTitle: fallbackTitle, sourceFilePath: nil)
        } else {
            project = try ProjectFileCoder.makeRecord(from: data)
        }

        observeProject()
    }

    func snapshot(contentType: UTType) throws -> Data {
        try ProjectFileCoder.data(from: project)
    }

    func fileWrapper(snapshot: Data, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot)
    }

    private func observeProject() {
        projectCancellable = project.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}
