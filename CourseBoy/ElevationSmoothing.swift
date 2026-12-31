import Foundation

/// 격자 DEM에서 읽은 고도의 잔 계단을 경로 거리 기준으로 고르게 편다.
///
/// DEM은 1m 단위 정수라 완만한 길에서는 고도가 계단처럼 오르내린다. 화면의 경사도는 앞뒤 100m로
/// 계산해 티가 덜 나지만, 내보낸 파일을 읽는 기기와 누적 상승 계산에는 그대로 드러난다.
enum ElevationSmoothing {
    /// 평활화의 세기. '프로젝트 > 고도 새로고침'의 지도 파일 아래에 약한 것부터 나온다.
    enum Level: String, CaseIterable, Identifiable, Sendable {
        case none
        case light
        case medium
        case strong

        var id: String { rawValue }

        /// 앞뒤로 각각 섞는 범위. DEM 격자(30~60m)의 한 칸 안팎에서 서너 칸까지다.
        var halfWidthKm: Double {
            switch self {
            case .none: return 0
            case .light: return 0.025
            case .medium: return 0.05
            case .strong: return 0.1
            }
        }

        var menuTitle: String {
            switch self {
            case .none: return "평활화 없음"
            case .light: return "약하게 (앞뒤 25m)"
            case .medium: return "보통 (앞뒤 50m)"
            case .strong: return "강하게 (앞뒤 100m)"
            }
        }
    }

    /// 삼각 가중 이동 평균. 가까운 점일수록 크게, `halfWidthKm`에서 0이 되게 섞는다.
    ///
    /// 경로의 양 끝에서는 창을 끝까지의 거리로 줄여, 한쪽 값만 섞여 끝 고도가 쏠리는 일을 막는다.
    /// 점이 몰린 곳이 평균을 끌고 가지 않도록 점마다 맡은 길이만큼 무게를 준다.
    /// - Parameters:
    ///   - elevations: 경로 순서대로의 고도.
    ///   - km: 각 점의 누적 거리. 줄어들지 않아야 한다.
    static func smoothed(_ elevations: [Double], km: [Double], halfWidthKm: Double) -> [Double] {
        let count = elevations.count
        guard count >= 3, km.count == count, halfWidthKm > 0 else { return elevations }
        // 점이 맡은 길이: 앞뒤 점까지 거리의 절반씩.
        let spans = (0..<count).map { index in
            (km[min(index + 1, count - 1)] - km[max(index - 1, 0)]) / 2
        }
        var result = elevations
        var lower = 0
        var upper = 0
        for index in 0..<count {
            let half = min(halfWidthKm, km[index] - km[0], km[count - 1] - km[index])
            guard half > 0 else { continue }
            if lower > index { lower = index }
            while lower > 0, km[lower - 1] > km[index] - half { lower -= 1 }
            while km[lower] <= km[index] - half { lower += 1 }
            if upper < index { upper = index }
            while upper + 1 < count, km[upper + 1] < km[index] + half { upper += 1 }
            while km[upper] >= km[index] + half { upper -= 1 }
            var total = 0.0
            var weightSum = 0.0
            for neighbor in lower...upper {
                let weight = (1 - abs(km[neighbor] - km[index]) / half) * spans[neighbor]
                total += elevations[neighbor] * weight
                weightSum += weight
            }
            if weightSum > 0 { result[index] = total / weightSum }
        }
        return result
    }
}
