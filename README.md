# Note

Note는 **회의마다 전사 원문과 요약을 Markdown 파일 하나에 저장하는 macOS 앱**입니다. [Hex](https://github.com/anomalyco/hex)가 녹음과 음성 인식을 담당합니다. Note에서는 실시간 전사를 읽고, 지난 회의를 검색하고, 원하는 CLI로 요약을 만들 수 있습니다.

## 내 Mac에 설치하기

Note는 macOS 27 이상에서 실행됩니다. 녹음과 전사에는 Hex가 필요합니다. AI 요약은 선택 사항입니다.

### 처음 빌드하기

1. [Apple의 Xcode 다운로드 안내](https://developer.apple.com/xcode/resources/)에서 Mac App Store를 열어 Xcode를 설치합니다. 빌드에는 Xcode 앱 전체가 필요합니다.
2. Xcode를 한 번 열고 사용권 계약과 추가 구성요소 설치를 마칩니다.
3. 터미널에서 다음 명령을 실행합니다. 소스는 홈 폴더의 `meet-note`에 저장됩니다. 이미 내려받았다면 [업데이트하기](#업데이트하기)를 참고하세요.

```sh
git clone https://github.com/sangwoo-kr/meet-note.git ~/meet-note &&
cd ~/meet-note &&
./scripts/bundle-app.sh
```

마지막에 `Bundled: build/Note.app`과 SDK 버전이 표시되면 빌드가 끝난 것입니다. 스크립트는 Release 앱의 SDK와 코드 서명을 확인한 뒤 `build/Note.app`을 교체합니다.

### 응용 프로그램 폴더에 설치하기

처음 설치할 때는 다음 명령으로 앱을 복사하고 실행합니다. 이미 `/Applications/Note.app`이 있으면 복사하지 않습니다.

```sh
test ! -e /Applications/Note.app &&
ditto ~/meet-note/build/Note.app /Applications/Note.app &&
open /Applications/Note.app
```

복사 권한이 없으면 `open -R ~/meet-note/build/Note.app`으로 Finder에서 앱을 찾습니다. **응용 프로그램** 폴더로 복사하고 Mac에서 요청하면 관리자 인증을 진행합니다. 설치 없이 실행하려면 `open ~/meet-note/build/Note.app`을 사용합니다.

## 첫 회의 기록하기

> **첫 녹음 전에 자동 요약 설정을 확인하세요.** 기본값으로는 녹음이 끝나면 Note가 전사 원문을 `agy`에 전달합니다. CLI 설정에 따라 내용이 외부 서비스로 전송될 수 있습니다. 전사만 저장하려면 **설정 > AI 요약**에서 **녹음 종료 후 자동으로 요약 실행**을 끕니다.

1. Apple Silicon Mac에서는 [Hex 다운로드](https://github.com/anomalyco/hex#downloads)에서 macOS용 Stable DMG를 엽니다. Hex를 **응용 프로그램** 폴더에 복사하고 실행합니다. Homebrew를 사용한다면 아래 명령으로도 설치할 수 있습니다.

   ```sh
   brew install --cask anomalyco/tap/hex
   open -a Hex
   ```

2. Hex에서 **Meetings**를 켜고 오디오 입력과 전사 언어를 설정합니다. 마이크와 시스템 오디오를 녹음하려면 Hex가 요청하는 macOS 권한을 허용합니다.
3. Note의 **설정 > 일반**에서 **회의록 저장 폴더**를 확인합니다. **녹음 및 전사** 상태가 **연결됨**으로 표시되지 않으면 [문제 해결](#문제-해결)을 참고하세요.
4. 자동 요약을 사용하려면 [AI 요약 설정](#ai-요약-설정)에 따라 CLI를 준비합니다. **설정 > AI 요약**에서 **기본 요약기**를 선택합니다.
5. 창 상단의 원형 녹음 아이콘을 누릅니다. **녹음 중** 표시와 경과 시간이 나타나면 녹음이 시작된 것입니다.
6. 회의가 끝나면 같은 자리의 정지 아이콘을 누릅니다. 전사 저장이 끝나면 사이드바에서 회의를 선택해 **전사 원문**을 확인합니다.

메뉴 막대에서도 **녹음 시작**과 **녹음 중지**를 선택할 수 있습니다. Note 창을 닫아도 앱은 계속 실행됩니다. 완전히 종료하려면 메뉴 막대의 파형 아이콘을 눌러 **Note 종료**를 선택합니다.

## 회의록 찾기와 관리

사이드바의 **모든 회의 검색**은 제목, 요약, 전사 원문을 검색합니다. 특정 회의에서 발언을 찾으려면 **전사 원문**을 선택한 뒤 `⌘F`를 누릅니다.

| 단축키 | 동작 |
| --- | --- |
| `⇧⌘R` | 녹음 시작 또는 중지 |
| `⌘F` | 현재 본문에서 찾기 |
| `⌘G` / `⇧⌘G` | 다음 결과 / 이전 결과 |
| `Esc` | 본문 검색창 닫기 |

- 회의록의 기본 저장 폴더는 `~/Documents/MeetingNotes`입니다. 선택한 폴더 바로 아래의 `.md` 파일만 표시하며 심볼릭 링크는 제외합니다. 앱에서 회의 제목을 바꿔도 파일 이름은 유지됩니다.
- Note는 파일 머리말에 `hex_id`가 있거나 본문에 `## 전사 원문` 제목이 있으면 회의록으로 관리합니다. 그 외의 Markdown 파일은 읽기 전용으로 엽니다.
- 앱을 다시 열었을 때 미완료 녹음이 표시되면 상태에 따라 **녹음 이어보기**, **종료 및 저장**, **저장 재시도**를 선택합니다.

## AI 요약 설정

`agy`, `claude`, `codex` 중 사용할 CLI를 설치하고 터미널에서 인증을 마칩니다. 메뉴 막대에서 **Note 종료**를 선택한 뒤 앱을 다시 엽니다. **설정 > AI 요약**에서 해당 요약기에 **사용 가능**이 표시되는지 확인합니다.

자동 요약을 꺼도 저장된 회의에서 **요약 생성**이나 **다시 요약**을 선택할 수 있습니다. 요약에 실패하면 **요약 실패**를 펼쳐 원인을 확인하고 **재시도**를 누릅니다.

**다시 요약**에 성공할 때마다 같은 Markdown 파일에 새 요약과 생성 시각, 요약기, 프롬프트 이름을 저장합니다. 이전 요약은 개수 제한 없이 보관합니다. 실패하거나 취소하면 기록은 그대로 유지됩니다.

회의를 열면 최신 요약이 표시됩니다. 요약이 두 개 이상이면 **요약** 탭의 **요약 기록**에서 이전 버전을 선택할 수 있습니다. **더보기 > 요약 복사**는 선택한 버전의 본문만 복사합니다. 기존 회의록에 남아 있던 요약은 처음 다시 요약할 때 **기존 요약**으로 보관합니다.

**설정 > 프롬프트**에서 기본 프롬프트를 편집하거나 회의 유형별로 추가할 수 있습니다. 기본 프롬프트는 핵심 요약, 결정 사항, 액션 아이템을 한국어로 정리하도록 요청합니다.

**Custom CLI**를 선택하면 Note가 명령 템플릿을 `/bin/zsh`로 실행합니다. `{prompt}`는 프롬프트, `{transcript_file}`은 임시 전사 파일 경로입니다. 전사 원문은 표준 입력으로도 전달되며 표준 출력이 요약 본문으로 저장됩니다. 앱 샌드박스가 꺼져 있으므로 신뢰하는 명령만 사용하세요.

## 업데이트하기

녹음과 전사 저장, 진행 중인 요약이 끝나면 다음 명령으로 새 릴리즈를 빌드하고 `/Applications/Note.app`을 교체한 뒤 다시 엽니다. 처음 설치할 때 소스를 다른 폴더에 내려받았다면 아래의 `~/meet-note`를 해당 경로로 바꿉니다.

```sh
cd ~/meet-note && git pull --ff-only && ./scripts/install-app.sh
```

`install-app.sh`는 먼저 `./scripts/bundle-app.sh`로 Release 앱을 빌드하고 서명을 검증합니다. 빌드에 실패하면 기존 설치본과 실행 중인 앱을 건드리지 않습니다. 성공하면 실행 중인 Release Note의 정상 종료를 기다린 뒤 `/Applications/Note.app`을 교체하고 다시 엽니다. 교체를 마친 뒤 앱을 열지 않으려면 `--no-open`을 붙입니다.

- **응용 프로그램 폴더에 쓰기 권한이 없는 경우**에는 `./scripts/bundle-app.sh`만 실행한 뒤 `open -R ~/meet-note/build/Note.app`으로 새 앱을 찾습니다. 메뉴 막대에서 **Note 종료**를 선택하고 Finder에서 **응용 프로그램** 폴더로 복사해 기존 Note를 **대치**합니다.
- **빌드 폴더에서 실행하는 경우**에는 `./scripts/bundle-app.sh && open ~/meet-note/build/Note.app`으로 새 앱을 엽니다.

앱을 교체해도 설정 파일(`~/.config/note/config.json`)과 회의록 저장 폴더는 그대로 유지됩니다.

## 문제 해결

| 증상 | 확인할 내용 |
| --- | --- |
| `xcodebuild`가 Xcode를 찾지 못함 | `xcode-select -p`가 `/Library/Developer/CommandLineTools`를 가리키면 [Xcode 설정](https://developer.apple.com/documentation/xcode/configuring-command-line-tools-settings)의 **Locations > Command Line Tools**에서 설치한 Xcode를 선택합니다. `xcodebuild -version`으로 버전을 확인하고 다시 빌드합니다. |
| `linked macOS SDK` 오류 | `xcrun --sdk macosx --show-sdk-version`으로 현재 SDK를 확인합니다. Xcode의 추가 구성요소 설치를 마친 뒤 `./scripts/bundle-app.sh`를 다시 실행합니다. |
| Hex가 **미설치**로 표시됨 | 터미널에서 `command -v hex`를 실행합니다. 출력된 경로를 **설정 > 일반 > Hex 실행 파일 경로**에 입력하고 **적용**을 누릅니다. 출력이 없고 Hex를 응용 프로그램 폴더에 설치했다면 `/Applications/Hex.app/Contents/MacOS/hex`를 지정합니다. |
| **Hex 미실행**이 표시됨 | **설정 > 일반**에서 **Hex 열기**를 누릅니다. Hex가 실행되면 **상태 새로고침**을 눌러 **연결됨**을 확인합니다. |
| 이전 회의가 보이지 않음 | 사이드바 검색어를 지웁니다. **설정 > 일반**에서 **폴더 선택...**을 눌러 기존 `.md` 파일이 있는 폴더를 직접 선택합니다. |

## 앱 삭제와 설정 초기화

먼저 **설정 > 일반**에서 회의록 저장 폴더를 확인합니다. 녹음, 저장, 요약이 끝나면 메뉴 막대에서 **Note 종료**를 선택합니다. Xcode에서 실행한 Note도 종료합니다.

- **앱만 삭제하려면** Finder에서 사용하던 `Note.app`을 휴지통으로 옮깁니다. 설정과 회의록, Hex는 그대로 남습니다.
- **설정만 초기화하려면** Finder의 **이동 > 폴더로 이동**에서 `~/.config/note`를 엽니다. `config.json`의 이름을 `config.previous.json`처럼 사용하지 않는 이름으로 바꾸고 Note를 다시 엽니다. 설정 파일이 없으면 Note는 기본값을 사용합니다. 기존 설정 파일을 읽지 못하면 자동 요약을 끄고 오류를 표시합니다. 이때 설정을 변경하면 기존 파일이 대체되므로 먼저 파일 내용을 확인하세요.
- **이전 설정을 복원하려면** Note를 종료합니다. 새로 생긴 `config.json`이 있으면 다른 이름으로 바꿉니다. 보관한 파일의 이름을 `config.json`으로 되돌리고 Note를 엽니다.

초기화하면 **자동 요약이 다시 켜지고** 기본 요약기는 `agy`로 바뀝니다. 회의록 저장 폴더도 `~/Documents/MeetingNotes`로 돌아갑니다. 기존 회의록은 원래 폴더에 남으므로 다음 녹음 전에 저장 폴더와 자동 요약 설정을 확인하세요.

## 개발과 테스트

`open Note.xcodeproj`로 프로젝트를 열고 `Note` 스킴을 실행합니다. Debug와 Release는 번들 ID가 다르지만 일반 실행 시 설정 파일(`~/.config/note/config.json`)과 회의록 폴더를 공유합니다.

```sh
# NoteCore 단위 테스트
swift test

# 앱 단위 테스트와 임시 회의록을 사용하는 UI 테스트
xcodebuild test -project Note.xcodeproj -scheme Note -destination 'platform=macOS'
```

화면과 앱 상태는 [NoteApp](Sources/NoteApp/), 녹음, 저장, 요약 로직은 [NoteCore](Sources/NoteCore/)에 있습니다. 코드 작성과 기여 절차는 [기여 가이드](AGENTS.md)를 참고하세요.

## 라이선스

[MIT License](LICENSE)

Copyright (c) 2026 sangwoo-kr
