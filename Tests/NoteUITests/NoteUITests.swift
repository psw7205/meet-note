import XCTest

final class NoteUITests: XCTestCase {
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
        XCTAssertTrue(window.staticTexts["207 일정"].waitForExistence(timeout: 8))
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
