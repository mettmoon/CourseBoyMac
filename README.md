# CourseBoyMac

지도 위에서 자전거 코스를 그리고 다듬어 TCX·GPX로 내보내는 macOS 앱입니다. Strava 경로를 불러와 구간(segment) 정보를 CueSheet(`CoursePoint`)로 넣은 코스도 만들 수 있습니다.

iOS 앱은 [CourseBoyMobile](https://github.com/mettmoon/CourseBoyMobile)으로, 코스 파일 파서는 [CourseBoyPreviewCore](https://github.com/mettmoon/CourseBoyPreviewCore)로, Strava·TCX·CueSheet 로직과 `courseboy` CLI는 [CourseBoyKit](https://github.com/mettmoon/CourseBoyKit)으로, Garmin IMG 지도 파일 읽기는 [CourseBoyMapFile](https://github.com/mettmoon/CourseBoyMapFile)로 분리했습니다.

## 기능

- **프로젝트 문서** — 작업을 `.csb`(CourseBoy Project) 문서로 저장합니다. TCX·GPX 파일도 열 수 있습니다.
- **코스** — 프로젝트 하나에 코스를 여러 개 둡니다. 코스마다 레이어 순서와 섹션의 코스 포함 여부·가림이 따로여서, 같은 섹션을 섞거나 빼 여러 유형의 코스를 만듭니다. 섹션의 경로·큐시트·이름·색은 모든 코스가 함께 씁니다.
- **레이어** — 프로젝트는 섹션과 이미지 레이어로 이루어집니다. 섹션마다 코스 포함 여부·가림·경로 색(단일색상·경사도)을 정하고, 코스 파일이나 이미지를 레이어 목록에 끌어다 놓아 추가합니다.
- **편집 도구** — 선택(S)·블레이드(B)·줌(Z)·이동(H)·경로(R).
- **경로 그리기** — 경유지를 찍으면 경로 엔진이 길을 찾습니다. OSRM, BRouter, 통신 없이 지도 파일로 찾는 오프라인 지도 가운데 고릅니다.
- **큐시트** — 지도와 고도 그래프에서 큐 항목을 추가·수정합니다.
- **고도** — 고도 그래프를 경사도 색으로 칠하고, 지도 파일이나 Open-Meteo로 코스 고도를 새로 채웁니다.
- **지도** — 표준(밝은·어두운)·하이브리드·위성·OpenStreetMap. 사용자가 넣은 Garmin IMG 지도 파일을 바탕 지도 위에 얹고 노면 정보를 읽습니다.
- **Strava** — 로그인해 내 경로를 불러오고, 경로에 걸친 구간 정보를 받아 큐시트로 만듭니다.
- **내보내기** — TCX·GPX로 내보낼 때 포인트 밀도를 골라 파일 크기를 줄일 수 있습니다. 지도와 고도표를 담은 공유 이미지(PNG, 투명 배경 지원)도 만듭니다.
- **그 밖에** — 경로·구간 3D 보기, 카카오 장소 검색, Finder Quick Look 미리보기(`.csb`·TCX·GPX).

## 구성

| 경로 | 내용 |
| --- | --- |
| `CourseBoy.xcodeproj` | Xcode 프로젝트 |
| `CourseBoy` | macOS 앱(`CourseBoy`) |
| `CourseBoyMacQuickLook` | Finder Quick Look 확장 |
| `CourseBoyMapSnapshotService` | Quick Look 확장이 쓰는 지도 스냅샷 XPC 서비스 |

## 의존 패키지

Xcode 프로젝트가 GitHub 원격 패키지(`main` 브랜치)로 참조합니다. 고정된 리비전은 `Package.resolved`에 있습니다.

| 패키지 | 제품 |
| --- | --- |
| [CourseBoyKit](https://github.com/mettmoon/CourseBoyKit) | `CourseBoyKit` |
| [CourseBoyPreviewCore](https://github.com/mettmoon/CourseBoyPreviewCore) | `CoursePreviewCore` |
| [CourseBoyMapFile](https://github.com/mettmoon/CourseBoyMapFile) | `CourseBoyMapFile` — Garmin IMG 지도 오버레이와 노면 정보 |

패키지를 고친 뒤에는 Xcode에서 File → Packages → Update to Latest Package Versions로 갱신하고 바뀐 `Package.resolved`를 커밋합니다.

## 쓰는 외부 서비스

| 서비스 | 쓰임 |
| --- | --- |
| Strava | 내 경로와 구간 정보 |
| [OSRM](https://router.project-osrm.org) · [BRouter](https://brouter.de) | 경로 찾기 |
| [Open-Meteo](https://open-meteo.com) | 고도 |
| OpenStreetMap 타일 | 지도 종류 OpenStreetMap, 공유 이미지 |
| 카카오 로컬 API | 장소 검색 |

## 빌드

macOS 26 이상이 대상입니다.

```bash
open CourseBoy.xcodeproj
```

## CLI와 분류 규칙

`courseboy` CLI 사용법과 CueSheet 분류 규칙은 [CourseBoyKit README](https://github.com/mettmoon/CourseBoyKit#readme)에 있습니다.
