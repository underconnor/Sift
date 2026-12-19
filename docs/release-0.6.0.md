# Sift 0.6.0 (12)

[Mac용 다운로드](https://github.com/underconnor/Sift/releases/tag/v0.6.0) · [앱 소개](https://apps.flyjung.kr/sift) · [설치와 요약 사용법](release-0.5.0.md#설치와-사용)

## 강의 녹음 정리하기

1. 사이드바에서 **녹음** 옆의 **+**를 눌러 `26수업`을 만듭니다. 그 폴더 위에 마우스를 올리고 **+**를 눌러 `인공지능입문`을 만듭니다.
2. 강의 녹음을 `인공지능입문` 위에 놓습니다. 펼쳐진 폴더 안의 다른 녹음 위에 놓아도 같은 폴더로 이동합니다. 접힌 폴더 위에 잠시 머무르면 폴더가 열립니다.
3. 폴더를 다른 폴더 가운데에 놓으면 하위 폴더가 됩니다. 위아래 경계에 놓으면 표시선 위치로 이동합니다. 최상위로 꺼내려면 **녹음** 글자 위에 놓으세요. 마우스 오른쪽 버튼으로 이동 메뉴를 열 수도 있습니다.
4. 자주 듣는 녹음은 목록 위의 별표로 끌거나 제목 옆의 별표를 누르세요. 원래 폴더는 유지됩니다. 목록 위 별표를 다시 누르면 전체 목록으로 돌아갑니다.
5. 사이드바에서 과목명으로 검색하면 상위 폴더와 해당 과목 아래 녹음을 함께 볼 수 있습니다. 폴더를 삭제하면 바로 아래 폴더와 녹음이 한 단계 위로 이동합니다. 최상위 폴더의 녹음은 미분류로 이동합니다.

![가상 강의 문서로 확인한 Sift의 폴더와 녹음 목록](images/sift-folders-0.6.0.png)

첫 창은 기본 1,000 × 680포인트로 열립니다. 기존에 크게 저장된 창은 일반 창으로 열릴 때 한 번 조정됩니다. 이후 사용자가 바꾼 크기를 유지합니다. 폴더 순서와 즐겨찾기는 저장됩니다. 폴더를 접은 상태는 창을 다시 열면 초기화됩니다.

## Verification

- Apple accepted the Developer ID app and disk image. Ticket validation, Gatekeeper assessment, microphone entitlement checks, disk integrity and the MCP smoke test passed. The final DMG SHA-256 is `d666f4bcc9c8fb990a391fdb630622131a78c5a9046cf91b0b9a477fd75ba379`.
- 358 Swift tests passed. 18 optional tests were skipped. Four accuracy scorer tests passed. The new tests cover startup sizing, legacy category files, nested membership, ordering, search, conflicting edits, deletion, cycles, favorites and preservation of transcript and note fields.
- A separate macOS QA app used generated text and no audio files. Window-local pointer and keyboard events exercised folder creation, collapse, drag to a folder, drag onto its contents, folder nesting, reordering, favorites, a rejected cycle, filtering, double-click rename and focus behavior. The test checked the resulting files and reopened the library. The screenshot shows that synthetic library.
- Two independent Claude reviews and an agy review informed corrections to drop targets, guides, focus, stale edits and icon alignment. The final regression included a no-op drop onto the original parent.
- Invalid category JSON is preserved. If it cannot be read, writes stop until the file is repaired or restored from a backup. There is no in-app repair wizard.
- No audio capture, provider calls or new accuracy measurements were required for this library update. The [two-hour recording and power comparison](sustained-validation.md) remains deferred. [Previous speech checks](local-accuracy-validation.md) have separate conditions and limitations.

## Packaging

Use the [notarized distribution procedure](release-0.5.0.md#packaging). The GitHub Actions development artifact uses ad-hoc signing. The release DMG is for Apple Silicon running macOS 14 or later.
