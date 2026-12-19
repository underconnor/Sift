# Sift 0.5.1 (11)

[다운로드](https://github.com/underconnor/Sift/releases/tag/v0.5.1) · [앱 소개](https://apps.flyjung.kr/sift) · [설치와 요약 사용법](release-0.5.0.md#설치와-사용)

## 변경 사항

- Finder에서 일부 설치 창에 배경이 표시되지 않고 아이콘이 작아졌습니다. 배경 색상 기본값을 포함해 아이콘 보기 설정을 저장하고, 탭 막대가 보일 때도 이름이 읽히도록 창을 564 × 374포인트로 조정했습니다.
- 요약 생성 중에 자동 제목을 끄면 기존 제목을 유지합니다. 제안된 제목은 요약 이력에 보관합니다.
- 이전 키가 잠긴 경우 연결이 필요하다고 표시합니다. **설정 → API 연결 및 사용량 → 기존 키 연결**에서 인증하거나 키를 새로 저장하세요. 요약 중에는 인증 창을 표시하지 않습니다.

![Finder에서 확인한 Sift 0.5.1 설치 창](images/sift-installer-0.5.1.png)

## Verification

- Apple accepted the Developer ID app and disk image. Both tickets were stapled. Signature, Gatekeeper, microphone entitlement, mounted app, MCP smoke and disk integrity checks passed. Final DMG SHA-256 is `674e7e522a522543945555ee1067a3d7a4e2b1971310a126494d67b4f5621e48`.
- The signed runtime passed the separate offline Korean/English synthetic meeting test. Two independent Claude reviewers and an agy reviewer found no release blocker in the patch.

- 336 Swift tests passed. 18 optional tests were skipped. The new regression failed with a changed document title before the fix and passed afterwards. Four accuracy scorer checks passed.
- The previous disk image passed structural verification but showed small icons and a missing background in Finder. The installer was checked again in Finder with the tab bar visible. The updated light label area preserves contrast below both icons.
- A synthetic OpenAI request in the 0.5.0 app encountered an inaccessible legacy credential. It displayed the reconnect action with no Keychain dialog and no HTTP attempt. The previous successful paid test used the provider schema described in [provider verification](providers.md).
- See [0.5.0 checks](release-0.5.0.md#verification) for the microphone fixture and model limitations. No additional microphone recording, cross-device sync or endurance measurement was performed for this patch.

## Packaging

Use the [notarized distribution procedure](release-0.5.0.md#packaging). The distribution requires Developer ID signing. GitHub Actions builds a separate development artifact.
