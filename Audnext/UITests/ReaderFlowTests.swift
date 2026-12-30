#if AUDNEXT_SCREENSHOTS && DEBUG && targetEnvironment(simulator)
import XCTest

/// Exercise real SwiftUI hit testing and gestures against the same isolated
/// sample library as the layout checks. No saved account or server is used.
final class ReaderFlowTests: XCTestCase {
  @MainActor private func launch(_ screen: String) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["AUDNEXT_SCREEN"] = screen
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    return app
  }

  @MainActor private func wait(_ element: XCUIElement, for predicate: String) {
    let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
    wait(for: [condition], timeout: 12)
  }

  @MainActor private func record(_ app: XCUIApplication, _ name: String) {
    let scene = XCTAttachment(screenshot: app.screenshot())
    scene.name = name
    scene.lifetime = .deleteOnSuccess
    add(scene)
  }

  @MainActor func testSwipePreviewsAndOpenTheOriginalAlbum() {
    let app = launch("home")
    let first = app.buttons["查看专辑，海风来信"].firstMatch
    let second = app.buttons["查看专辑，时间的山谷"].firstMatch
    wait(first, for: "hittable == true")
    let height = first.frame.midY / app.frame.height
    let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: height))
    let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: height))
    right.press(forDuration: 0.06, thenDragTo: left)
    wait(second, for: "hittable == true")
    XCTAssertFalse(app.buttons["取消播放准备"].exists)
    left.press(forDuration: 0.06, thenDragTo: right)
    wait(first, for: "hittable == true")
    first.tap()
    XCTAssertTrue(app.navigationBars["专辑详情"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["已收藏"].exists || app.buttons["取消整书收藏"].waitForExistence(timeout: 8))
  }

  @MainActor func testOfflineChapterSearchStaysReadOnly() {
    let app = launch("cached-album")
    let search = app.buttons["搜索章节"].firstMatch
    XCTAssertTrue(app.buttons["重试"].waitForExistence(timeout: 12))
    if !search.isHittable { app.swipeUp() }
    wait(search, for: "hittable == true")
    search.tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText("2")
    XCTAssertTrue(app.staticTexts["找到 1 集"].waitForExistence(timeout: 8))
    record(app, "cached-search")
    let results = app.descendants(matching: .any)
    XCTAssertTrue(results["search.cached.chapter.2"].waitForExistence(timeout: 8))
    wait(results["search.cached.chapter.1"].firstMatch, for: "exists == false")
    XCTAssertFalse(results["search.cached.chapter.3"].exists)
    XCTAssertFalse(app.buttons["search.play.chapter.2"].exists)
    XCTAssertFalse(app.buttons["album.play.chapter.2"].exists)
  }

  @MainActor func testPauseAndCancelPreparation() {
    let app = launch("preparing")
    let cancel = app.buttons["取消播放准备"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 12))
    let bookmark = app.buttons["书签"].firstMatch
    XCTAssertTrue(bookmark.exists)
    XCTAssertFalse(bookmark.isEnabled)
    XCTAssertFalse(app.buttons["前进 15 秒"].firstMatch.isEnabled)
    app.buttons["暂停"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["已暂停"].waitForExistence(timeout: 8))
    cancel.tap()
    XCTAssertTrue(app.buttons["打开书架"].waitForExistence(timeout: 8))
    XCTAssertFalse(cancel.exists)
  }

  @MainActor func testHistorySwipeInBothDirections() {
    let app = launch("history")
    let tabs = app.segmentedControls.firstMatch
    let unfinished = tabs.buttons["未听完"]
    let finished = tabs.buttons["已听完"]
    XCTAssertTrue(unfinished.waitForExistence(timeout: 12))
    XCTAssertTrue(unfinished.isSelected)
    let readingList = app.staticTexts["本页 7 本"]
    let finishedList = app.staticTexts["本页 5 本"]
    let readingBook = app.buttons["播放 海风来信"].firstMatch
    let finishedBook = app.buttons["播放 沉睡的港口"].firstMatch
    XCTAssertTrue(readingList.waitForExistence(timeout: 12))
    wait(readingBook, for: "hittable == true")
    let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.5))
    let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.83, dy: 0.5))
    right.press(forDuration: 0.06, thenDragTo: left)
    record(app, "finished-after-swipe")
    XCTAssertTrue(finishedList.waitForExistence(timeout: 12))
    wait(finishedBook, for: "hittable == true")
    XCTAssertTrue(finished.isSelected)
    XCTAssertFalse(readingList.exists)
    XCTAssertFalse(readingBook.exists && readingBook.isHittable)
    left.press(forDuration: 0.06, thenDragTo: right)
    record(app, "unfinished-after-swipe")
    XCTAssertTrue(readingList.waitForExistence(timeout: 12))
    wait(readingBook, for: "hittable == true")
    XCTAssertTrue(unfinished.isSelected)
    XCTAssertFalse(finishedList.exists)
    XCTAssertFalse(finishedBook.exists && finishedBook.isHittable)
  }
}
#endif
