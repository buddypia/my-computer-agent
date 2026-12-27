# MyComputerAgent (mca)

<p align="center">
  <a href="README.md"><b>English</b></a> •
  <a href="README.ja.md"><b>日本語</b></a> •
  <a href="README.ko.md"><b>한국어</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26.0%2B-black?logo=apple" alt="macOS" />
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Security-Zero--Trust%20Privacy-success" alt="Zero-Trust Privacy" /></a>
  <a href="https://github.com/buddypia/my-computer-agent/actions/workflows/ci.yml"><img src="https://github.com/buddypia/my-computer-agent/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
</p>

> **공식 지원 언어**: 본 애플리케이션은 UI 인터페이스, 음성 인식 엔진, AI 모델 추론 응답의 모든 레이어에서 영어(English), 일본어(日本語), 한국어를 공식적으로 네이티브 지원합니다.
>
> 이 README는 요약입니다. 자세한 사용법은 [한국어 매뉴얼](docs/manual/MANUAL.ko.md), 설계와 CLI를 포함한 최신 전체 내용은 [영어 README](README.md)를 참고하세요.

하고 싶은 일을 Mac에 말하면 그대로 해 줍니다. MyComputerAgent는 지금 보고 있는 화면을 보고, "이거", "여기"가 무엇을 가리키는지 이해하고, 열려 있는 앱의 마우스와 키보드를 대신 움직입니다. 회의에서는 함께 들으면서 질문을 받았을 때 할 말을 제안하고, 전문 용어를 설명하고, 회의 메모를 남깁니다.

다른 앱의 접근성 트리(AXUIElement) 읽기, 가상 오디오 드라이버 없는 CoreAudio 프로세스 탭을 통한 시스템 오디오 캡처, 하드웨어 에코 캔슬레이션(AEC), 키보드 포커스를 뺏지 않고 전체 화면 앱 위에 뜨는 패널처럼 브라우저나 Electron으로는 만들 수 없는 기능을 쓰기 위해 네이티브 Swift로 작성했습니다.

---

## 주요 기능

| | |
|---|---|
| **대신 조작하기** | ⌃⌥V를 누르고 "3시 괜찮다고 답장해 줘", "이거 금요일로 옮겨 줘", "이 오류는 무슨 뜻이야?"처럼 말합니다. ⌥Space를 누르면 글자로 시킬 수 있습니다. 어떤 앱에서든 쓸 수 있고, 하는 도중에 고쳐 말하거나 언제든 멈출 수 있습니다. 전송·삭제·설치·허용·명령 실행 전에는 물어보고, 결제는 반드시 버튼으로 확인합니다. |
| **회의 돕기** | ⌃⌥M을 누르면 마이크로 내 목소리를, Mac에서 재생되는 소리로 상대방의 목소리를 듣습니다. 질문을 받으면 할 말을 제안하고, 전문 용어를 찾아 주고, 끝나면 결정 사항과 할 일을 정리합니다. 통화에 봇이 들어가지 않습니다. |
| **보기 (Sees)** | OS 이벤트(포커스 변경, 창 제목 변경, 타이핑 중단)를 트리거로 활성 창의 접근성 트리를 읽습니다. Canvas 기반 렌더링 앱에서는 온디바이스 Vision OCR로 자동 폴백합니다. 불필요한 프레임 레이트 감시(주기적 폴링)는 전혀 수행하지 않습니다. |
| **다른 도구에서 실행하기 (Acts)** | CoreGraphics 이벤트 합성과 접근성 API(AXUIElement)를 연동한 네이티브 GUI 제어(클릭, 타이핑, 키 조합, AppleScript 실행). 화면의 무엇을 조작할지는 Gemini Decision 2(TypeSafe 키만 있으면 Jev, 둘 다 없으면 로컬 의미 매칭)가 정합니다. 내장 코파일럿, CLI(`mca act`), 외부 MCP 클라이언트에서 안전하게 호출할 수 있습니다. |
| **듣기 (Hears)** | 하드웨어 AEC가 적용된 마이크 입력과, 가상 드라이버 없는 CoreAudio 프로세스 탭을 통한 시스템 오디오 출력을 분리 캡처합니다. 2개 독립 채널로 '나'와 '상대방'의 음성을 명확히 구분합니다. **앱 실행 시에는 아무것도 캡처하지 않습니다.** 말로 시키는 동안과 회의를 듣는 동안에만 마이크가 열리고, 끝나면 닫힙니다. 상시 캡처는 ✨ ▸ 설정 ▸ 일반 ▸ 오디오에서 활성화할 수 있습니다. |
| **텍스트 변환 (Transcribes)** | "말로 시키기"와 회의 도우미는 항상 Mac 안에서 음성을 글자로 바꿉니다. 받아쓰기와 상시 캡처는 두 가지 엔진 지원: 완전한 로컬 프라이버시를 보장하는 Apple 온디바이스 `SpeechAnalyzer`, 또는 뛰어난 다국어 정확도와 동음이의어 문맥 보정 및 불필요한 추임새 제거를 제공하는 **Gemini Helium 음성 배치 인식**. Apple 엔진 사용 시 음성 데이터는 절대 기기 밖으로 나가지 않습니다. |
| **말하기 (Talks)** | ✨ ▸ **기타 기능**에 있는 다른 두 가지 음성 기능입니다. 마이크 버튼은 **받아쓰기(Dictation)**: Mac에서 온디바이스/클라우드로 텍스트 변환 후 타이핑 질문과 동일한 채팅 모델로 전달됩니다. 옆의 파형 버튼은 **Live 대화**: 단일 소켓을 통해 Gemini가 음성을 직접 듣고 음성으로 답변하며, 실시간 정보가 필요할 때 웹 검색을 수행합니다. 어떤 모드든 사용자가 말한 내용은 작업 중인 화면 하단에 큼직한 자막으로 실시간 표시됩니다. |
| **기억하기 (Remembers)** | FTS5 전체 텍스트 검색을 지원하는 SQLite와 온디바이스 쿼리 확장을 탑재하여 정확한 단어가 아니더라도 문맥 의미로 검색할 수 있습니다. |
| **조언하기 (Advises)** | 온디바이스 모델이 모든 스캔을 1차 선별(트리아지)하여 기본적으로 침묵을 유지합니다. 게이트를 통과한 중요한 이벤트만 클라우드 모델로 전달됩니다. 채팅에서 '**화면 지켜보기(Watch my screen)**'를 켜면 타이머 주기로 화면 이미지 자체를 분석하여 실수, 오류, 위험, 더 빠른 방법을 발견했을 때만 조언합니다 (기본값 꺼짐, 앱 재실행 시 항상 꺼진 상태로 시작). |
| **보여주기 (Shows)** | ✨ 메뉴에서 여는 채팅 창. 답변과 에이전트의 자체 관찰 내용이 단일 스레드로 정리됩니다. 메뉴바 팝오버뿐 아니라 전체 화면 앱 위에도 항상 표시되고 에디터 포커스를 뺏지 않으며 클릭 관통이 가능한 플로팅 `NSPanel` 오버레이를 제공합니다. |
| **공유하기 (Shares)** | 로컬에 기록된 컨텍스트 및 GUI 자동화 툴 세트(`computer`, `click_element`, `run_applescript`, `inspect_ui_elements`, `typesafe_act`)를 MCP(Model Context Protocol) 서버로 외부에 노출하여 Claude Code, Codex 등 다른 개발 에이전트와 연동합니다. Mac이나 브라우저를 조작하는 도구는 `config.json`에 `"mcpAllowDangerousTools": true`를 설정하거나, 화면과 마우스·키보드만 허용하는 `mca mcp --computer-use`로 시작하지 않으면 MCP를 통해 거부됩니다. `computer`는 스크린샷을 반환할 수 있어 Cursor의 Computer Use처럼 클라이언트가 보고, 조작하고, 확인할 수 있습니다. |

---

## 요구 사항

- macOS 26 이상, Apple Silicon Mac
- Xcode 26.6+ / Swift 6.2+
- 결제를 켠 [Gemini API 키](https://aistudio.google.com/api-keys). "말로 시키기", 회의 도우미, 채팅, 실시간 대화에 씁니다. Google 무료 등급에서는 보낸 내용을 사람이 읽거나 Google 제품 개선에 쓸 수 있으므로, 남에게 보이면 안 되는 화면에는 맞지 않습니다. Gemini 키가 없으면 "말로 시키기"와 회의 도우미는 OpenAI 키로 동작합니다. Anthropic 키로도 동작하지만 할 수 있는 일이 줄어듭니다.
- (선택 사항) 그 밖의 기능에 Gemini, Anthropic, 또는 TypeSafe AI API 키. 키가 없어도 화면 기록, 검색, 로컬 GUI 판정은 정상 동작합니다.

## 빌드 방법

```bash
./Scripts/bundle.sh
open build/MyComputerAgent.app
```

앱 번들 생성(`bundle.sh`)은 필수입니다. macOS는 서명된 번들 식별자에 권한을 부여하고 `Info.plist`에서 권한 안내 문구를 읽어오며, 서명되지 않은 바이너리에서는 `AudioHardwareCreateProcessTap`이 **안내 창도 띄우지 않고 즉시 실패**하여 앱 버그처럼 보이기 때문입니다.

배포용 빌드는 Developer ID 인증서를 지정합니다: `./Scripts/bundle.sh "Developer ID Application: …"`.

## 초기 설정

앱을 실행한 후, ✨ 메뉴바 아이콘 ▸ **Settings…(설정…)**에서 설정을 완료합니다. 아래 두 단계는 반드시 실행 중인 앱 UI 내부에서 수행해야 하며, 터미널에서는 정상 동작하지 않습니다:

1. **권한 승인** — 손쉬운 사용(Accessibility), 화면 기록(Screen Recording), 마이크(Microphone), 오디오 캡처(Audio Capture).
   macOS는 권한 요청 창을 띄운 주체 프로세스에 권한을 부여합니다. 터미널에서 `mca doctor` 등으로 승인하면 권한이 Terminal.app에 부여되어 실제 에이전트 앱에는 권한이 남지 않습니다. 또한 macOS는 앱 식별자당 한 번만 창을 띄우므로, 이후에는 '시스템 설정 ▸ 개인정보 보호 및 보안'에서 설정해야 합니다. 설정 창의 권한 탭에서 해당 설정 페이지로 즉시 이동하는 딥링크를 제공하며 스위치 상태가 실시간 반영됩니다.
2. **모델 및 API 키** — Gemini API 키를 붙여넣습니다. 키는 후술할 Secure Enclave 기반 HPKE 암호화로 안전하게 저장되며, 앱 자체가 키체인 항목을 소유하므로 '접근을 허용하겠습니까?' 대화상자 없이 즉시 읽어옵니다. 키 추가는 앱 재실행 없이 즉시 적용됩니다.

설정이 끝나면 ⌃⌥V를 누르고 화면에 보이는 것에 대해 물어보세요. 처음에는 말하는 언어의 음성 인식 모델을 macOS가 내려받을 수 있습니다(화면 위쪽 막대에 표시됩니다).

`mca auth set gemini` CLI 명령어 또한 동작하지만, 이 경우 키체인 소유권이 CLI 바이너리에 귀속되어 앱에서 처음 읽을 때 macOS 권한 확인 창이 뜨게 됩니다 (백그라운드 에이전트에서는 놓치기 쉽고 키가 없는 것처럼 보일 수 있습니다).

## 보안 및 개인정보 보호 (Security & Privacy)

MyComputerAgent는 철저한 **제로 트러스트, 로컬 우선(Zero-Trust, Local-First)** 보안 및 프라이버시 아키텍처를 기반으로 설계되었습니다. 상세 보안 정책 및 취약점 제보 절차는 [SECURITY.ko.md](SECURITY.ko.md) 문서를 참고해 주세요.

- **하드웨어 기반 비밀정보 암호화**: 설정 화면에서 입력된 API 키는 Apple Silicon의 **Secure Enclave(SEP)** 내에서 생성된 P-256 키에 **HPKE (RFC 9180, `P256_SHA256_AES_GCM_256`)** 방식으로 암호화(밀봉)되어 저장됩니다. 평문 키는 디스크나 평문 키체인에 절대 저장되지 않습니다.
- **패스워드 관리자 윈도우 사전 차단**: 1Password, Bitwarden, Keychain Access, LastPass, KeePassXC 등 주요 비밀번호 관리 프로그램 창은 화면 캡처 및 접근성 검사 대상에서 원천 배제되어 메모리나 디스크에 남지 않습니다.
- **보안 텍스트 보호**: `AXSecureTextField`(비밀번호 입력 필드)의 내용은 일절 읽지 않습니다.
- **실시간 개인정보 및 토큰 마스킹**: 모델로 전송되는 모든 UI 요소 텍스트는 정규식 새니타이저를 거쳐 API 키, 베어러 토큰, 카드 번호 등이 자동으로 마스킹 처리됩니다.
- **자가 감시 루프 방지**: 코파일럿 자체의 PID 및 윈도우(HUD, 채팅 창)는 `sharingType = .none`으로 보호되어 화면 제어 및 OCR 과정에서 자기 자신을 재귀 인식하거나 응답을 환각하는 루프를 차단합니다.
- **앱 시작 시 마이크 꺼짐**: "항상 마이크로 듣기"를 켜 두지 않았다면 실행 시 마이크는 열리지 않습니다. 말로 시키는 동안(⌃⌥V), 회의를 듣는 동안(⌃⌥M), 음성 세션 동안에만 열리고, 끝나면 닫힙니다.
- **"말로 시키기"가 밖으로 보내는 데이터**: 사용 중인 디스플레이(작업이 다른 디스플레이로 이어지면 그 디스플레이)의 이미지, 맨 앞 앱과 창의 이름, 포인터 아래 요소, 선택한 글자, 조작한 입력란 내용의 끝부분, 요청 글을 Google(Gemini 키가 없으면 OpenAI나 Anthropic)로 보냅니다. Google 무료 등급에서는 보낸 내용이 제품 개선에 쓰일 수 있습니다. **이미지는 화면 위쪽 막대를 열 때와 말을 시작할 때 보냅니다.** 회의에서는 받아쓴 글자와, 화면 이야기가 나왔을 때의 이미지 한 장을 보냅니다. 목소리 자체는 어느 쪽에서도 Mac 밖으로 나가지 않습니다.
- **회의를 받아쓰기 전에 상대방에게 알리세요**: 동의가 필요한 나라나 회사가 있습니다. 패널에서 안내문을 복사할 수 있습니다.
- **GUI 판정 때 밖으로 보내는 데이터**: 채팅에 한 요청(쓴 글, 받아쓴 말, 지켜보기의 목표와 그때 읽은 윈도우 글자. 조작 요청인지 판정)과, 조작의 각 단계에서 요청 글, 맨 앞 앱의 이름, 화면의 후보(라벨, 값, 좌표)입니다. Gemini 키가 있으면 Google(`gemini-decision-2`)로 가고, 글만으로 부족하면 선택한 창이나 디스플레이의 스크린샷(긴 변 768px)도 함께 갑니다. TypeSafe 키만 있으면 TypeSafe Jev로 가며 스크린샷은 보내지 않습니다. Cloudflare Workers AI(Clef)는 `MCA_SYSTEM_ONE=clef`(또는 `clef-flash`)로 직접 켰을 때만 쓰며 Google과 같은 내용을 받습니다. 키가 둘 다 있을 때 Jev를 계속 쓰려면 `MCA_SYSTEM_ONE=typesafe`를 지정하세요. 로컬 EmbeddingGemma 서버를 설정했거나 `MCA_SYSTEM_ONE=offline`이거나 키가 없으면 이 Mac 안에서 판정합니다.
- **표준 입출력(stdio) 기반 MCP 서버**: 외부 AI 에이전트(Claude Code, Codex 등) 연동용 MCP 서버는 로컬 표준 입출력 파이프로만 통신하며 로컬 네트워크 포트를 외부에 노출하지 않습니다.

---

## 문서

- [사용자 매뉴얼](docs/manual/MANUAL.ko.md) ([English](docs/manual/MANUAL.md) • [日本語](docs/manual/MANUAL.ja.md))
- [기여 가이드라인](CONTRIBUTING.ko.md) ([English](CONTRIBUTING.md) • [日本語](CONTRIBUTING.ja.md))
- [보안 정책](SECURITY.ko.md) ([English](SECURITY.md) • [日本語](SECURITY.ja.md))
- [행동 강령](CODE_OF_CONDUCT.ko.md) ([English](CODE_OF_CONDUCT.md) • [日本語](CODE_OF_CONDUCT.ja.md))

---

## 라이선스 (License)

- **프로젝트 라이선스**: 본 프로젝트는 **MIT 라이선스**에 따라 배포됩니다. 자세한 내용은 [LICENSE](LICENSE) 파일을 참조하세요.
- **서드파티 고지**: 사용하는 오픈소스 라이브러리(`swift-sdk`, `eventsource`, Apple Swift 패키지)의 라이선스 및 저작권 고지는 [NOTICES.md](NOTICES.md)를 참조하세요. `Scripts/bundle.sh`는 `LICENSE`와 `NOTICES.md`를 `MyComputerAgent.app/Contents/Resources/`에 복사합니다.
- **보안 정책**: 취약점 제보 및 보안 정책은 [SECURITY.md](SECURITY.md)를 참조하세요.

Copyright (c) 2026 buddypia / MyComputerAgent Contributors.
