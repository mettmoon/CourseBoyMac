import SwiftUI

/// 시스템 메뉴 ‘설정…’ (cmd+,) 화면. Strava 로그인/쿠키, 지도 표시, 지도 파일.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Strava", systemImage: "person.crop.circle") {
                StravaSettingsView()
                    .frame(width: 480, height: 360)
            }
            Tab("지도 표시", systemImage: "mappin.and.ellipse") {
                MapDisplaySettingsView()
                    .frame(width: 480, height: 400)
            }
            Tab("지도 파일", systemImage: "map") {
                MapFileSettingsView()
                    .frame(width: 520, height: 440)
            }
        }
    }
}

private struct MapDisplaySettingsView: View {
    @AppStorage(DistanceMarkerStyle.scaleStorageKey) private var markerScale = DistanceMarkerStyle.defaultScale
    @AppStorage(CuesheetDisplay.markerScaleStorageKey) private var cueMarkerScale = CuesheetDisplay.defaultMarkerScale

    var body: some View {
        Form {
            Section {
                Slider(value: $markerScale, in: DistanceMarkerStyle.scaleRange, step: 0.1) {
                    Text("크기")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller")
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger")
                }
                HStack {
                    Text("미리보기")
                    Spacer()
                    Image(nsImage: makeDistanceMarkerImage(text: formatDistanceTick(12.5), scale: markerScale))
                    Text("\(Int((markerScale * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                    Button("기본값") { markerScale = DistanceMarkerStyle.defaultScale }
                        .disabled(markerScale == DistanceMarkerStyle.defaultScale)
                }
                .frame(height: 40)
            } header: {
                Text("거리 마커")
            } footer: {
                Text("코스를 따라 놓이는 거리 표시의 크기입니다. 글자도 함께 커지고 작아집니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Slider(value: $cueMarkerScale, in: CuesheetDisplay.markerScaleRange, step: 0.1) {
                    Text("크기")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller")
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger")
                }
                HStack {
                    Text("현재 크기")
                    Spacer()
                    Text("\(Int((cueMarkerScale * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                    Button("기본값") { cueMarkerScale = CuesheetDisplay.defaultMarkerScale }
                        .disabled(cueMarkerScale == CuesheetDisplay.defaultMarkerScale)
                }
            } header: {
                Text("큐시트 마커")
            } footer: {
                Text("지도 위 큐 마커의 크기입니다. 마커 아래의 이름은 크기가 바뀌지 않습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct StravaSettingsView: View {
    @State private var cookie = AppSettings.cookie
    @State private var showingLogin = false
    @State private var segmentInterval = AppSettings.segmentRequestInterval

    var body: some View {
        Form {
            Section {
                HStack {
                    if cookie.isEmpty {
                        Label("로그인되지 않음", systemImage: "person.crop.circle.badge.xmark")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Strava 로그인…") { showingLogin = true }
                    } else {
                        Label("세션 저장됨", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("로그아웃") { cookie = "" }
                    }
                }
            } header: {
                Text("로그인")
            } footer: {
                Text("로그인하면 세션 쿠키가 자동으로 수집되어 Keychain 에 저장됩니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Stepper(value: $segmentInterval, in: 0...60, step: 1) {
                    HStack {
                        Text("세그먼트 요청 간격")
                        Spacer()
                        Text("\(Int(segmentInterval))초")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("크롤링")
            } footer: {
                Text("세그먼트 정보를 가져올 때 요청 사이의 대기 시간입니다. 값이 작으면 429(요청 과다) 오류가 발생할 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text("저장 위치")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Library/Caches/CourseBoy/segments")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button("Finder에서 보기") {
                    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                    let dir = base.appendingPathComponent("CourseBoy/segments", isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }
            } header: {
                Text("세그먼트 캐시")
            } footer: {
                Text("한 번 받은 세그먼트 JSON이 저장됩니다. 삭제하면 다음 임포트 시 다시 다운로드합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: cookie) { _, newValue in
            AppSettings.cookie = newValue
            // 로그아웃(쿠키 비움) 시 CSRF 토큰도 함께 폐기.
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AppSettings.csrfToken = ""
            }
        }
        .onChange(of: segmentInterval) { _, newValue in
            AppSettings.segmentRequestInterval = newValue
        }
        .sheet(isPresented: $showingLogin) {
            StravaLoginView { value, csrf in
                if let csrf { AppSettings.csrfToken = csrf }
                cookie = value   // onChange → Keychain 저장
            }
        }
    }
}
