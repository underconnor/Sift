<p align="center"><img src="Resources/Brand/Sift-1024.png" width="112" alt="Sift icon"></p>
<h1 align="center">Sift</h1>
<p align="center">대화가, 정리가 되다.<br>A local-first macOS workspace for recordings and transcripts.</p>

Sift는 마이크와 시스템 오디오를 녹음하면서 한국어·영어 전사를 표시하는 독립적인 SwiftUI 앱입니다. 녹음, 전사, 자료, 메모와 요약을 하나의 문서로 보관합니다. Vibe 소스나 리소스를 사용하지 않습니다.

**개발 중인 로컬 우선 프리뷰입니다.** [TODO](TODO.md) · [로컬 검증](docs/local-verification.md) · [이전 검증](docs/verification.md) · [사용자 요구사항](docs/user-instructions.md). 인식률과 배터리 수명은 환경에 따라 달라지며, 소수의 테스트 음성은 일반적인 정확도 평가를 대신하지 않습니다. 클라우드 확장과 기기 간 동기화는 현재 범위에서 보류했습니다.

## 시작하기

macOS 14 이상과 Swift 6 도구 체인이 필요합니다. 로컬 화자 분리는 Apple Silicon 및 macOS 15 이상에서 사용할 수 있습니다. 빌드는 고정 버전 WhisperKit/SpeakerKit과 검증된 llama.cpp 실행 파일을 내려받습니다.

```sh
git clone https://github.com/underconnor/Sift.git
cd Sift
swift test
scripts/build-app.sh
open build/Sift.app
```

1. **설정 → 전사 모델**에서 추천 전사 모델을 다운로드합니다. 자동 추천 또는 수동 선택을 사용할 수 있습니다.
2. **설정 → 녹음**에서 마이크·시스템·두 입력과 언어를 선택합니다.
3. **녹음** 버튼이나 `⌘N`으로 추가 선택창 없이 녹음을 시작합니다. 필요한 macOS 입력 권한은 처음 선택한 입력을 사용할 때 요청합니다. 권한 확인이나 오디오 장치 준비로 시작이 늦어질 수 있으며, 상태가 **녹음 중**으로 바뀐 뒤부터 소리가 저장됩니다. 기본 로컬 전사에는 Apple Speech 권한이나 한국어 Speech 자산이 필요하지 않습니다.
4. 전사 모델은 앱을 열 때 준비됩니다. 첫 설치 후 Core ML 준비에는 시간이 걸릴 수 있습니다. 준비 중에도 원본 녹음은 시작되며, 전사가 뒤따라갑니다. 모델이 없으면 원본은 저장하고 설치 필요 상태를 표시합니다.
5. 녹음 중에도 검색·메모·자료 첨부와 다른 문서 열기가 가능합니다. 중지하면 남은 전사와 원본을 저장합니다.
6. 요약 모델을 설치한 뒤 **요약 생성**을 누릅니다. 자동 요약은 기본적으로 꺼져 있습니다. 생성한 제목은 직접 수정한 제목을 덮어쓰지 않습니다.

빌드된 앱은 로컬 개발용 ad-hoc 서명을 사용하며 Apple 공증 배포본은 아닙니다.

## 로컬 모델

| 기능 | 선택 | 동작 |
| --- | --- | --- |
| 실시간·파일 전사 | Whisper Tiny / Base / Small / Large v3 Turbo | 한국어·영어·자동 감지. 두 입력은 별도 시간축으로 읽고 표시합니다. |
| 요약·제목 | Qwen3 4B / 8B, Q4_K_M | 요청할 때만 로컬 실행. 요약에 원문 근거를 요구하지만 결과 확인은 필요합니다. |
| 화자 분리 | SpeakerKit | 설치되어 있고 옵션이 켜져 있으면 녹음 종료 후 익명 화자를 분석합니다. 실시간 사람 식별은 아닙니다. |

작은 목소리가 빠졌다면 녹음 작업의 **작은 목소리까지 다시 전사**로 말소리 검출 없이 원본을 다시 처리할 수 있습니다. 이 경우 잡음이 글자로 나타날 수 있습니다.

모델 크기와 다운로드 진행률은 설정에서 확인합니다. 다운로드는 고정된 공개 모델 파일만 요청하며, 전사·요약·화자 분석은 설치된 파일로 수행합니다. 모델 준비와 실행이 실패하면 오류를 표시합니다. 추천은 기기 메모리와 설정에 따른 기본값이며 측정된 정확도 순위가 아닙니다.

## 녹음과 문서

- 녹음 목록 한 개와 문서 한 개로 구성한 화면, 카테고리와 선택적인 표 보기.
- 제목·태그·메모, 라이브러리 및 문서 검색, 시간별 전사·재생·탐색.
- 원본 마이크·시스템 트랙과 정렬된 혼합 파일 보존.
- 전사·수정·요약 이력 보존. 다시 전사해도 이전 발언과 수정 내용을 삭제하지 않습니다.
- PDF, PPTX, TXT, Markdown 첨부와 로컬 텍스트 추출. 자료를 참고한 재전사는 별도 검토 결과로 보관합니다. 구형 `.ppt`와 이미지뿐인 문서의 OCR은 지원하지 않습니다.
- 화면을 이동해도 녹음과 작업이 유지됩니다. 떠 있는 자막 창과 읽기 전용 MCP가 포함됩니다.

마이크와 시스템 입력을 함께 쓸 때 스피커 소리가 마이크에도 들어가면 같은 발언이 두 번 전사될 수 있습니다. 회의 상대 음성을 함께 기록할 때는 헤드폰 사용을 권장합니다.

긴 녹음의 요약은 구간별 요약을 합칩니다. 원문 근거를 확인하는 과정이 있어도 전체 내용의 정확성과 빠짐없음을 보장하지 않습니다. 새 녹음을 시작하면 이전 로컬 처리를 중단하며, 미완료 전사는 목록에 표시된 문서에서 **계속**을 눌러 재개합니다.

## Codex / Claude와 저장

`Contents/Helpers/sift-mcp`는 녹음 목록·검색·요약·전사·원본 경로를 제공하는 읽기 전용 stdio 서버입니다. [MCP 연결 안내](docs/mcp.md)를 확인하세요.

원본·자료·모델·설정은 기본적으로 `~/Library/Application Support/Sift`에 저장합니다. 저장소에 녹음이나 키를 넣지 않습니다. 기존 OpenAI 기능은 녹음별 외부 전송 확인 후에만 실행되며 키는 Keychain에 보관됩니다. 기본 경로는 로컬이고 자동 업로드는 없습니다. 연결한 MCP 클라이언트에는 라이브러리 읽기 권한이 생깁니다.

## 개발 구조

| 모듈 | 역할 |
| --- | --- |
| SiftCore | 문서, 원자적 저장, 전사·요약 이력, 환경설정과 MCP 요청 |
| SiftCapture | 마이크·Core Audio(14.4+)·ScreenCaptureKit 호환 경로, 원본 저장과 정렬 |
| SiftLocal | 검증된 모델 다운로드와 WhisperKit 실시간·파일 전사 |
| SiftSummary | 검증된 GGUF 다운로드, 격리된 llama.cpp 요약 실행 |
| SiftSpeakers / SiftSpeakerHelper | 로컬 화자 분석과 별도 실행 프로세스 |
| SiftTranscription | 첨부 자료 해석, 기존 명시적 OpenAI 연결, Keychain |
| SiftApp / SiftMCP | SwiftUI 작업 상태와 읽기 전용 stdio 서버 |

```sh
swift test
scripts/build-app.sh
python3 scripts/test-mcp.py build/Sift.app/Contents/Helpers/sift-mcp
```

[브랜드](docs/brand.md) · [디자인](docs/design.md). 앱 코드는 MIT이며, 포함된 실행 도구와 모델에는 각 라이선스가 적용됩니다. [제3자 구성요소](docs/third-party.md)
