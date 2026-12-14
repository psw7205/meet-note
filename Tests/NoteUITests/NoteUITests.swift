import XCTest

final class NoteUITests: XCTestCase {
    @MainActor
    private func bodyContains(_ text: String, in window: XCUIElement) -> XCUIElement {
        window.textViews.matching(NSPredicate(format: "identifier == 'meeting.body' AND value CONTAINS %@", text)).firstMatch
    }

    @MainActor
    func testSummaryHistoryOpensLatestAndSwitchesVersions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.md")
        let original = """
        # 회의
        ## 요약
        <!-- note:summary:start -->
        ### 2026-12-15T10:00:00+09:00 | codex | 결정 사항 <!-- note:version -->

        최신 일정
        <!-- note:summary:end -->

        <!-- note:summary:start -->
        ### 기존 요약 | agy <!-- note:version -->

        이전 일정
        <!-- note:summary:end -->
        ## 전사 원문
        [00:01] You: 전사 내용
        """
        try original.write(to: file, atomically: true, encoding: .utf8)
        let app = XCUIApplication()
        app.launchEnvironment["NOTE_TEST_DIRECTORY"] = directory.path
        app.launchArguments = ["-AppleLanguages", "(ko)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows["main"]
        XCTAssertTrue(bodyContains("최신 일정", in: window).waitForExistence(timeout: 8))
        XCTAssertFalse(bodyContains("이전 일정", in: window).exists)
        app.activate()
        window.menuButtons["summary.history"].click()
        app.menuItems["버전 1 - 기존 요약 / agy"].click()
        XCTAssertTrue(bodyContains("이전 일정", in: window).waitForExistence(timeout: 3))
        XCTAssertFalse(bodyContains("최신 일정", in: window).exists)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)

        let next = """
        <!-- note:summary:start -->
        ### 2026-12-15T10:10:00+09:00 | claude | 기본 <!-- note:version -->

        변경된 일정
        <!-- note:summary:end -->
        """
        try original.replacingOccurrences(of: "## 요약\n", with: "## 요약\n\(next)\n\n")
            .write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(bodyContains("변경된 일정", in: window).waitForExistence(timeout: 5))
    }

    @MainActor
    func testSidebarAndFindInCurrentMeeting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "# 회의\n## 요약\n207 일정\n207 담당자\n## 전사 원문\n[00:00] You: 전사 내용"
            .write(to: directory.appendingPathComponent("meeting.md"), atomically: true, encoding: .utf8)

        let app = XCUIApplication()
        app.launchEnvironment["NOTE_TEST_DIRECTORY"] = directory.path
        app.launchArguments = ["-AppleLanguages", "(ko)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows["main"]
        XCTAssertTrue(bodyContains("207 일정", in: window).waitForExistence(timeout: 8))
        app.activate()
        let search = window.searchFields.firstMatch
        let showSidebar = window.toolbars.buttons["사이드바 보기"]
        if showSidebar.exists { showSidebar.click() }
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertTrue(window.toolbars.buttons["recording.toggle"].exists)
        window.toolbars.buttons["사이드바 가리기"].click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.toolbars.buttons["recording.toggle"].exists)

        window.toolbars.buttons["본문에서 찾기"].click()
        let find = window.textFields["meeting.find"]
        XCTAssertTrue(find.waitForExistence(timeout: 3))
        find.typeText("207")
        XCTAssertTrue(window.staticTexts["1/2"].waitForExistence(timeout: 3))
        window.buttons["다음 결과"].click()
        XCTAssertTrue(window.staticTexts["2/2"].waitForExistence(timeout: 3))
        find.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(find.waitForNonExistence(timeout: 3))
        showSidebar.click()
        XCTAssertTrue(search.waitForExistence(timeout: 3))
    }
}
