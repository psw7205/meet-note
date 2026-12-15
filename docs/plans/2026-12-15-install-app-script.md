# 로컬 Release 설치 스크립트

기준 커밋은 c49a9b5다.

## 문제와 방향

- `scripts/bundle-app.sh:17-20`은 `build/Note.app`만 갱신하고 `/Applications/Note.app`은 교체하지 않는다. `ditto`가 증분 빌드된 상위 `.app` 디렉토리 mtime을 그대로 복사해 Finder나 `ls`에서 갱신 시점이 예전 날짜로 보이는 혼동도 생긴다.
- 수동으로 `osascript -e 'quit app "Note"'` 직후 교체하고 `open /Applications/Note.app`을 실행하면 종료 이벤트가 비동기라 기존 프로세스 종료 전에 LaunchServices가 대상을 찾지 못해 `-600 (procNotFound)` 오류가 날 수 있다.
- `scripts/bundle-app.sh`는 순수 빌드와 서명 검증 역할로 유지하고, `build/Note.app` 복사 직후 `touch`와 복사본 서명 검증을 추가한다.
- 새 `scripts/install-app.sh`가 `./scripts/bundle-app.sh` 성공 후에만 실행 중인 Release 앱(`com.note.meetingnotes`)의 정상 종료를 기다리고, 대상 폴더 내부 임시 경로에서 `ditto`와 `codesign` 검증을 마친 뒤 교체하고 재실행한다.

## 범위와 성공 조건

- 빌드나 SDK·서명 검증, 대상 폴더 권한 확인에 실패하면 기존 설치본과 실행 중인 앱을 건드리지 않는다.
- 실행 중인 Release 인스턴스만 정상 종료를 요청하고 완전히 종료될 때까지 제한 시간 내 대기한다. 강제 종료(`kill -9`)는 하지 않으며 Debug 인스턴스(`com.note.meetingnotes.debug`)는 건드리지 않는다.
- 같은 볼륨 임시 경로로 복사·서명 검증 후 교체하고 실패 시 기존 앱을 복구한다. `--no-open`으로 재실행을 생략할 수 있다.
- 자동 원격 배포, 공증(notarization), GitHub Release 업로드는 제외한다.

## 순서

1. `scripts/bundle-app.sh`에 `build/Note.app` 타임스탬프 갱신과 복사본 서명 검증을 추가한다.
2. `scripts/install-app.sh`를 작성하고 실행 권한을 부여한다. -> verify: `bash -n scripts/bundle-app.sh scripts/install-app.sh` -> 문법 오류가 없다.
3. 임시 `NOTE_INSTALL_DIR`에서 신규 설치, 기존 번들 교체, 권한 거부, 잘못된 인자 실패 경로를 `--no-open`으로 검증한다. -> verify: `NOTE_INSTALL_DIR=<tmp> ./scripts/install-app.sh --no-open` -> `Note.app`이 복사되고 서명 검증을 통과하며 실행 파일 해시가 `build/Note.app`과 일치한다.
4. `README.md`와 `AGENTS.md`에 설치·업데이트 스크립트 사용법을 반영한다.
5. `git diff --check`와 변경 범위를 확인한 뒤 관련 파일만 로컬에 커밋한다.
