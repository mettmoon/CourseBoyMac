import Foundation
import AppKit
import UniformTypeIdentifiers

extension UTType {
    static var tcx: UTType { UTType(filenameExtension: "tcx") ?? .xml }
}

struct CourseExportOptions {
    /// 파일 안에 적히는 코스 제목. 저장 패널에서 고쳐 쓸 수 있고, 편집 중인 프로젝트의 제목은 바뀌지 않는다.
    var title: String
    /// TCX에서만 쓴다.
    var usesNameAsNotes: Bool = false
    var simplification = CourseExportSimplification()
}

/// TCX·GPX 데이터를 파일로 내보낸다. 경로 화면의 TCX 산출물은 고른 폴더에, 코스는 저장 패널로 고른 위치에 쓴다.
enum Exporter {
    @MainActor
    @discardableResult
    static func saveToFolder(prefix: String, cued: Data, rwgps: Data) -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "저장"
        panel.message = "TCX 파일을 저장할 폴더를 선택하세요"
        guard panel.runModal() == .OK, let dir = panel.url else { return false }

        let cuedURL = dir.appendingPathComponent("\(prefix)_cued.tcx")
        let rwgpsURL = dir.appendingPathComponent("\(prefix)_cued_for_rwgps.tcx")
        do {
            try cued.write(to: cuedURL)
            try rwgps.write(to: rwgpsURL)
            NSWorkspace.shared.activateFileViewerSelecting([cuedURL, rwgpsURL])
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    /// TCX 저장 패널을 띄우고, 사용자가 선택한 옵션을 dataBuilder에 전달해 실제 데이터를 생성한다.
    /// dataBuilder가 nil을 반환하면 저장이 취소된다. 패널에 파일 용량을 미리 보여 줄 때도 dataBuilder를 쓴다.
    /// - Parameter title: 코스 제목. 파일 이름과 패널의 `코스 제목` 칸의 처음 값으로 쓴다.
    /// - Parameter hasSurface: 코스에 노면 정보가 있는지. 있으면 비포장 구간의 밀도를 따로 고를 수 있다.
    @MainActor
    @discardableResult
    static func saveTCX(
        title: String,
        hasSurface: Bool,
        dataBuilder: @escaping (CourseExportOptions) -> Data?
    ) -> Bool {
        save(
            filename: title, type: .tcx, extension: "tcx", message: "TCX 파일로 저장할 위치를 선택하세요",
            accessory: CourseExportAccessoryView(
                title: title, hasSurface: hasSurface, showsNameAsNotes: true, dataBuilder: dataBuilder
            )
        )
    }

    @MainActor
    @discardableResult
    static func saveGPX(
        title: String,
        hasSurface: Bool,
        dataBuilder: @escaping (CourseExportOptions) -> Data?
    ) -> Bool {
        save(
            filename: title, type: .gpx, extension: "gpx", message: "GPX 파일로 저장할 위치를 선택하세요",
            accessory: CourseExportAccessoryView(
                title: title, hasSurface: hasSurface, showsNameAsNotes: false, dataBuilder: dataBuilder
            )
        )
    }

    @MainActor
    private static func save(
        filename: String,
        type: UTType,
        extension fileExtension: String,
        message: String,
        accessory: CourseExportAccessoryView
    ) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = sanitizedFilename(filename) + "." + fileExtension
        panel.prompt = "저장"
        panel.message = message
        panel.accessoryView = accessory

        guard panel.runModal() == .OK, let url = panel.url else { return false }
        accessory.rememberSelection()
        guard let data = accessory.makeData() else {
            NSSound.beep()
            return false
        }

        do {
            try data.write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    private static func sanitizedFilename(_ filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Course" : trimmed
        let invalid = CharacterSet(charactersIn: "/:")
        return base.components(separatedBy: invalid).joined(separator: "-")
    }
}

/// 저장 패널 아래에 붙는 내보내기 옵션. 고른 밀도는 다음 내보내기까지 기억한다.
private final class CourseExportAccessoryView: NSView {
    private static let densityKey = "courseExportDensity"
    private static let unpavedDensityKey = "courseExportUnpavedDensity"

    private let originalTitle: String
    private let hasSurface: Bool
    private let dataBuilder: (CourseExportOptions) -> Data?
    private let titleField = NSTextField()
    private let densityPopUp = NSPopUpButton()
    private let unpavedPopUp = NSPopUpButton()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let nameAsNotesCheckbox = NSButton(
        checkboxWithTitle: "메모의 내용을 name과 같게함", target: nil, action: nil
    )
    /// 덜어내지 않았을 때의 파일 용량. 메모 옵션에 따라 달라지므로 옵션별로 한 번씩만 만든다.
    private var originalByteCounts: [Bool: Int] = [:]

    /// 칸을 비우면 원래 코스 제목으로 내보낸다.
    private var title: String {
        let typed = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? originalTitle : typed
    }

    private var options: CourseExportOptions {
        let densities = CourseExportDensity.allCases
        return CourseExportOptions(
            title: title,
            usesNameAsNotes: nameAsNotesCheckbox.state == .on,
            simplification: CourseExportSimplification(
                density: densities[max(0, densityPopUp.indexOfSelectedItem)],
                unpavedDensity: hasSurface ? densities[max(0, unpavedPopUp.indexOfSelectedItem)] : nil
            )
        )
    }

    init(
        title: String,
        hasSurface: Bool,
        showsNameAsNotes: Bool,
        dataBuilder: @escaping (CourseExportOptions) -> Data?
    ) {
        self.originalTitle = title
        self.hasSurface = hasSurface
        self.dataBuilder = dataBuilder
        super.init(frame: .zero)

        let defaults = UserDefaults.standard
        let densities = CourseExportDensity.allCases
        let density = defaults.string(forKey: Self.densityKey).flatMap(CourseExportDensity.init) ?? .standard
        // 비포장 밀도를 고른 적이 없으면 포장 구간과 같은 값에서 시작한다.
        let unpavedDensity = defaults.string(forKey: Self.unpavedDensityKey).flatMap(CourseExportDensity.init) ?? density

        densityPopUp.addItems(withTitles: densities.map(\.label))
        densityPopUp.selectItem(at: densities.firstIndex(of: density) ?? 0)
        unpavedPopUp.addItems(withTitles: densities.map(\.label))
        unpavedPopUp.selectItem(at: densities.firstIndex(of: unpavedDensity) ?? 0)
        for control in [densityPopUp, unpavedPopUp, nameAsNotesCheckbox] {
            control.target = self
            control.action = #selector(selectionChanged)
        }
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        // 노면 정보가 있으면 `포인트 밀도` 아래에 포장·비포장 구간을 묶고, 없으면 한 줄로 둔다.
        titleField.stringValue = title
        titleField.placeholderString = title
        titleField.lineBreakMode = .byTruncatingTail
        titleField.usesSingleLineMode = true

        var rows: [[NSView]] = [[NSTextField(labelWithString: "코스 제목:"), titleField]]
        let densityHeaderRow = rows.count
        if hasSurface {
            let header = NSTextField(labelWithString: "포인트 밀도")
            header.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            rows.append([header, NSGridCell.emptyContentView])
            rows.append([NSTextField(labelWithString: "포장 구간:"), densityPopUp])
            rows.append([NSTextField(labelWithString: "비포장 구간:"), unpavedPopUp])
        } else {
            rows.append([NSTextField(labelWithString: "포인트 밀도:"), densityPopUp])
        }
        rows.append([NSGridCell.emptyContentView, summaryLabel])
        if showsNameAsNotes {
            rows.append([NSGridCell.emptyContentView, nameAsNotesCheckbox])
        }

        let grid = NSGridView(views: rows)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 6
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        if hasSurface {
            grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: densityHeaderRow, length: 1))
            grid.cell(atColumnIndex: 0, rowIndex: densityHeaderRow).xPlacement = .leading
            grid.row(at: densityHeaderRow).topPadding = 6
        }
        if showsNameAsNotes {
            grid.row(at: rows.count - 1).topPadding = 6
        }
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
            titleField.widthAnchor.constraint(equalToConstant: 280),
        ])
        updateSummary()
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 지금 고른 옵션으로 내보낼 데이터.
    func makeData() -> Data? {
        dataBuilder(options)
    }

    func rememberSelection() {
        let selection = options.simplification
        let defaults = UserDefaults.standard
        defaults.set(selection.density.rawValue, forKey: Self.densityKey)
        // 노면 정보가 없는 코스에서는 메뉴가 보이지 않으므로 전에 고른 값을 그대로 둔다.
        if let unpavedDensity = selection.unpavedDensity {
            defaults.set(unpavedDensity.rawValue, forKey: Self.unpavedDensityKey)
        }
    }

    @objc private func selectionChanged() {
        updateSummary()
    }

    private func updateSummary() {
        let options = options
        guard let original = originalByteCount(usesNameAsNotes: options.usesNameAsNotes),
              let exported = dataBuilder(options)?.count else {
            summaryLabel.stringValue = ""
            return
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let text = { (bytes: Int) in formatter.string(fromByteCount: Int64(bytes)) }
        if exported >= original {
            summaryLabel.stringValue = "파일 용량 \(text(original)) (원본 그대로)"
        } else {
            let percent = Int((Double(exported) / Double(original) * 100).rounded())
            summaryLabel.stringValue = "파일 용량 \(text(original)) → \(text(exported)) (\(percent)%)"
        }
    }

    private func originalByteCount(usesNameAsNotes: Bool) -> Int? {
        if let cached = originalByteCounts[usesNameAsNotes] { return cached }
        let count = dataBuilder(
            CourseExportOptions(title: title, usesNameAsNotes: usesNameAsNotes, simplification: .original)
        )?.count
        originalByteCounts[usesNameAsNotes] = count
        return count
    }
}
