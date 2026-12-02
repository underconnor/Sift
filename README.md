<p align="center"><img src="Resources/Brand/Sift-1024.png" width="112" alt="Sift icon"></p>
<h1 align="center">Sift</h1>
<p align="center">대화가, 정리가 되다.<br>A native macOS workspace for recordings, transcripts, and the context around them.</p>

Sift는 마이크·시스템 오디오를 녹음하고, 실시간 자막을 검색하며, 녹음 후 화자별 전사와 요약을 만드는 독립적인 SwiftUI 앱입니다. Vibe의 소스나 리소스를 사용하지 않습니다.

**개발 중인 0.1 프리뷰입니다.** 현재 구현·검증 상태와 남은 항목은 [TODO](TODO.md)와 [검증 기록](docs/verification.md), 모델별 제약은 [전사 조사](docs/transcription-research.md)를 확인하세요. 실제 한국어·영어 정확도와 전력 소모를 측정하기 전에는 최상위 성능을 보장하지 않습니다.

## 사용하기

macOS 14 이상, Xcode의 Swift 6 도구 체인이 필요합니다. 외부 패키지 의존성은 없습니다.

```sh
git clone https://github.com/underconnor/Sift.git
cd Sift
swift test
bash scripts/build-app.sh
open build/Sift.app
```

빌드된 `Sift.app`을 응용 프로그램 폴더로 옮겨 사용할 수 있습니다. 기본 빌드는 로컬 개발용 ad-hoc 서명을 사용하며 Apple 공증 배포본은 아닙니다.

1. **새 녹음**에서 마이크, 시스템 오디오, 두 입력 동시 녹음을 선택합니다.
2. macOS가 요청하는 마이크·음성 인식·화면 및 시스템 오디오 녹음 권한을 허용합니다. 시스템 녹음은 화면 영상을 저장하지 않습니다.
3. 녹음 중에도 전사 검색, 자료 첨부, 메모 작성이 가능합니다. 실시간 자막은 기기 내 Apple Speech를 사용할 수 있는 경우 제공됩니다.
4. **설정 → OpenAI API**에 본인 키를 저장합니다. 키는 macOS 키체인에 보관됩니다.
5. 녹음을 중지한 뒤 **고정밀 전사**를 실행합니다. 전송할 오디오·모델·참고 텍스트를 확인한 후 실행하며 API 비용이 발생합니다.

## 녹음과 문서

- 네이티브 사이드바, 목록/표 보기, 카테고리, 즐겨찾기, 제목·태그·메모.
- 시간별 전사와 화자 이름, 검색, 원음 재생·탐색, Markdown 내보내기.
- PDF, PPTX, TXT, Markdown 자료 첨부와 로컬 텍스트 추출. 구형 `.ppt`와 이미지뿐인 PDF의 OCR은 지원하지 않습니다.
- 원본 마이크·시스템 트랙을 보존하며, 두 입력을 녹음하면 시간 정렬된 혼합 파일을 별도로 만듭니다.
- 실시간/최종/수정 전사 이력을 보존합니다. 재전사 후 시간이 달라진 수정은 자동으로 다른 발언에 붙이지 않습니다.
- 자료는 전문 용어 참고용입니다. 전사에 없던 내용을 발언으로 자동 추가하지 않습니다.

## 모델 선택

| 모드 | 용도 | 제약 |
| --- | --- | --- |
| 정밀 검토 · 화자 + 용어 | 화자 전사와 최신 모델의 독립적인 용어 참고 전사를 함께 보관 | 같은 오디오를 두 번 업로드·과금. 결과를 자동 합치지 않음 |
| 최신 전사 · 용어 참고 | `gpt-transcribe`, 한국어·영어/혼합 언어 힌트와 자료 프롬프트 | 문장별 화자·시간 대신 업로드 구간의 시간 범위 |
| 고품질 · 화자 분리 | `gpt-4o-transcribe-diarize`의 화자·구간 시간 | 자료 프롬프트 미지원; 청크 간 화자 동일성 미확정 |
| 호환 모델 | GPT-4o Transcribe, Mini, Whisper | 모델별 시간·문맥·폐기 예정일은 조사 문서 참고 |

긴 파일은 제한된 크기로 나누어 전송합니다. 일부 구간 실패 시 완료된 부분과 경고를 보존합니다. 재시도는 다시 과금될 수 있습니다. 실시간 자막은 최종 고정밀 전사와 별개이며, 혼합 입력의 로컬 자막은 마이크를 대상으로 합니다.

## Codex / Claude에서 읽기

앱 번들에 `Contents/Helpers/sift-mcp`가 포함됩니다. 읽기 전용 stdio MCP로 녹음 목록·검색·요약·전사·원본 오디오 경로를 제공합니다. 자세한 설정과 리소스 제한은 [MCP 안내](docs/mcp.md)를 참고하세요.

## 저장과 개인정보

기본 라이브러리는 `~/Library/Application Support/Sift`입니다. 원본·전사·자료는 저장소 밖의 로컬 폴더에 보관되고 API 키는 Keychain에 있습니다. 자동 업로드나 분석 수집은 없습니다. 클라우드 전사·요약은 해당 녹음의 실행 확인 후 수행됩니다. MCP를 연결한 에이전트는 이 라이브러리의 내용을 읽을 수 있습니다.

## 개발 구조

| 모듈 | 역할 |
| --- | --- |
| `SiftCore` | 데이터 모델, 원자적 저장, 전사 이력, 안전한 경로 처리, MCP 요청 처리 |
| `SiftCapture` | AVAudioEngine, ScreenCaptureKit, 기기 내 Speech, 정렬·혼합 |
| `SiftTranscription` | OpenAI 요청, 청크 처리, Keychain, 첨부 자료 해석 |
| `SiftApp` | SwiftUI 문서·라이브러리와 작업 상태 관리 |
| `SiftMCP` | 제한된 크기의 newline JSON-RPC stdio 전송 |

```sh
swift test
bash scripts/build-app.sh
python3 scripts/test-mcp.py build/Sift.app/Contents/Helpers/sift-mcp
```

디자인과 재현 가능한 아이콘 소스: [디자인](docs/design.md) · [브랜드](docs/brand.md). MIT 라이선스.
