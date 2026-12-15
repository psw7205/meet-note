# Repository Guidelines

Note는 macOS 27 이상에서 Hex로 회의를 녹음하고 전사와 요약을 Markdown 파일로 저장하는 Swift 6 앱이다.

## 프로젝트 구조

- `Sources/NoteApp/`에서 SwiftUI 화면은 `Views/`에, 화면 상태와 회의 목록은 `Models/`에 둔다. 색상과 이미지 등은 `Resources/Assets.xcassets`에서 관리한다.
- `Sources/NoteCore/`는 `Package.swift`가 정의하는 로컬 Swift 패키지다. Hex 연동은 `Hex/`, 녹음 상태는 `State/`, Markdown 읽기와 쓰기는 `Notes/`, 요약은 `Summary/`에서 처리한다. 외부 CLI를 호출할 때는 `Process/`의 `CommandRunner`를 재사용한다.

## 로컬 실행과 빌드

저장소 루트에서 다음 명령을 실행한다.

- `open Note.xcodeproj`로 Xcode를 열고 `Note` 스킴에서 Run을 선택한다. 녹음을 확인하려면 Hex를 실행하고, 요약을 확인하려면 앱 설정에서 사용할 CLI를 선택한다.
- `./scripts/bundle-app.sh`는 Release 앱을 빌드하고 연결된 macOS SDK와 코드 서명을 검증한 뒤 기존 `build/Note.app`을 교체한다.
- `./scripts/install-app.sh`는 `bundle-app.sh` 실행에 성공하면 실행 중인 Release Note(`com.note.meetingnotes`)의 정상 종료를 기다린 뒤 `/Applications/Note.app`을 교체하고 다시 연다. `--no-open`으로 재실행을 생략할 수 있다.

Debug와 Release는 일반 실행 시 설정과 회의 폴더를 공유한다. 파일 변경을 수동으로 검증할 때는 임시 폴더를 사용한다.

## Swift 작성 규칙

공백 4칸으로 들여쓴다. 타입은 `UpperCamelCase`, 함수와 프로퍼티는 `lowerCamelCase`로 작성한다. 주요 타입과 파일 이름을 맞춘다. 예를 들어 `MeetingReader`는 `MeetingReader.swift`에 둔다. 화면 상태를 변경하는 코드는 `AppState`처럼 `@MainActor`로 격리한다. 별도 포매터나 린터 설정은 없다.

## 테스트

변경과 관련된 검증만 실행한다. 기본 검증은 사용자의 Mac 화면과 입력을 방해하지 않아야 한다.

- 문서만 바꾸면 현재 코드와 설정을 대조하고 `git diff --check`로 확인한다.
- 코어는 `swift test`로 검증한다. 앱과 테스트의 컴파일만 확인할 때는 `xcodebuild build-for-testing -project Note.xcodeproj -scheme Note -destination 'platform=macOS'`를 사용한다.
- 실제 창을 열거나 조작하는 테스트, 포커스를 바꾸거나 마우스와 키보드를 사용하는 자동화는 실행 전에 목적과 화면에 미칠 영향을 알리고 사용자 동의를 받는다. 동의한 범위에서 필요한 테스트만 실행한다.
- `NoteAppTests`는 Note 앱을 실행하며 사이드바와 창 크기를 바꾸는 테스트를 포함한다. `NoteUITests`만 제외해도 화면에 영향을 줄 수 있다. 두 타깃을 모두 실행하는 `xcodebuild test -project Note.xcodeproj -scheme Note -destination 'platform=macOS'`는 전체 실행에 동의한 경우에만 사용한다.

코어와 앱 단위 테스트는 Swift Testing을 사용한다. 파일 이름은 `<Type>Tests.swift`로 짓고 `@Test func failedStopKeepsLiveSessionUntilRetry()`처럼 기대 동작을 명시한다. Hex 응답 예시는 `Tests/NoteCoreTests/Fixtures/`에 JSON으로 둔다. UI 테스트는 XCTest의 `test...` 메서드로 작성하고 `NOTE_TEST_DIRECTORY`에 임시 회의 폴더 경로를 지정한다. 커버리지 하한은 없다. 버그를 수정할 때는 해당 증상을 재현하는 회귀 테스트를 추가한다.

## 커밋과 풀 리퀘스트

커밋 제목은 `feat:`, `fix:`, `refactor:`, `chore:` 뒤에 영어 명령형으로 작성한다. 예를 들어 `fix: preserve transcript when updating summary`처럼 변경 효과를 밝힌다.

PR에는 변경 이유와 실행한 테스트 명령 및 결과를 적는 것을 권장한다. 관련 이슈가 있으면 연결하고, 화면 변경에는 실제 회의 내용이 드러나지 않는 스크린샷을 첨부한다.
