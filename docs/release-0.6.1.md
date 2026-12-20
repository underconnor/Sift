# Sift 0.6.1 (13)

[Mac용 다운로드](https://github.com/underconnor/Sift/releases/tag/v0.6.1) · [앱 소개](https://apps.flyjung.kr/sift) · [설치와 요약 사용법](release-0.5.0.md#설치와-사용)

## 강의 제목을 읽고 정리하기

- 폴더에 넣지 않은 녹음은 폴더 목록 아래에 제목만 표시됩니다. 문서의 날짜 옆에서도 빈 카테고리 표시를 없앴습니다.
- 기본 너비 258pt에서 **26수업 → 인공지능입문**에 들어간 일반 녹음은 왼쪽 40pt부터 제목이 시작됩니다. 이전 버전은 88pt였습니다. 폴더 밖 제목은 18pt부터 시작됩니다. 두 줄을 넘는 긴 제목은 마우스를 올려 확인할 수 있습니다.
- 녹음을 폴더에 넣으려면 폴더 이름 위에 놓으세요. 꺼내려면 전체 목록의 **녹음** 글자 위에 놓거나 녹음의 **폴더로 이동 → 폴더 밖으로 이동**을 선택하세요. 즐겨찾기는 그대로 유지됩니다.
- 폴더의 가운데에 다른 폴더를 놓으면 하위 폴더가 됩니다. 위아래 경계에 놓으면 순서를 바꿀 수 있습니다. 접힌 폴더 위에 잠시 머물면 열립니다.
- 창 높이에 맞춰 목록, 설정 버튼, 전사 끝과 재생바의 여백을 조정했습니다. 키보드 이동 시 표시되는 윤곽선은 선택한 행 전체를 따라갑니다.

![가상 강의 문서와 무음 파일로 확인한 사이드바와 재생바](images/sift-sidebar-0.6.1.png)

## 녹음 중 저장과 파일 가져오기

녹음 도중 자막과 경과 시간을 보관함에 저장하는 작업은 백그라운드에서 실행됩니다. 녹음 중에는 약 4초 간격으로 저장하고, 일시정지하면 최신 자막을 한 번 더 저장합니다. 저장이 밀리면 대기 중인 내용은 가장 최근 자막으로 갱신합니다. 쓰기에 실패해도 새 자막을 메모리에 유지합니다. 저장 장치에 문제가 생기면 오류를 확인하고 종료 전 저장을 다시 시도하세요. 저장되지 않은 자막은 앱이 강제로 종료되면 유실될 수 있습니다.

일시정지하면 경과 시간 타이머가 멈추고 Sift의 자동 잠자기 차단이 해제됩니다. 다시 녹음하면 둘 다 재개됩니다. 가져오기 작업 중에 다른 문서를 열면 파일 복사가 끝난 뒤에도 보고 있던 문서를 유지합니다.

## Verification

- Apple accepted the Developer ID app and disk image for notarization. Both stapled tickets passed validation and Gatekeeper accepted both artifacts. The signed microphone entitlement, disk image integrity, and isolated MCP checks passed. DMG SHA-256 `0eb601346428f686fadbd5fcd11dd05c774c4d91046a7328b7e729a252917885`.
- The [library changes](https://github.com/underconnor/Sift/commit/bb6f416665528c99ae806926cdd2b598c4283925) and [pause fix](https://github.com/underconnor/Sift/commit/11b60b2eca6437dae843a971cfa3c09ff293513d) passed 374 Swift tests locally, with 18 opt-in tests skipped. Four accuracy scorer tests passed. [Hosted macOS CI](https://github.com/underconnor/Sift/actions/runs/50525300408) passed through development packaging and the MCP smoke test. The signed test image passed the Finder layout, background, binary comparison and isolated MCP smoke checks.
- Two independent reviewers examined UI and background work. The second agy review confirmed the checkpoint and shortcut changes and identified a text-editing focus case. The final build includes that correction and its regression test. Further independent review found a stalled checkpoint that could leave a paused capture behind. Both the blocked-write pause test and the coalescing test failed before the follow-up and passed after it. Claude review was unavailable for this release.
- Additional isolated checks held the library write lock while the workspace switched documents and queried live text, then verified the saved caption after unlocking. A separate 1,000-document fixture alternated 100 live updates and verified every search result. These checks exercise search and storage behavior. They do not measure device power or end-to-end frame rate.
- The native macOS checks used isolated libraries of six and 100 generated recordings. Window-local input exercised drag out of a folder, selection, arrow navigation, collapse and scrolling. At a compact window height the last recording and last paragraph were visible above the footer and player after scrolling. The screenshot shows generated text and silent fixture audio. No private library was used for testing.
- The automated sidebar checks render long Korean and English recording titles at 215, 258 and 330 pt. Other fixtures exercise a failed save, overlapping notes and checkpoints, search during live updates, pause/resume, import cancellation, copy failure and navigation. The landing page was checked at five widths from 320 to 1,280 pixels.
- This release did not repeat live microphone, system audio, paid inference, speech accuracy or two-hour power measurements. See [previous speech measurements](local-accuracy-validation.md) and [deferred endurance checks](sustained-validation.md).

## Packaging

Use the [notarized distribution procedure](release-0.5.0.md#packaging). The GitHub Actions development artifact uses ad-hoc signing. The release DMG is for Apple Silicon running macOS 14 or later.
