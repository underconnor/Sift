# Sift 0.5.0 (10)

[제품 소개](https://underconnor.github.io/Sift/) · [배포 파일과 SHA-256](https://github.com/underconnor/Sift/releases/tag/v0.5.0) · [서비스](https://apps.flyjung.kr/sift)

## 설치와 사용

- Apple Silicon, macOS 14 이상을 지원합니다. 로컬 화자 분리에는 macOS 15 이상이 필요합니다. 설치 이미지를 열고 Sift를 응용 프로그램 폴더로 드래그하세요.
- 개발자 서명에 마이크 입력 권한을 추가했습니다. 시스템 설정에서 마이크를 허용했는데도 녹음이 시작되지 않았던 기존 배포본을 교체한 뒤 Sift를 다시 여세요.
- **설정 → 요약**에서 처리 방식과 자동 요약을 지정합니다. API 제공업체와 모델은 **설정 → API 연결 및 사용량**에서 정합니다. 로컬 요약에는 모델 설치가 필요합니다.
- API로 요약할 때 제공업체 이름이 붙은 버튼을 누르면 해당 문서의 전사가 전송됩니다. 자동 요약을 켜면 다음 녹음부터 녹음 시작 버튼에 대상이 나타납니다. 종료 후 전사가 준비되면 요약합니다. 첨부 자료는 수동 요청 때 선택한 경우에만 포함합니다. 외부 오디오 전사는 별도로 확인합니다.
- 키체인에서 키를 읽을 수 없으면 설정에서 **기존 키 연결**을 누르거나 키를 다시 저장하세요. 이때 macOS가 인증을 요청할 수 있습니다. 실행 중인 요약은 키체인 인증 없이 읽을 수 있는 키만 사용합니다.
- **더 간결하게**와 **더 구체적으로**는 전사 원문에서 새 요약을 만듭니다. 같은 길이는 **다시 요약**으로 생성하세요. 오른쪽 위 시계 버튼으로 이전 버전을 볼 수 있습니다. 사용자가 편집한 제목은 자동 제목으로 바꾸지 않습니다.

## Verification

- Developer ID signature, hardened runtime, microphone entitlement and usage description checked. Apple accepted the app and DMG. Both tickets were stapled and validated. Gatekeeper and DMG integrity checks passed. The final 13,609,231-byte image has SHA-256 `d888ef37a1decb07adeea3818a448857785b336d433869571dbb83a581605883`.
- A signed 0.5.0 candidate recorded 5.32 seconds of active audio including a pause and resume in an isolated microphone test. The library was removed without playback or upload. Later fixes covered summary handling, credentials and packaging. There was no additional physical capture.
- 335 Swift tests passed and 18 opt-in cases skipped. Four accuracy scorer tests passed. A separate real offline run with the signed helper and a synthetic Korean/English meeting passed. An isolated native UI check exercised all three summary actions with a zero-call cap. Provider fixtures cover both OpenAI and Anthropic. The mounted installer passed the MCP protocol smoke test.
- The balanced local model reproduced the main trade-off in a synthetic Korean lecture but omitted two assignment test cases in detailed mode. The compact model selects excerpts. Check important names, figures and deadlines against the transcript.
- Starting another recording can interrupt unfinished local processing. Resume transcription from the document and run summary manually in that case. No new two-hour power test, automatic updater or device sync is included.

## Packaging

The CI artifact is an ad-hoc development build. For distribution, set `SIFT_SIGN_IDENTITY` to a Developer ID Application identity and `SIFT_NOTARY_PROFILE` to a configured notarytool profile on the build Mac. Do not put credentials in the repository.

```sh
python3 -m venv .build/installer
.build/installer/bin/python -m pip install -r Resources/Installer/requirements.txt
export SIFT_DMG_PYTHON="$PWD/.build/installer/bin/python"
swift test
scripts/build-app.sh
scripts/notarize-distribution.sh
```

The DMG checksum is computed after stapling. Upload the DMG and its checksum to the matching GitHub tag. The separate stapled ZIP is for the apps.flyjung.kr release service. Its manifest is signed with the Sift release key, with the public verification key in `Resources/SiftRelease.pub`. Keep the private key outside the checkout. Sift makes no startup request to this service.
