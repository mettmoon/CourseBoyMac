import SwiftUI
import AppKit
import CourseBoyKit

// MARK: - ElevationChartView

struct ElevationChartView: View {
    let trackPoints: [TrackPoint]
    var markers: [ElevationMarker] = []
    /// 외부에서 강조해서 표시할 위치 (누적 거리, km). 큐시트 항목 선택 시 사용.
    var focusedDistanceKm: Double? = nil
    @Binding var hoverInfo: RouteHoverInfo?
    /// 선택한 구간(km). 차트 드래그 중에도 갱신된다 (`isDragging == true`).
    var rangeSelection: Binding<ChartRangeSelection?>? = nil
    /// 그래프 클릭으로 지정한 임시 선택 위치(km). nil이면 표시되지 않는다.
    var pinnedDistanceKm: Binding<Double?>? = nil
    /// 지정하면 구간이 선택돼 있는 동안 상단 툴바에 "구간 선택 해제" 버튼을 보여 주고, 누르면 호출한다.
    var onClearRangeSelection: (() -> Void)? = nil
    /// 외부(구간 목록 등)에서 강조 표시할 거리 구간(km). 드래그 선택과 달리 인스펙터를 열지 않는다.
    var highlightedRangeKm: ClosedRange<Double>? = nil
    /// true면 구간 선택이 확정될 때(드래그 종료 등) 해당 구간이 차트 폭을 꽉 채우도록 확대·스크롤한다.
    var zoomsToRangeSelection: Bool = false
    /// 값이 바뀔 때마다 전체 보기(경로 전체가 한 화면)로 되돌린다. ESC로 구간 해제 시 사용.
    var zoomResetToken: Int = 0
    /// 호버 위치에서 우클릭 → "큐시트 추가하기" 선택 시 호출. 인자: 코스 누적 거리(km).
    var onAddCueAtHover: ((Double) -> Void)? = nil
    /// 호버 위치에서 우클릭 → "여기서 섹션 분할" 선택 시 호출. 인자: 코스 누적 거리(km).
    var onSplitSectionAtHover: ((Double) -> Void)? = nil
    /// 호버 위치에서 우클릭 → "이 위치에서 카카오 검색" 선택 시 호출.
    var onSearchAtHover: ((RouteHoverInfo) -> Void)? = nil
    /// 차트 배경(아무 곳)을 클릭했을 때 호출. 큐 포커스 해제 등에 사용.
    var onBackgroundClick: (() -> Void)? = nil
    /// 비포장 구간(km). 이 구간의 고도 선은 점선으로 긋는다.
    var unpavedRangesKm: [ClosedRange<Double>] = []
    /// 노면을 알 수 없는 구간(km). 이 구간에는 고도 선을 긋지 않는다.
    var unknownSurfaceRangesKm: [ClosedRange<Double>] = []
    /// 섹션별 거리 구간(km)과 색. 둘 이상이면 그래프 바닥에 섹션 색 띠를 그린다.
    var sectionBands: [ElevationSectionBand] = []
    /// 선택·경로 도구에서 그래프를 클릭하면 호출. 인자: 코스 누적 거리(km).
    /// false를 돌려주면 누른 지점을 고정하지 않는다.
    var onTapDistance: ((Double) -> Bool)? = nil
    /// 프로젝트 화면의 도구 상태. 지정하면 블레이드·줌 클릭, 스페이스+드래그 화면 이동, 도구 커서를 쓴다.
    var toolState: CourseEditToolState? = nil
    /// true면 상단 툴바에 큐시트 표시를 켜고 끄는 버튼을 둔다. 끄면 부르는 쪽이 `markers`를 비운다.
    var showsCuesheetToggle: Bool = false
    /// true면 그래프 높이를 고정하지 않고 받은 높이에 맞춰 늘이고 줄인다(분할 뷰 아래 칸).
    /// 이때 커스텀 비율의 고도(pt/m) 값은 높이가 정하므로 고를 수 없다.
    var fillsAvailableHeight: Bool = false

    @State private var scale: CGFloat = 1.0
    @State private var actualRowCount: Int = 0
    @State private var viewWidth: CGFloat = 0
    @State private var chartBodyHeight: CGFloat = 120
    /// fillsAvailableHeight일 때 그래프 영역(툴바 아래)이 받은 높이.
    @State private var availableChartHeight: CGFloat = 0
    @State private var showCustomPopover = false
    /// 가로 스크롤 위치. 구간 확대 시 정확한 x 오프셋으로 이동하는 데 쓴다.
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    /// 새 배율로 레이아웃이 끝난 뒤 스크롤할 구간. 콘텐츠 폭 변경을 감지했을 때 적용한다.
    @State private var pendingRangeScroll: ChartRangeSelection?
    /// 실제로 레이아웃된 차트 콘텐츠 폭.
    @State private var laidOutContentWidth: CGFloat = 0
    /// 현재 가로 스크롤 위치. 콘텐츠 맨 왼쪽이 보이는 영역 왼쪽 끝에 닿았을 때가 0이다.
    @State private var scrollOffsetX: CGFloat = 0
    /// 새 배율로 레이아웃이 끝난 뒤 옮길 가로 스크롤 위치(줌 도구 클릭).
    @State private var pendingScrollX: CGFloat?
    /// 스페이스+드래그를 시작할 때의 스크롤 위치.
    @State private var panStartOffsetX: CGFloat?
    /// 줌 도구로 드래그를 시작할 때의 배율과 기준 지점.
    @State private var zoomScrubStart: ZoomGestureStart?
    /// 핀치를 시작할 때의 배율과 기준 지점.
    @State private var magnifyStart: ZoomGestureStart?
    /// 가로 스크롤을 맡은 AppKit 스크롤 뷰에 닿는 다리. 확대 기준 지점을 잡을 때 포인터와
    /// 스크롤 위치를 여기서 직접 읽고, 스크롤 위치도 여기에 직접 쓴다.
    @State private var scrollBridge = ChartScrollBridge()

    /// 확대 제스처(줌 도구 드래그, 핀치)를 시작할 때의 배율과 기준 지점.
    private struct ZoomGestureStart {
        let scale: CGFloat
        /// 기준 지점이 콘텐츠 폭에서 차지하는 비율(0~1).
        let anchorRatio: CGFloat
        /// 기준 지점의 화면(보이는 영역) 안 x 위치.
        let screenX: CGFloat
    }
    /// 이만큼(pt) 가로로 끌면 배율이 두 배가 된다.
    private let zoomScrubPointsPerDoubling: CGFloat = 120

    /// Canvas 매 프레임 elevPts/Path 재계산을 피하기 위한 캐시.
    /// SwiftUI View struct 는 매번 재생성되지만, @State 로 참조 타입을 들고 있으면
    /// 뷰 인스턴스 수명 동안 값이 유지된다.
    @State private var elevationCache = ElevationCache()

    private final class ElevationCache {
        var signature: String = ""
        /// 정규화(0~1) 좌표. size, eleRange 가 바뀌어도 signature 는 유지되므로
        /// 실제 그리기 시 size 로 곱해서 재사용한다.
        var normalized: [CGPoint] = []
        var breakBeforeIndices: Set<Int> = []
        /// `normalized`와 같은 순서의 거리·고도·순간 경사도. 경사도 면을 칠할 때 쓴다.
        var gradeSamples: [RouteGradeColoring.Sample] = []
    }

    private func normalizedElevationPoints(minEle: Double, eleSpan: Double) -> [CGPoint] {
        // trackPoints.count + 처음/끝 좌표 + eleRange + 고도 내용으로 시그니처.
        // 고도는 나중에 채워질 수 있어(DEM 조회) 점 개수·거리·최저/최고가 그대로여도
        // 고도 있는 점 수와 합이 바뀌면 다시 계산해야 한다.
        var boundaryCount = 0
        var elevatedCount = 0
        var eleSum = 0.0
        for (index, tp) in trackPoints.enumerated() {
            if let e = tp.ele {
                elevatedCount += 1
                eleSum += e
            }
            guard index > 0 else { continue }
            let previous = trackPoints[index - 1]
            let isDifferentLocation = previous.lat != tp.lat || previous.lon != tp.lon
            if tp.cumKm <= previous.cumKm + 0.000_000_1 && isDifferentLocation { boundaryCount += 1 }
        }
        let sig = String(
            format: "%d|%.4f|%.4f|%.2f|%.2f|%d|%d|%.3f",
            trackPoints.count,
            trackPoints.first?.cumKm ?? 0,
            trackPoints.last?.cumKm ?? 0,
            minEle, eleSpan, boundaryCount,
            elevatedCount, eleSum
        )
        if elevationCache.signature == sig {
            return elevationCache.normalized
        }
        var result: [CGPoint] = []
        result.reserveCapacity(trackPoints.count)
        var breaks: Set<Int> = []
        var pendingBreak = false
        for (index, tp) in trackPoints.enumerated() {
            if index > 0 {
                let previous = trackPoints[index - 1]
                let isDifferentLocation = previous.lat != tp.lat || previous.lon != tp.lon
                if tp.cumKm <= previous.cumKm + 0.000_000_1, isDifferentLocation {
                    pendingBreak = true
                }
            }
            guard let e = tp.ele, totalKm > 0 else { continue }
            if pendingBreak, !result.isEmpty {
                breaks.insert(result.count)
                pendingBreak = false
            }
            let nx = tp.cumKm / totalKm
            let ny = (e - minEle) / eleSpan
            result.append(CGPoint(x: nx, y: ny))
        }
        elevationCache.normalized = result
        elevationCache.breakBeforeIndices = breaks
        // 고도가 있는 포인트만 모으므로 `result`와 순서·개수가 같다.
        let gradeSamples = RouteGradeColoring.gradeSamples(trackPoints)
        elevationCache.gradeSamples = gradeSamples.count == result.count ? gradeSamples : []
        elevationCache.signature = sig
        return result
    }

    private let rowHeight: CGFloat = 16
    private let rowPad: CGFloat = 4
    private let minPixelsPerKm: CGFloat = 40
    private let maxScale: CGFloat = 30.0
    private let scaleStep: CGFloat = 1.4
    /// 레이블 pill 이 캔버스 가장자리에서 떨어지는 최소 간격.
    private let labelEdgeInset: CGFloat = 2
    private static let markerLabelFont = NSFont.systemFont(ofSize: 9, weight: .medium)
    private static let countLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    private static let rangeLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    /// 실제 렌더링 폭. 글자 수 기반 추정은 한글처럼 넓은 글자에서 pill 보다
    /// 텍스트가 넓어져 가장자리에서 텍스트만 잘리는 문제가 있었다.
    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// 폭 `width` 인 레이블의 중심 x 를 [inset, canvasWidth - inset] 안으로 끌어온다.
    private func clampedLabelOriginX(centerX: CGFloat, width: CGFloat, canvasWidth: CGFloat) -> CGFloat {
        let minX = labelEdgeInset
        let maxX = max(minX, canvasWidth - width - labelEdgeInset)
        return min(max(centerX - width / 2, minX), maxX)
    }
    private let maxMarkerRows = 4
    /// 경사도 면을 나눌 최소 화면 간격(pt). 이보다 가까운 포인트는 합쳐 평균 경사로 칠한다.
    private static let minimumGradeSegmentWidth: CGFloat = 2
    /// 그래프 바닥 섹션 띠의 높이(pt).
    private static let sectionBandHeight: CGFloat = 2

    /// 자연 너비: scale=1 일 때의 콘텐츠 폭
    private var naturalWidth: CGFloat { CGFloat(totalKm) * minPixelsPerKm }

    /// 전체 경로가 한 화면에 딱 맞는 스케일
    private var minScale: CGFloat {
        guard viewWidth > 0, naturalWidth > 0 else { return 1.0 }
        return viewWidth / naturalWidth
    }

    private var stripH: CGFloat {
        visibleRowCount == 0 ? 0 : rowPad + CGFloat(visibleRowCount) * rowHeight + rowPad
    }
    private var totalHeight: CGFloat { stripH + bodyHeight + axisLabelHeight + Self.scrollIndicatorRoom }
    /// 가로 스크롤 막대 자리.
    private static let scrollIndicatorRoom: CGFloat = 16
    private static let minimumBodyHeight: CGFloat = 20
    /// 실제로 그리는 그래프 본문 높이. 받은 높이에 맞출 때는 마커 줄·눈금·스크롤 막대 자리를 뺀 나머지다.
    private var bodyHeight: CGFloat {
        guard fillsAvailableHeight, availableChartHeight > 0 else { return chartBodyHeight }
        return max(Self.minimumBodyHeight,
                   availableChartHeight - stripH - axisLabelHeight - Self.scrollIndicatorRoom)
    }
    /// 그래프 아래 거리 눈금 레이블 자리. 레이블이 경사도 면·섹션 띠와 겹치지 않게 그래프 밖에 둔다.
    private let axisLabelHeight: CGFloat = 14
    private let toolbarHeight: CGFloat = 24
    private var visibleRowCount: Int { min(actualRowCount, maxMarkerRows) }

    var body: some View {
        // 분할 막대를 내려 패널이 좁아져도 툴바 높이는 그대로 두고, 그래프 쪽만 줄여 잘라 낸다.
        VStack(spacing: 0) {
            chartToolbar
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Divider()
                .layoutPriority(1)
            chartContent
                .frame(minHeight: 0, idealHeight: totalHeight,
                       maxHeight: fillsAvailableHeight ? .infinity : totalHeight, alignment: .top)
                .clipped()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { h in
                    guard fillsAvailableHeight, h != availableChartHeight else { return }
                    availableChartHeight = h
                    recalcRowCount()
                }
        }
    }

    private var chartContent: some View {
        GeometryReader { geo in
            // contentWidth: naturalWidth * scale, 최소 뷰 너비
            let contentWidth = max(geo.size.width, naturalWidth * scale)
            let placements = computePlacements(contentWidth: contentWidth)
            let hiddenMarkerCount = placements.filter { $0.row >= maxMarkerRows }.count

            ZStack(alignment: .bottomTrailing) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        Canvas { ctx, size in
                            drawChart(ctx: ctx, size: size,
                                      stripH: stripH, placements: placements,
                                      hiddenMarkerCount: hiddenMarkerCount,
                                      hoverInfo: hoverInfo,
                                      focusedDistanceKm: focusedDistanceKm,
                                      pinnedDistanceKm: pinnedDistanceKm?.wrappedValue,
                                      rangeSelection: rangeSelection?.wrappedValue,
                                      highlightedRangeKm: highlightedRangeKm)
                        }
                        .frame(width: contentWidth, height: stripH + bodyHeight + axisLabelHeight)
                        .pointerStyle(toolState?.pointerStyle)
                        .overlay(alignment: .leading) {
                            // 가로 스크롤 자동이동용 invisible anchors
                            scrollAnchors(contentWidth: contentWidth)
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                            laidOutContentWidth = width
                            applyPendingRangeScroll()
                            applyPendingScrollX()
                        }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                // 이동·줌 도구는 화면만 다루므로 hover 지점을 잡지 않는다.
                                if toolState?.suppressesRouteInteraction == true {
                                    if hoverInfo != nil { hoverInfo = nil }
                                } else {
                                    updateHover(location: location, contentWidth: contentWidth)
                                }
                            case .ended:
                                hoverInfo = nil
                            }
                        }
                        .onChange(of: toolState?.suppressesRouteInteraction) { _, suppressed in
                            // 마우스를 움직이지 않고 이동·줌 도구로 바꿔도(스페이스 포함) 떠 있던 hover를 걷는다.
                            if suppressed == true, hoverInfo != nil { hoverInfo = nil }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { value in
                                    handleRangeDragChanged(value: value, contentWidth: contentWidth)
                                }
                                .onEnded { value in
                                    handleRangeDragEnded(value: value, contentWidth: contentWidth)
                                }
                        )
                        .gesture(
                            SpatialTapGesture()
                                .onEnded { value in
                                    handleTap(location: value.location, contentWidth: contentWidth)
                                }
                        )
                        .background(
                            WheelZoomView(bridge: scrollBridge) { delta in applyZoom(delta: delta) }
                        )
                        .simultaneousGesture(
                            // 스페이스를 누른 채 드래그하면 그래프를 가로로 옮기고, 줌 도구로 드래그하면 확대·축소한다.
                            // 스크롤·확대하면 콘텐츠 좌표가 따라 움직이므로 전역 좌표로 이동량을 잰다.
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in handlePanChanged(value: value) }
                                .onEnded { _ in handlePanEnded() }
                        )
                        .overlay(
                            RightClickCatcher(onRightClick: {
                                guard let info = hoverInfo, onAddCueAtHover != nil else { return }
                                showRightClickMenu(info: info)
                            })
                        )
                    }
                    .scrollPosition($scrollPosition)
                    .overlay {
                        if let toolState { EditToolCursorHost(state: toolState) }
                    }
                    // 사이드바 아래로 깔리는 등 스크롤 뷰에 안쪽 여백이 있으면 맨 왼쪽의 contentOffset이
                    // 0이 아니라 -여백이다. 여백을 더해 맨 왼쪽이 0인 값으로 둔다.
                    .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x + $0.contentInsets.leading }) { _, x in
                        scrollOffsetX = x
                    }
                    .onChange(of: focusedDistanceKm) { _, km in
                        guard let km, totalKm > 0 else { return }
                        let bucket = scrollAnchorBucket(forKm: km)
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(bucket, anchor: .center)
                        }
                    }
                    .onChange(of: rangeSelection?.wrappedValue) { old, new in
                        zoomToRangeSelectionIfNeeded(old: old, new: new)
                    }
                    .onChange(of: zoomResetToken) {
                        pendingRangeScroll = nil
                        resetScale()
                        scrollPosition.scrollTo(edge: .leading)
                    }
                }
                .gesture(
                    // 핀치를 시작한 지점이 화면에서 제자리에 머물도록 확대·축소한다.
                    MagnifyGesture()
                        .onChanged { v in handleMagnify(value: v) }
                        .onEnded { v in
                            handleMagnify(value: v)
                            magnifyStart = nil
                        }
                )

            }
            .onAppear {
                viewWidth = geo.size.width
                resetScale()
            }
            .onChange(of: geo.size.width) { _, w in
                viewWidth = w
                scale = clamped(scale)
                recalcRowCount()
            }
        }
        .frame(height: fillsAvailableHeight ? nil : totalHeight)
        .onChange(of: scale)              { _, _ in recalcRowCount() }
        .onChange(of: markers)            { _, _ in recalcRowCount() }
        .onChange(of: trackPoints.count)  { _, _ in resetScale() }
    }

    // MARK: - 상단 툴바

    /// 고도표 바로 위의 얇은 컨트롤 영역(구간 선택 해제/큐시트 표시/축소/확대/커스텀).
    private var chartToolbar: some View {
        HStack(spacing: 4) {
            // 드래그 중에는 숨겨, 클릭에 가까운 짧은 드래그에서 버튼이 깜빡이지 않게 한다.
            if let onClearRangeSelection, rangeSelection?.wrappedValue?.isDragging == false {
                Button(action: onClearRangeSelection) {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle")
                        Text("구간 선택 해제").font(.caption)
                    }
                }
                .help("구간 선택 해제")
            }
            Spacer(minLength: 0)
            if showsCuesheetToggle {
                CuesheetVisibilityButton(target: .elevation)
                Divider().frame(height: 14)
            }
            Button { scaleBy(1 / scaleStep) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .disabled(scale <= minScale)
            Button { scaleBy(scaleStep) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .disabled(scale >= maxScale)

            Divider().frame(height: 14)

            Button {
                showCustomPopover.toggle()
            } label: {
                Text("커스텀").font(.caption)
            }
            .popover(isPresented: $showCustomPopover, arrowEdge: .bottom) {
                let eleSpanM: Double = {
                    let eles = trackPoints.compactMap(\.ele)
                    guard let mn = eles.min(), let mx = eles.max() else { return 100 }
                    return max(mx - mn, 1)
                }()
                CustomScalePopover(
                    pxPerKm: naturalWidth > 0 ? Double(naturalWidth * scale / CGFloat(totalKm)) : 40,
                    pxPerM: Double(bodyHeight) / eleSpanM,
                    showsVerticalScale: !fillsAvailableHeight,
                    eleSpanM: eleSpanM,
                    totalKm: totalKm,
                    onApply: { pxPerKm, pxPerM in
                        if totalKm > 0, naturalWidth > 0 {
                            let newScale = CGFloat(pxPerKm) * CGFloat(totalKm) / naturalWidth
                            scale = max(minScale, newScale)
                        }
                        chartBodyHeight = max(40, CGFloat(pxPerM * eleSpanM))
                        recalcRowCount()
                    }
                )
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 8)
        .frame(height: toolbarHeight)
        .background(.bar)
    }

    // MARK: - 가로 스크롤 anchor

    /// Canvas 위에 보이지 않는 anchor 뷰를 균일하게 배치한다.
    /// `focusedDistanceKm` 변경 시 ScrollViewReader가 가장 가까운 anchor로 스크롤한다.
    @ViewBuilder
    private func scrollAnchors(contentWidth: CGFloat) -> some View {
        let count = scrollAnchorCount
        let step = contentWidth / CGFloat(max(count - 1, 1))
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                Color.clear
                    .frame(width: i == count - 1 ? 1 : step, height: 1)
                    .id(i)
            }
        }
        .frame(width: contentWidth, height: 1, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private var scrollAnchorCount: Int { 200 }

    private func scrollAnchorBucket(forKm km: Double) -> Int {
        guard totalKm > 0 else { return 0 }
        let ratio = min(max(km / totalKm, 0), 1)
        let bucket = Int((ratio * Double(scrollAnchorCount - 1)).rounded())
        return min(max(bucket, 0), scrollAnchorCount - 1)
    }

    /// 구간 선택이 새로 확정되면 구간이 뷰 폭의 100%가 되도록 확대한 뒤 구간으로 스크롤한다.
    /// 최대 확대 배율(`maxScale`)을 넘는 짧은 구간은 최대 배율로 가운데 정렬한다.
    private func zoomToRangeSelectionIfNeeded(old: ChartRangeSelection?, new: ChartRangeSelection?) {
        guard zoomsToRangeSelection,
              let new, !new.isDragging, new.lengthKm > 0,
              totalKm > 0, viewWidth > 0 else { return }
        if let old, !old.isDragging,
           old.lowerKm == new.lowerKm, old.upperKm == new.upperKm { return }
        zoomToKmRange(new)
    }

    /// 거리 구간이 차트 폭을 꽉 채우도록 확대한 뒤 그 구간으로 스크롤한다.
    private func zoomToKmRange(_ new: ChartRangeSelection) {
        guard new.lengthKm > 0, totalKm > 0, viewWidth > 0 else { return }
        let fitScale = viewWidth / (CGFloat(new.lengthKm) * minPixelsPerKm)
        let newScale = clamped(fitScale)
        let newContentWidth = max(viewWidth, naturalWidth * newScale)
        pendingRangeScroll = new
        scale = newScale
        // 콘텐츠 폭이 그대로면 geometry 변경 콜백이 오지 않으므로 바로 스크롤한다.
        // 폭이 바뀌면 실제 레이아웃이 끝난 뒤(onGeometryChange) 스크롤해야 위치가 맞는다.
        if abs(newContentWidth - laidOutContentWidth) < 0.5 {
            applyPendingRangeScroll()
        }
    }

    private func applyPendingRangeScroll() {
        guard let range = pendingRangeScroll, totalKm > 0, laidOutContentWidth > 0 else { return }
        pendingRangeScroll = nil
        let width = laidOutContentWidth
        let centerX = CGFloat((range.lowerKm + range.upperKm) / 2 / totalKm) * width
        let maxOffset = max(0, width - viewWidth)
        let x = min(max(centerX - viewWidth / 2, 0), maxOffset)
        scrollChart(toX: x)
    }

    // MARK: - 레이블 배치 계산

    struct Placement {
        let mx: CGFloat
        let my: CGFloat   // 차트 내부 기준 y (stripH 더해야 canvas y)
        let row: Int
        let label: String
        let color: Color
        /// 캔버스 안으로 끌어온 레이블 pill 의 x 범위.
        let pillMinX: CGFloat
        let pillWidth: CGFloat
    }

    private func computePlacements(contentWidth: CGFloat) -> [Placement] {
        guard !markers.isEmpty, totalKm > 0 else { return [] }
        guard let (minEle, maxEle) = eleRange, maxEle > minEle else { return [] }
        let eleSpan = maxEle - minEle

        func xPos(_ km: Double) -> CGFloat {
            CGFloat(km / totalKm) * contentWidth
        }
        func yBody(_ ele: Double) -> CGFloat {
            let vPad: CGFloat = 6
            let ratio = CGFloat((ele - minEle) / eleSpan)
            return (bodyHeight - vPad) - ratio * (bodyHeight - vPad * 2)
        }

        var raw: [(mx: CGFloat, my: CGFloat, label: String, color: Color)] = []
        for marker in markers {
            guard let idx = nearestIndex(to: marker.cumKm),
                  let ele = trackPoints[idx].ele else { continue }
            raw.append((
                mx: xPos(trackPoints[idx].cumKm),
                my: yBody(ele),
                label: marker.label,
                color: marker.color
            ))
        }
        raw.sort { $0.mx < $1.mx }

        // 각 행의 현재 오른쪽 끝 (label right edge)
        var rowRightEdge: [CGFloat] = []
        let gap: CGFloat = 6

        var result: [Placement] = []
        for r in raw {
            let pillW = Self.textWidth(r.label, font: Self.markerLabelFont) + 6
            let left   = clampedLabelOriginX(centerX: r.mx, width: pillW, canvasWidth: contentWidth)
            let right  = left + pillW

            // 겹치지 않는 가장 낮은 행 찾기
            var assignedRow = 0
            for row in 0... {
                if row >= rowRightEdge.count || rowRightEdge[row] + gap <= left {
                    assignedRow = row
                    break
                }
            }
            while rowRightEdge.count <= assignedRow { rowRightEdge.append(-999) }
            rowRightEdge[assignedRow] = right
            result.append(Placement(mx: r.mx, my: r.my,
                                    row: assignedRow,
                                    label: r.label, color: r.color,
                                    pillMinX: left, pillWidth: pillW))
        }
        return result
    }

    // MARK: - Canvas 그리기

    private func drawChart(ctx: GraphicsContext, size: CGSize,
                           stripH: CGFloat, placements: [Placement],
                           hiddenMarkerCount: Int,
                           hoverInfo: RouteHoverInfo?,
                           focusedDistanceKm: Double?,
                           pinnedDistanceKm: Double?,
                           rangeSelection: ChartRangeSelection?,
                           highlightedRangeKm: ClosedRange<Double>?) {
        guard let (minEle, maxEle) = eleRange, maxEle > minEle else { return }
        let eleSpan  = maxEle - minEle
        let bodyTop  = stripH
        let bodyBot  = size.height - axisLabelHeight
        let bodyH    = bodyBot - bodyTop
        let vPad: CGFloat = 6

        func xPos(_ km: Double) -> CGFloat {
            guard totalKm > 0 else { return 0 }
            return CGFloat(km / totalKm) * size.width
        }
        func yPos(_ ele: Double) -> CGFloat {
            let ratio = CGFloat((ele - minEle) / eleSpan)
            return bodyBot - vPad - ratio * (bodyH - vPad * 2)
        }

        // ── 고도 채우기 ────────────────────────────────────────
        // 정규화된 좌표(0~1)를 캐시하고 매 프레임 size 로만 곱한다.
        // hover 등으로 chart 가 60fps 재렌더될 때 5k+ 포인트를 매번 compactMap 하는
        // 비용을 없앤다.
        let normalized = normalizedElevationPoints(minEle: minEle, eleSpan: eleSpan)
        guard normalized.count >= 2 else { return }
        let vScale = bodyH - vPad * 2
        func denormalize(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * size.width, y: bodyBot - vPad - p.y * vScale)
        }
        let groupEnds = elevationCache.breakBeforeIndices.sorted() + [normalized.count]

        // 비포장 구간은 같은 두께의 점선, 나머지는 실선으로 긋는다.
        func surfaceClip(_ ranges: [ClosedRange<Double>]) -> Path? {
            var path = Path()
            for range in ranges where range.upperBound > range.lowerBound {
                let x1 = xPos(range.lowerBound)
                let x2 = xPos(range.upperBound)
                path.addRect(CGRect(x: x1, y: 0, width: max(x2 - x1, 0.5), height: size.height))
            }
            return path.isEmpty ? nil : path
        }
        let unpavedClip = surfaceClip(unpavedRangesKm)
        // 노면을 알 수 없는 구간에는 선을 긋지 않는다. 경사도 면은 그대로 칠한다.
        let unknownClip = surfaceClip(unknownSurfaceRangesKm)

        // 비포장 구간이 있으면 포장 구간도 같은 두께와 진하기로 그어 실선과 점선의 차이만 보이게 한다(모바일과 같다).
        let showsSurface = unpavedClip != nil
        let lineWidth: CGFloat = showsSurface ? 2 : 1.5
        let lineColor = Color.primary.opacity(showsSurface ? 0.9 : 0.55)

        func strokeElevationLine(_ line: Path, in context: GraphicsContext, color: Color) {
            var context = context
            if let unknownClip {
                var known = Path(CGRect(origin: .zero, size: size))
                known.addPath(unknownClip)
                context.clip(to: known, style: FillStyle(eoFill: true))
            }
            guard let unpavedClip else {
                context.stroke(line, with: .color(color),
                               style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
                return
            }
            var paved = context
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addPath(unpavedClip)
            paved.clip(to: outside, style: FillStyle(eoFill: true))
            paved.stroke(line, with: .color(color),
                         style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
            var unpaved = context
            unpaved.clip(to: unpavedClip)
            unpaved.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round, dash: [4, 3]))
        }

        // ── 경사도 면과 고도 선 (모바일 고도 그래프와 같은 규칙) ──
        // 화면에서 `minimumGradeSegmentWidth`보다 가까운 포인트는 건너뛰고,
        // 여러 포인트를 한 구간으로 합칠 때는 그 구간의 평균 경사로 칠한다.
        let gradeSamples = elevationCache.gradeSamples
        func segmentGrade(from start: Int, to end: Int) -> Double {
            guard gradeSamples.count == normalized.count else { return 0 }
            let a = gradeSamples[start]
            let b = gradeSamples[end]
            let meters = (b.km - a.km) * 1000
            guard meters > RouteGradeColoring.gradeHalfWindowKm * 2000 else { return b.grade }
            return (b.ele - a.ele) / meters * 100
        }

        var gradePaths: [GradeBand: Path] = [:]
        var profileLine = Path()
        var groupStart = 0
        for groupEnd in groupEnds where groupEnd > groupStart {
            var previousIndex = groupStart
            var previous = denormalize(normalized[groupStart])
            profileLine.move(to: previous)
            if groupEnd - groupStart >= 2 {
                for index in (groupStart + 1) ..< groupEnd {
                    let point = denormalize(normalized[index])
                    guard point.x - previous.x >= Self.minimumGradeSegmentWidth || index == groupEnd - 1 else { continue }
                    let band = GradeBand(grade: segmentGrade(from: previousIndex, to: index))
                    var quad = Path()
                    quad.move(to: CGPoint(x: previous.x, y: bodyBot))
                    quad.addLine(to: previous)
                    quad.addLine(to: point)
                    quad.addLine(to: CGPoint(x: point.x, y: bodyBot))
                    quad.closeSubpath()
                    gradePaths[band, default: Path()].addPath(quad)
                    profileLine.addLine(to: point)
                    previous = point
                    previousIndex = index
                }
            }
            groupStart = groupEnd
        }

        for (band, path) in gradePaths {
            ctx.fill(path, with: .color(Color(nsColor: band.color).opacity(0.85)))
        }
        strokeElevationLine(profileLine, in: ctx, color: lineColor)

        for breakIndex in elevationCache.breakBeforeIndices where breakIndex < normalized.count {
            let x = denormalize(normalized[breakIndex]).x
            var divider = Path()
            divider.move(to: CGPoint(x: x, y: bodyTop))
            divider.addLine(to: CGPoint(x: x, y: bodyBot))
            ctx.stroke(divider, with: .color(.secondary.opacity(0.45)),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }

        // ── 거리 눈금 ─────────────────────────────────────────
        // 픽셀/km → 눈금 간격 선택 (눈금 간격이 최소 50px 이상이 되도록)
        let pxPerKm = totalKm > 0 ? size.width / CGFloat(totalKm) : size.width
        let minTickPx: CGFloat = 50
        let candidates: [Double] = [0.5, 1, 2, 5, 10, 20, 25, 50, 100, 200]
        let tickInterval = candidates.first { $0 * Double(pxPerKm) >= Double(minTickPx) } ?? candidates.last!

        let tickAttrs = AttributeContainer([
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ])
        let firstTick = ceil(0 / tickInterval) * tickInterval
        var km = firstTick
        while km <= totalKm + tickInterval * 0.01 {
            let tx = xPos(km)
            // 눈금선 (그래프 바닥 아래로 짧게)
            var tick = Path()
            tick.move(to: CGPoint(x: tx, y: bodyBot))
            tick.addLine(to: CGPoint(x: tx, y: bodyBot + 4))
            ctx.stroke(tick, with: .color(.secondary.opacity(0.4)),
                       style: StrokeStyle(lineWidth: 0.5))
            // 눈금 레이블
            let label = formatDistanceTick(km)
            ctx.draw(Text(AttributedString(label, attributes: tickAttrs)),
                     at: CGPoint(x: tx + 2, y: bodyBot + 2), anchor: .topLeading)
            km += tickInterval
        }

        // ── 바닥의 섹션 띠 (모바일과 같다) ────────────────────────
        // 섹션이 둘 이상일 때만, 섹션마다 그 색으로 칠하고 띠 사이를 띄워 섹션이 어디서 나뉘는지 보여 준다.
        let sectionRuns = sectionBands
            .filter { $0.rangeKm.upperBound > $0.rangeKm.lowerBound }
            .sorted { $0.rangeKm.lowerBound < $1.rangeKm.lowerBound }
        if sectionRuns.count > 1, let firstRun = sectionRuns.first, let lastRun = sectionRuns.last {
            let height = Self.sectionBandHeight
            let gap: CGFloat = 1
            let top = bodyBot - height
            // 띠가 같은 계열의 경사도 면에 묻히지 않게 밝은 바탕을 먼저 깐다.
            let backingMinX = xPos(firstRun.rangeKm.lowerBound)
            let backing = CGRect(
                x: backingMinX,
                y: top - gap,
                width: xPos(lastRun.rangeKm.upperBound) - backingMinX,
                height: height + gap
            )
            ctx.fill(Path(backing), with: .color(.white.opacity(0.9)))
            for (offset, run) in sectionRuns.enumerated() {
                let minX = xPos(run.rangeKm.lowerBound) + (offset == 0 ? 0 : gap / 2)
                let maxX = xPos(run.rangeKm.upperBound) - (offset == sectionRuns.count - 1 ? 0 : gap / 2)
                guard maxX > minX else { continue }
                ctx.fill(Path(CGRect(x: minX, y: top, width: maxX - minX, height: height)),
                         with: .color(run.color))
            }
        }

        // ── 고도 min/max 레이블 ────────────────────────────────
        let eleAttrs = AttributeContainer([
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
        ctx.draw(Text(AttributedString("\(Int(maxEle))m", attributes: eleAttrs)),
                 at: CGPoint(x: 4, y: bodyTop + vPad), anchor: .topLeading)
        ctx.draw(Text(AttributedString("\(Int(minEle))m", attributes: eleAttrs)),
                 at: CGPoint(x: 4, y: bodyBot - vPad), anchor: .bottomLeading)

        // stripH 구분선
        if stripH > 0 {
            var div = Path()
            div.move(to: CGPoint(x: 0, y: bodyTop - 0.5))
            div.addLine(to: CGPoint(x: size.width, y: bodyTop - 0.5))
            ctx.stroke(div, with: .color(.secondary.opacity(0.2)),
                       style: StrokeStyle(lineWidth: 0.5))
        }

        // ── 외부에서 지정한 강조 구간 (구간 목록 선택) ──────────
        if let highlightedRangeKm, highlightedRangeKm.upperBound > highlightedRangeKm.lowerBound {
            let x1 = min(max(xPos(highlightedRangeKm.lowerBound), 0), size.width)
            let x2 = min(max(xPos(highlightedRangeKm.upperBound), 0), size.width)
            let bandColor = Color.cyan
            let bandRect = CGRect(x: min(x1, x2), y: bodyTop,
                                  width: abs(x2 - x1), height: bodyBot - bodyTop)
            ctx.fill(Path(bandRect), with: .color(bandColor.opacity(0.18)))
            for x in [x1, x2] {
                var line = Path()
                line.move(to: CGPoint(x: x, y: bodyTop))
                line.addLine(to: CGPoint(x: x, y: bodyBot))
                ctx.stroke(line, with: .color(bandColor.opacity(0.85)),
                           style: StrokeStyle(lineWidth: 1.2))
            }
        }

        // ── 마커 ──────────────────────────────────────────────
        for p in placements {
            let canvasMY = bodyTop + p.my  // canvas 좌표계

            // 수직 구분선 (차트 영역 전체)
            var vLine = Path()
            vLine.move(to: CGPoint(x: p.mx, y: bodyTop))
            vLine.addLine(to: CGPoint(x: p.mx, y: bodyBot))
            ctx.stroke(vLine, with: .color(p.color.opacity(0.35)),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 2]))

            if p.row < maxMarkerRows {
                // 레이블 y (행 기준)
                let labelY = rowPad + CGFloat(p.row) * rowHeight

                // 레이블 → 차트 연결 수직선 (레이블 아래 ~ 차트 상단)
                var stem = Path()
                stem.move(to: CGPoint(x: p.mx, y: labelY + rowHeight - 1))
                stem.addLine(to: CGPoint(x: p.mx, y: bodyTop))
                ctx.stroke(stem, with: .color(p.color.opacity(0.4)),
                           style: StrokeStyle(lineWidth: 0.8))

                // 레이블 배경 pill
                let pillRect = CGRect(x: p.pillMinX,
                                      y: labelY + 1,
                                      width: p.pillWidth,
                                      height: rowHeight - 3)
                ctx.fill(Path(roundedRect: pillRect, cornerRadius: 3),
                         with: .color(p.color.opacity(0.15)))

                // 레이블 텍스트
                let textAttrs = AttributeContainer([
                    .font: Self.markerLabelFont,
                    .foregroundColor: NSColor(p.color)
                ])
                ctx.draw(Text(AttributedString(p.label, attributes: textAttrs)),
                         at: CGPoint(x: pillRect.midX, y: labelY + rowHeight / 2), anchor: .center)
            }

            // 마커 점 (고도 위치)
            let r: CGFloat = 3.5
            ctx.fill(Path(ellipseIn: CGRect(x: p.mx - r, y: canvasMY - r,
                                            width: r * 2, height: r * 2)),
                     with: .color(p.color))
        }

        if hiddenMarkerCount > 0, stripH > 0 {
            let label = "+\(hiddenMarkerCount)"
            let attrs = AttributeContainer([
                .font: Self.countLabelFont,
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let labelW = Self.textWidth(label, font: Self.countLabelFont) + 10
            let rect = CGRect(x: size.width - labelW - 6,
                              y: rowPad,
                              width: labelW,
                              height: rowHeight - 3)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 3),
                     with: .color(.secondary.opacity(0.12)))
            ctx.draw(Text(AttributedString(label, attributes: attrs)),
                     at: CGPoint(x: rect.midX, y: rect.midY),
                     anchor: .center)
        }

        // ── 드래그 선택 구간 (큐시트 마커보다 아래) ────────────
        if let rangeSelection, rangeSelection.lengthKm > 0 {
            let lo = rangeSelection.lowerKm
            let hi = rangeSelection.upperKm
            let x1 = min(max(xPos(lo), 0), size.width)
            let x2 = min(max(xPos(hi), 0), size.width)
            let bandColor = Color.indigo

            // 음영 밴드
            let bandRect = CGRect(x: min(x1, x2), y: bodyTop,
                                  width: abs(x2 - x1), height: bodyBot - bodyTop)
            ctx.fill(Path(bandRect),
                     with: .color(bandColor.opacity(rangeSelection.isDragging ? 0.18 : 0.13)))

            // 양 끝 수직선
            for x in [x1, x2] {
                var line = Path()
                line.move(to: CGPoint(x: x, y: bodyTop))
                line.addLine(to: CGPoint(x: x, y: bodyBot))
                ctx.stroke(line,
                           with: .color(bandColor.opacity(0.85)),
                           style: StrokeStyle(lineWidth: 1.5))
            }

            // 양 끝 점 + 레이블 (거리 / 고도)
            let labelAttrs = AttributeContainer([
                .font: Self.rangeLabelFont,
                .foregroundColor: NSColor.white
            ])

            func endpointLabel(km: Double) -> String {
                let info = routeHoverInfo(trackPoints: trackPoints, nearestToDistanceKm: km)
                let dist = formatRouteDistance(km)
                let ele = formatRouteElevation(info?.elevationMeters)
                return "\(dist) · \(ele)"
            }

            for (km, x, isStart) in [(lo, x1, true), (hi, x2, false)] {
                let info = routeHoverInfo(trackPoints: trackPoints, nearestToDistanceKm: km)
                let py = info?.elevationMeters.map { yPos($0) } ?? (bodyTop + (bodyBot - bodyTop) / 2)
                let dotR: CGFloat = 4.5
                ctx.fill(Path(ellipseIn: CGRect(
                    x: x - dotR, y: py - dotR,
                    width: dotR * 2, height: dotR * 2
                )), with: .color(bandColor))
                ctx.stroke(Path(ellipseIn: CGRect(
                    x: x - dotR, y: py - dotR,
                    width: dotR * 2, height: dotR * 2
                )), with: .color(.white), style: StrokeStyle(lineWidth: 1.5))

                // 레이블 pill — 차트 상단(stripH 바로 아래)에 부착
                let labelText = endpointLabel(km: km)
                let labelW = max(56, Self.textWidth(labelText, font: Self.rangeLabelFont) + 10)
                let labelH: CGFloat = 16
                var labelX = isStart ? x - labelW - 4 : x + 4
                if labelX < 2 { labelX = x + 4 }
                if labelX + labelW > size.width - 2 { labelX = x - labelW - 4 }
                labelX = min(max(labelX, 2), size.width - labelW - 2)
                let labelY = bodyTop + 4
                let labelRect = CGRect(x: labelX, y: labelY, width: labelW, height: labelH)
                ctx.fill(Path(roundedRect: labelRect, cornerRadius: 3),
                         with: .color(bandColor.opacity(0.92)))
                ctx.draw(Text(AttributedString(labelText, attributes: labelAttrs)),
                         at: CGPoint(x: labelRect.midX, y: labelRect.midY),
                         anchor: .center)
            }

            // 중앙에 길이 레이블
            let midX = (x1 + x2) / 2
            let lengthText = "Δ \(formatRouteDistance(rangeSelection.lengthKm))"
            let lengthW = max(60, Self.textWidth(lengthText, font: Self.rangeLabelFont) + 12)
            let lengthH: CGFloat = 16
            let lengthRect = CGRect(
                x: clampedLabelOriginX(centerX: midX, width: lengthW, canvasWidth: size.width),
                y: bodyBot - lengthH - 4,
                width: lengthW, height: lengthH
            )
            ctx.fill(Path(roundedRect: lengthRect, cornerRadius: 3),
                     with: .color(bandColor.opacity(0.92)))
            ctx.draw(Text(AttributedString(lengthText, attributes: labelAttrs)),
                     at: CGPoint(x: lengthRect.midX, y: lengthRect.midY),
                     anchor: .center)
        }

        // ── 클릭으로 지정한 임시 pin 마커 ─────────────────────
        if let pinnedDistanceKm,
           let pinnedInfo = routeHoverInfo(trackPoints: trackPoints,
                                           nearestToDistanceKm: pinnedDistanceKm),
           let pinnedEle = pinnedInfo.elevationMeters {
            let px = min(max(xPos(pinnedInfo.distanceKm), 0), size.width)
            let py = min(max(yPos(pinnedEle), bodyTop), bodyBot)
            let pinColor = Color.yellow

            var pLine = Path()
            pLine.move(to: CGPoint(x: px, y: bodyTop))
            pLine.addLine(to: CGPoint(x: px, y: bodyBot))
            ctx.stroke(pLine, with: .color(pinColor.opacity(0.9)),
                       style: StrokeStyle(lineWidth: 1.5))

            let outerR: CGFloat = 8
            ctx.fill(Path(ellipseIn: CGRect(
                x: px - outerR, y: py - outerR,
                width: outerR * 2, height: outerR * 2
            )), with: .color(pinColor.opacity(0.28)))
            let innerR: CGFloat = 4.5
            ctx.fill(Path(ellipseIn: CGRect(
                x: px - innerR, y: py - innerR,
                width: innerR * 2, height: innerR * 2
            )), with: .color(pinColor))
            ctx.stroke(Path(ellipseIn: CGRect(
                x: px - innerR, y: py - innerR,
                width: innerR * 2, height: innerR * 2
            )), with: .color(.black.opacity(0.6)), style: StrokeStyle(lineWidth: 1.2))
        }

        // ── 큐시트 선택 마커 (호버보다 먼저 그려서, 호버가 위에 오도록) ─
        if let focusedDistanceKm,
           let focusedInfo = routeHoverInfo(trackPoints: trackPoints,
                                            nearestToDistanceKm: focusedDistanceKm),
           let focusedEle = focusedInfo.elevationMeters {
            let fx = min(max(xPos(focusedInfo.distanceKm), 0), size.width)
            let fy = min(max(yPos(focusedEle), bodyTop), bodyBot)
            let focusColor = Color.pink

            var fLine = Path()
            fLine.move(to: CGPoint(x: fx, y: bodyTop))
            fLine.addLine(to: CGPoint(x: fx, y: bodyBot))
            ctx.stroke(fLine, with: .color(focusColor.opacity(0.85)),
                       style: StrokeStyle(lineWidth: 1.5))

            let outerR: CGFloat = 7
            ctx.fill(Path(ellipseIn: CGRect(
                x: fx - outerR, y: fy - outerR,
                width: outerR * 2, height: outerR * 2
            )), with: .color(focusColor.opacity(0.25)))
            let innerR: CGFloat = 4
            ctx.fill(Path(ellipseIn: CGRect(
                x: fx - innerR, y: fy - innerR,
                width: innerR * 2, height: innerR * 2
            )), with: .color(focusColor))
            ctx.stroke(Path(ellipseIn: CGRect(
                x: fx - innerR, y: fy - innerR,
                width: innerR * 2, height: innerR * 2
            )), with: .color(.white), style: StrokeStyle(lineWidth: 1.2))
        }

        if let hoverInfo,
           let elevation = hoverInfo.elevationMeters {
            let hoverX = min(max(xPos(hoverInfo.distanceKm), 0), size.width)
            let hoverY = min(max(yPos(elevation), bodyTop), bodyBot)
            let guideColor = Color.cyan.opacity(0.72)

            var vLine = Path()
            vLine.move(to: CGPoint(x: hoverX, y: bodyTop))
            vLine.addLine(to: CGPoint(x: hoverX, y: bodyBot))
            ctx.stroke(vLine, with: .color(guideColor),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))

            var hLine = Path()
            hLine.move(to: CGPoint(x: 0, y: hoverY))
            hLine.addLine(to: CGPoint(x: size.width, y: hoverY))
            ctx.stroke(hLine, with: .color(guideColor),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3]))

            let dotR: CGFloat = 4
            ctx.fill(Path(ellipseIn: CGRect(
                x: hoverX - dotR,
                y: hoverY - dotR,
                width: dotR * 2,
                height: dotR * 2
            )), with: .color(.cyan))

            let bubbleW: CGFloat = 104
            let bubbleH: CGFloat = 58
            var bubbleX = hoverX + 10
            if bubbleX + bubbleW > size.width - 6 {
                bubbleX = hoverX - bubbleW - 10
            }
            var bubbleY = hoverY - bubbleH - 10
            if bubbleY < bodyTop + 6 {
                bubbleY = hoverY + 10
            }
            if bubbleY + bubbleH > bodyBot - 6 {
                bubbleY = bodyBot - bubbleH - 6
            }
            bubbleX = min(max(bubbleX, 6), size.width - bubbleW - 6)
            bubbleY = min(max(bubbleY, bodyTop + 6), bodyBot - bubbleH - 6)

            let bubbleRect = CGRect(x: bubbleX, y: bubbleY, width: bubbleW, height: bubbleH)
            ctx.fill(Path(roundedRect: bubbleRect, cornerRadius: 4),
                     with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.96)))
            ctx.stroke(Path(roundedRect: bubbleRect, cornerRadius: 4),
                       with: .color(.secondary.opacity(0.35)),
                       style: StrokeStyle(lineWidth: 0.8))

            let attrs = AttributeContainer([
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.labelColor
            ])
            let distanceText = formatRouteDistance(hoverInfo.distanceKm)
            let elevationText = formatRouteElevation(hoverInfo.elevationMeters)
            let gradeText = formatRouteGrade(hoverInfo.gradePercent)
            ctx.draw(Text(AttributedString(distanceText, attributes: attrs)),
                     at: CGPoint(x: bubbleRect.midX, y: bubbleRect.minY + 13),
                     anchor: .center)
            ctx.draw(Text(AttributedString(elevationText, attributes: attrs)),
                     at: CGPoint(x: bubbleRect.midX, y: bubbleRect.minY + 29),
                     anchor: .center)
            ctx.draw(Text(AttributedString(gradeText, attributes: attrs)),
                     at: CGPoint(x: bubbleRect.midX, y: bubbleRect.minY + 45),
                     anchor: .center)
        }
    }

    // MARK: - 헬퍼

    private var totalKm: Double { trackPoints.last?.cumKm ?? 1 }

    private var eleRange: (Double, Double)? {
        let eles = trackPoints.compactMap(\.ele)
        guard let mn = eles.min(), let mx = eles.max() else { return nil }
        let pad = max((mx - mn) * 0.08, 8)
        return (mn - pad, mx + pad)
    }

    private func nearestIndex(to km: Double) -> Int? {
        guard !trackPoints.isEmpty else { return nil }
        // trackPoints 는 cumKm 오름차순이므로 이진 탐색으로 최근접 두 점을
        // 찾고 그 중 가까운 쪽을 반환한다.
        var lo = 0
        var hi = trackPoints.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if trackPoints[mid].cumKm <= km {
                lo = mid
            } else {
                hi = mid
            }
        }
        let dLo = abs(trackPoints[lo].cumKm - km)
        let dHi = abs(trackPoints[hi].cumKm - km)
        return dLo <= dHi ? lo : hi
    }

    // MARK: - 드래그 구간 선택

    private func kmAtX(_ x: CGFloat, contentWidth: CGFloat) -> Double {
        guard contentWidth > 0, totalKm > 0 else { return 0 }
        let clampedX = min(max(x, 0), contentWidth)
        return Double(clampedX / contentWidth) * totalKm
    }

    /// 구간 드래그 선택을 받을지. 선택·경로 도구일 때만 받고, 그때도 화면을 옮기는 중이면 받지 않는다.
    private var acceptsRangeDrag: Bool {
        guard let toolState else { return true }
        guard !toolState.isPanActive, panStartOffsetX == nil else { return false }
        return toolState.tool == .selection || toolState.tool == .route
    }

    private func handleRangeDragChanged(value: DragGesture.Value, contentWidth: CGFloat) {
        guard acceptsRangeDrag, let binding = rangeSelection else { return }
        let startKm = kmAtX(value.startLocation.x, contentWidth: contentWidth)
        let endKm = kmAtX(value.location.x, contentWidth: contentWidth)
        binding.wrappedValue = ChartRangeSelection(
            startKm: startKm,
            endKm: endKm,
            isDragging: true
        )
        // 드래그 중 hover 마커도 함께 따라가도록
        hoverInfo = routeHoverInfo(trackPoints: trackPoints, nearestToDistanceKm: endKm)
    }

    private func handleRangeDragEnded(value: DragGesture.Value, contentWidth: CGFloat) {
        guard acceptsRangeDrag, let binding = rangeSelection else { return }
        let startKm = kmAtX(value.startLocation.x, contentWidth: contentWidth)
        let endKm = kmAtX(value.location.x, contentWidth: contentWidth)
        // 너무 짧은 드래그(거의 클릭)는 셀렉션 무시
        let lengthKm = abs(endKm - startKm)
        let minKm = max(totalKm * 0.001, 0.005)
        if lengthKm < minKm {
            binding.wrappedValue = nil
            return
        }
        binding.wrappedValue = ChartRangeSelection(
            startKm: startKm,
            endKm: endKm,
            isDragging: false
        )
    }

    private func handlePanChanged(value: DragGesture.Value) {
        guard let toolState else { return }
        if zoomScrubStart != nil || (panStartOffsetX == nil && toolState.tool == .zoom && !toolState.isPanActive) {
            handleZoomScrub(value: value, toolState: toolState)
            return
        }
        if panStartOffsetX == nil {
            guard toolState.isPanActive else { return }
            panStartOffsetX = scrollOffsetX
            toolState.isPanning = true
        }
        guard let start = panStartOffsetX else { return }
        let maxOffset = max(0, laidOutContentWidth - viewWidth)
        scrollChart(toX: min(max(start - value.translation.width, 0), maxOffset))
    }

    /// 줌 도구 드래그: 시작 지점을 고정한 채 오른쪽으로 끌수록 확대, 왼쪽으로 끌수록 축소한다.
    /// option을 누르고 있으면 방향이 반대다.
    private func handleZoomScrub(value: DragGesture.Value, toolState: CourseEditToolState) {
        if zoomScrubStart == nil {
            // 드래그로 인식될 때까지 포인터가 움직인 만큼을 되돌려 누른 지점을 기준으로 삼는다.
            zoomScrubStart = zoomGestureStart(pointerTravel: value.translation.width)
        }
        guard let start = zoomScrubStart else { return }
        var dx = value.translation.width
        if toolState.isOptionDown { dx = -dx }
        applyZoom(to: start.scale * pow(2, dx / zoomScrubPointsPerDoubling), anchoredAt: start)
    }

    /// 핀치: 포인터가 있는 지점을 고정한 채 확대·축소한다.
    private func handleMagnify(value: MagnifyGesture.Value) {
        if magnifyStart == nil {
            magnifyStart = zoomGestureStart(pointerTravel: 0)
        }
        guard let start = magnifyStart else { return }
        applyZoom(to: start.scale * value.magnification, anchoredAt: start)
    }

    /// 제스처를 시작할 때 포인터가 있던 지점을 기준 지점으로 삼는 확대 시작 상태.
    /// `pointerTravel`은 제스처가 시작된 뒤 포인터가 가로로 움직인 거리다.
    /// 스크롤 뷰에 아직 닿지 못하면 nil.
    private func zoomGestureStart(pointerTravel: CGFloat) -> ZoomGestureStart? {
        guard laidOutContentWidth > 0, viewWidth > 0,
              let pointerX = scrollBridge.pointerScreenX,
              let offsetX = scrollBridge.offsetX else { return nil }
        let screenX = min(max(pointerX - pointerTravel, 0), viewWidth)
        return ZoomGestureStart(
            scale: scale,
            anchorRatio: (offsetX + screenX) / laidOutContentWidth,
            screenX: screenX
        )
    }

    /// 기준 지점이 화면에서 같은 자리에 머물도록 배율을 바꾸고 스크롤 위치를 맞춘다.
    private func applyZoom(to targetScale: CGFloat, anchoredAt start: ZoomGestureStart) {
        let newScale = clamped(targetScale)
        let newContentWidth = max(viewWidth, naturalWidth * newScale)
        pendingScrollX = start.anchorRatio * newContentWidth - start.screenX
        scale = newScale
        if abs(newContentWidth - laidOutContentWidth) < 0.5 {
            applyPendingScrollX()
        }
    }

    private func handlePanEnded() {
        zoomScrubStart = nil
        guard panStartOffsetX != nil else { return }
        panStartOffsetX = nil
        toolState?.isPanning = false
    }

    /// 보이는 영역의 가운데와 클릭 지점의 가운데를 새 가운데로 삼아 한 단계 확대·축소한다.
    private func zoomStep(atX x: CGFloat, contentWidth: CGFloat, zoomIn: Bool) {
        guard viewWidth > 0, contentWidth > 0 else { return }
        let newScale = clamped(scale * (zoomIn ? scaleStep : 1 / scaleStep))
        guard abs(newScale - scale) > 0.000_1 else {
            NSSound.beep()
            return
        }
        let anchorX = (scrollOffsetX + viewWidth / 2 + x) / 2
        let ratio = anchorX / contentWidth
        let newContentWidth = max(viewWidth, naturalWidth * newScale)
        pendingScrollX = ratio * newContentWidth - viewWidth / 2
        scale = newScale
        if abs(newContentWidth - laidOutContentWidth) < 0.5 {
            applyPendingScrollX()
        }
    }

    private func applyPendingScrollX() {
        guard let x = pendingScrollX, laidOutContentWidth > 0 else { return }
        pendingScrollX = nil
        let maxOffset = max(0, laidOutContentWidth - viewWidth)
        scrollChart(toX: min(max(x, 0), maxOffset))
    }

    /// 가로 스크롤 위치를 옮긴다. `x`는 콘텐츠 맨 왼쪽이 보이는 영역 왼쪽 끝에 닿았을 때가 0이다.
    /// `ScrollPosition`은 스크롤 뷰의 안쪽 여백을 어떻게 셈하는지 확실치 않아 스크롤 뷰에 직접 쓴다.
    private func scrollChart(toX x: CGFloat) {
        if !scrollBridge.scroll(toX: x) {
            scrollPosition.scrollTo(x: x)
        }
    }

    private func handleTap(location: CGPoint, contentWidth: CGFloat) {
        if let toolState {
            // 스페이스를 누르고 있으면 화면 이동만 한다.
            guard toolState.acceptsToolClicks else { return }
            switch toolState.tool {
            case .blade:
                guard !trackPoints.isEmpty, totalKm > 0, contentWidth > 0 else { return }
                onSplitSectionAtHover?(kmAtX(location.x, contentWidth: contentWidth))
                return
            case .zoom:
                zoomStep(atX: location.x, contentWidth: contentWidth, zoomIn: !toolState.isOptionDown)
                return
            case .selection, .route, .pan:
                break
            }
        }
        // 누른 지점을 고정할지는 상위가 정한다(선택하지 않은 레이어를 누르면 레이어만 고른다).
        var pinsTappedPoint = true
        if let onTapDistance, !trackPoints.isEmpty, totalKm > 0, contentWidth > 0 {
            pinsTappedPoint = onTapDistance(kmAtX(location.x, contentWidth: contentWidth))
        }
        if pinsTappedPoint, pinnedDistanceKm != nil, !trackPoints.isEmpty, totalKm > 0, contentWidth > 0 {
            let km = kmAtX(location.x, contentWidth: contentWidth)
            pinnedDistanceKm?.wrappedValue = km
        }

        // 큐 포커스 등 상위 상태도 해제
        onBackgroundClick?()
    }

    private func updateHover(location: CGPoint, contentWidth: CGFloat) {
        guard !trackPoints.isEmpty, totalKm > 0, contentWidth > 0 else {
            hoverInfo = nil
            return
        }
        let x = min(max(location.x, 0), contentWidth)
        let km = Double(x / contentWidth) * totalKm
        hoverInfo = routeHoverInfo(trackPoints: trackPoints, nearestToDistanceKm: km)
    }

    private func clamped(_ s: CGFloat) -> CGFloat {
        min(maxScale, max(minScale, s))
    }

    private func applyZoom(delta: CGFloat) {
        scale = clamped(scale * (1 + delta * 0.06))
    }

    private func scaleBy(_ factor: CGFloat) {
        scale = clamped(scale * factor)
    }

    private func resetScale() {
        scale = minScale
        recalcRowCount()
    }

    private func recalcRowCount() {
        let w = max(viewWidth > 0 ? viewWidth : 1000, naturalWidth * scale)
        let p = computePlacements(contentWidth: w)
        actualRowCount = (p.map(\.row).max() ?? -1) + 1
    }

    // MARK: - 우클릭 메뉴

    private func showRightClickMenu(info: RouteHoverInfo) {
        guard let onAddCueAtHover else { return }
        let menu = NSMenu()
        var targets: [MenuActionTarget] = []

        func addItem(_ title: String, action: @escaping () -> Void) {
            let target = MenuActionTarget(action)
            let item = NSMenuItem(
                title: title,
                action: #selector(MenuActionTarget.fire),
                keyEquivalent: ""
            )
            item.target = target
            menu.addItem(item)
            targets.append(target)
        }

        if let onSplitSectionAtHover {
            addItem("여기서 섹션 분할") {
                onSplitSectionAtHover(info.distanceKm)
            }
        }
        addItem("큐시트 추가하기") {
            onAddCueAtHover(info.distanceKm)
        }
        menu.addItem(.separator())

        addItem("이 위치에서 카카오 검색") {
            onSearchAtHover?(info)
        }

        menu.addItem(.separator())

        addItem("카카오맵에서 보기") {
            NSWorkspace.shared.open(KakaoLocalSearch.webURL(lat: info.lat, lon: info.lon))
        }
        addItem("카카오맵 로드뷰에서 보기") {
            NSWorkspace.shared.open(KakaoLocalSearch.roadviewURL(lat: info.lat, lon: info.lon))
        }

        menu.addItem(.separator())

        addItem("구글 맵에서 보기") {
            NSWorkspace.shared.open(GoogleMapsLink.webURL(lat: info.lat, lon: info.lon))
        }
        addItem("구글 맵에서 로드뷰 보기") {
            NSWorkspace.shared.open(GoogleMapsLink.roadviewURL(lat: info.lat, lon: info.lon))
        }

        menu.addItem(.separator())

        addItem("네이버지도에서 보기") {
            NSWorkspace.shared.open(NaverMapLink.webURL(lat: info.lat, lon: info.lon))
        }
        #if DEBUG
        addItem("네이버지도에서 로드뷰 보기") {
            Task { await NaverMapLink.openRoadview(lat: info.lat, lon: info.lon) }
        }
        #endif

        // 각 메뉴 항목의 target은 popUpContextMenu 동안 retain되어야 한다.
        objc_setAssociatedObject(menu, &MenuActionTarget.assocKey, targets, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if let event = NSApp.currentEvent, let view = event.window?.contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
    }
}

private final class MenuActionTarget: NSObject {
    static var assocKey: UInt8 = 0
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

// MARK: - 우클릭 캡처

private struct RightClickCatcher: NSViewRepresentable {
    var onRightClick: () -> Void

    func makeNSView(context: Context) -> RightClickView {
        RightClickView(onRightClick: onRightClick)
    }
    func updateNSView(_ v: RightClickView, context: Context) { v.onRightClick = onRightClick }

    final class RightClickView: NSView {
        var onRightClick: () -> Void
        init(onRightClick: @escaping () -> Void) {
            self.onRightClick = onRightClick
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // 우클릭만 가로채고, 다른 마우스 이벤트는 아래로 통과시킨다.
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
                    return self
                default:
                    return nil
                }
            }
            return nil
        }

        override func rightMouseDown(with event: NSEvent) {
            onRightClick()
        }
    }
}

// MARK: - AppKit 스크롤 뷰 다리

/// 차트 콘텐츠 안에 놓인 AppKit 뷰(`WheelZoomView`)를 통해 가로 스크롤을 맡은 `NSScrollView`에 닿는다.
///
/// 차트가 사이드바 아래까지 깔리면 스크롤 뷰에 사이드바 폭만큼 왼쪽 안쪽 여백이 생긴다.
/// 이때 클립 뷰는 보이는 영역보다 왼쪽으로 그만큼 넓고 맨 왼쪽 스크롤 위치는 -여백이다.
/// 여기서는 여백을 빼서, 콘텐츠 맨 왼쪽이 보이는 영역 왼쪽 끝에 닿았을 때를 0으로 맞춘 값만 주고받는다.
private final class ChartScrollBridge {
    weak var contentView: NSView?

    private var scrollView: NSScrollView? { contentView?.enclosingScrollView }

    /// 현재 가로 스크롤 위치.
    var offsetX: CGFloat? {
        guard let scrollView else { return nil }
        return scrollView.contentView.bounds.origin.x + scrollView.contentInsets.left
    }

    /// 포인터의 화면(보이는 영역) 안 x 위치.
    var pointerScreenX: CGFloat? {
        guard let scrollView, let window = scrollView.window else { return nil }
        let clip = scrollView.contentView
        return clip.convert(window.mouseLocationOutsideOfEventStream, from: nil).x
            - clip.bounds.origin.x - scrollView.contentInsets.left
    }

    /// 가로 스크롤 위치를 바로 옮긴다. 스크롤 뷰에 닿지 못하면 false.
    func scroll(toX x: CGFloat) -> Bool {
        guard let scrollView else { return false }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: x - scrollView.contentInsets.left, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }
}

// MARK: - 마우스 휠 줌

/// 마우스 클릭 휠을 확대로 바꾸고, 스크롤 뷰 안에 놓인 AppKit 뷰로서 `ChartScrollBridge`의 발판이 된다.
private struct WheelZoomView: NSViewRepresentable {
    let bridge: ChartScrollBridge
    var onDelta: (CGFloat) -> Void

    func makeNSView(context: Context) -> WheelView {
        let view = WheelView(onDelta: onDelta)
        bridge.contentView = view
        return view
    }
    func updateNSView(_ v: WheelView, context: Context) {
        v.onDelta = onDelta
        bridge.contentView = v
    }

    class WheelView: NSView {
        var onDelta: (CGFloat) -> Void
        init(onDelta: @escaping (CGFloat) -> Void) {
            self.onDelta = onDelta
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func scrollWheel(with event: NSEvent) {
            if !event.hasPreciseScrollingDeltas {
                // 마우스 클릭 휠 → 줌
                onDelta(-event.scrollingDeltaY)
            } else {
                // 트랙패드 두 손가락 스크롤 → ScrollView 에 위임
                super.scrollWheel(with: event)
            }
        }
    }
}

// MARK: - CustomScalePopover

private struct CustomScalePopover: View {
    let pxPerKm: Double
    let pxPerM: Double
    /// false면 고도(pt/m) 칸을 숨긴다. 그래프 높이가 받은 높이에 맞춰질 때다.
    var showsVerticalScale: Bool = true
    let eleSpanM: Double
    let totalKm: Double
    let onApply: (Double, Double) -> Void

    @State private var pxPerKmText: String = ""
    @State private var pxPerMText: String = ""
    @Environment(\.dismiss) private var dismiss

    private var previewKmPt: String {
        let v = Double(pxPerKmText) ?? pxPerKm
        return String(format: "총 %.0fkm → %.0fpt", totalKm, v * totalKm)
    }
    private var previewMPt: String {
        let v = Double(pxPerMText) ?? pxPerM
        return String(format: "고도차 %.0fm → %.0fpt", eleSpanM, v * eleSpanM)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("커스텀 비율").font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("거리").foregroundStyle(.secondary).font(.caption)
                    HStack(spacing: 4) {
                        TextField("", text: $pxPerKmText)
                            .frame(width: 70)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                        Text("pt / km").font(.caption).foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text(previewKmPt).font(.caption).foregroundStyle(.tertiary)
                }
                if showsVerticalScale {
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text("고도").foregroundStyle(.secondary).font(.caption)
                        HStack(spacing: 4) {
                            TextField("", text: $pxPerMText)
                                .frame(width: 70)
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                            Text("pt / m").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Text(previewMPt).font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }

            HStack {
                Button("취소") { dismiss() }
                Spacer()
                Button("적용") {
                    let newPxKm = Double(pxPerKmText) ?? pxPerKm
                    let newPxM  = Double(pxPerMText)  ?? pxPerM
                    onApply(newPxKm, newPxM)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            pxPerKmText = String(format: "%.2f", pxPerKm)
            pxPerMText  = String(format: "%.3f", pxPerM)
        }
    }
}

// MARK: - ElevationMarker

/// 고도 그래프에서 한 섹션을 칠할 거리 구간(km)과 색.
struct ElevationSectionBand: Equatable {
    let rangeKm: ClosedRange<Double>
    let color: Color
}

struct ElevationMarker: Identifiable, Equatable {
    var id: String
    var cumKm: Double
    var label: String
    var color: Color
}
