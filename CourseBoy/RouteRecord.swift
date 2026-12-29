import Foundation
import SwiftData
import CourseBoyKit

/// 처리 완료된(또는 처리 중인) 라우트를 DB 에 저장하는 SwiftData 모델.
///
/// 추가 시에는 원본 TCX(raw)와 전체 세그먼트만 저장하고, CoursePoint·내보낼 TCX 는
/// 상세화면에서 현재 `minCategory` 로 매번 즉석 계산한다.
@Model
final class RouteRecord {
    var routeID: String = ""
    var title: String = ""
    var createdAt: Date = Date()

    /// 추가 파이프라인 진행 상태. 진행률(fraction)은 영속하지 않고 RouteListViewModel 이 인메모리로 관리.
    var statusRaw: String = Status.ready.rawValue
    var errorMessage: String?

    /// CoursePoint 최소 카테고리 필터. nil = 전체. 지금은 고르는 화면이 없어 새로 가져온 경로는 늘 nil이다.
    var minCategory: String?
    var trackPointCount: Int = 0
    /// 가져오기가 끝났을 때 센 CoursePoint 수(카테고리 필터 없이 전체). 그 뒤로는 갱신하지 않는다.
    var coursePointCount: Int = 0

    /// 다운로드한 원본 라우트 TCX. CoursePoint/내보낼 TCX 재현의 원천.
    @Attribute(.externalStorage) var tcxData: Data = Data()

    /// 라우트에 포함된 세그먼트 (표시 + Cuesheet 재계산 공용).
    var segments: [SegmentInfo] = []

    init(
        routeID: String,
        title: String,
        createdAt: Date,
        status: Status,
        minCategory: String? = nil,
        trackPointCount: Int = 0,
        coursePointCount: Int = 0,
        tcxData: Data = Data(),
        segments: [SegmentInfo] = []
    ) {
        self.routeID = routeID
        self.title = title
        self.createdAt = createdAt
        self.statusRaw = status.rawValue
        self.minCategory = minCategory
        self.trackPointCount = trackPointCount
        self.coursePointCount = coursePointCount
        self.tcxData = tcxData
        self.segments = segments
    }

    var fileNamePrefix: String {
        "route_\(routeID)"
    }

    // MARK: - 상태

    typealias Status = ImportStatus

    var status: Status {
        get { Status(rawValue: statusRaw) ?? .ready }
        set { statusRaw = newValue.rawValue }
    }
}
