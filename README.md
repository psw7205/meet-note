# Note

Note는 macOS에서 Hex로 회의를 녹음하고 전사와 요약을 Markdown으로 저장한다. 녹음하려면 Hex를 실행하고, 요약하려면 설정에서 사용할 CLI를 선택한다. 저장 위치와 프롬프트는 설정 창에서 관리한다.

## 개발

Xcode에서 `Note.xcodeproj`를 열고 `Note` 스킴을 실행한다. 앱은 macOS 15 이상을 지원하며 Xcode가 선택한 macOS SDK로 빌드한다. Debug와 Release의 번들 ID는 별도다. 일반 실행에서는 같은 설정과 회의 폴더를 사용한다.

- `Sources/NoteApp`은 창, 메뉴 막대, 설정과 화면 상태를 관리한다.
- `Sources/NoteCore`는 로컬 Swift 패키지다. 녹음, 요약, 파일 저장, 외부 CLI 실행을 담당한다.
- `swift test`로 코어 테스트를 실행한다.
- `xcodebuild test -project Note.xcodeproj -scheme Note -destination 'platform=macOS'`로 앱 단위 테스트와 UI 테스트를 실행한다. UI 테스트는 임시 회의록을 사용한다.

## 로컬 빌드

`./scripts/bundle-app.sh`는 Xcode의 Release 빌드에서 SDK와 서명을 검증하고 `build/Note.app`에 복사한다. 외부 CLI 실행을 위해 앱 샌드박스를 사용하지 않으며, 로컬 실행용 서명을 사용한다. 응용 프로그램 폴더에 설치할 때는 녹음을 마치고 앱을 종료한 뒤 번들 전체를 교체한다.
