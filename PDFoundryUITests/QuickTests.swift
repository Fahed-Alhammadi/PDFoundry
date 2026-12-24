import XCTest

/// What the review notes for the App Store tell a person to try (QUICK TEST in AppStore/listing-en-US.md), done with real
/// taps on the sample document. The unit tests call the model and can't see a button that doesn't react.
final class QuickTests: XCTestCase {
    @MainActor private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        let sample = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Welcome to PDFoundry'")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 20))
        sample.tap()
        XCTAssertTrue(app.buttons["Markup"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor private func tap(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "\(title) is missing", file: file, line: line)
        button.tap()
    }

    @MainActor private func goToPage(_ number: Int) {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Page '")).firstMatch.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("\(number)")
        tap("Go")
        XCTAssertTrue(app.buttons["Page \(number) of 4"].firstMatch.waitForExistence(timeout: 10))
    }

    /// The sheet is only as high as its field and the line under it, which the keyboard doesn't cover.
    @MainActor func testGoToPageIsSmallAndShowsItsText() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Page '")).firstMatch.tap()
        let range = app.staticTexts["1 to 4"].firstMatch
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        let screen = app.windows.firstMatch.frame, keyboard = app.keyboards.firstMatch.frame
        XCTAssertLessThanOrEqual(range.frame.maxY, keyboard.minY)
        XCTAssertGreaterThan(app.buttons["Cancel"].firstMatch.frame.minY, screen.height * 0.3)
        // Return on an empty field, as with the Go key of a full keyboard.
        app.textFields.firstMatch.typeText("\n")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'There is no page'")).firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(range.exists)
        app.textFields.firstMatch.typeText("99")
        tap("Go")
        let refusal = app.staticTexts["There is no page 99. Enter a number from 1 to 4."].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(refusal.frame.maxY, keyboard.minY)
    }

    /// The menus of the tool bar lie over the bar, which once kept their taps.
    @MainActor func testMenusOfTheToolBarReact() {
        tap("Markup")
        tap("Shapes")
        tap("Rectangle")
        XCTAssertTrue(app.buttons["Ellipse"].firstMatch.waitForNonExistence(timeout: 5), "The Shapes menu ignored a tap")
    }

    /// Every part of a choice reacts, also where the menu covers Done or Undo.
    @MainActor func testMenusReactOverTheRoundButtons() {
        for (tool, choice, x) in [("Highlight", "Green", 0.12), ("Shapes", "Arrow", 0.8)] {
            tap("Markup")
            tap(tool)
            let button = app.buttons[choice].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
            XCTAssertTrue(button.waitForNonExistence(timeout: 5), "\(tool): \(choice) ignored a tap")
            app.terminate()
            app.launch()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Welcome to PDFoundry'")).firstMatch.tap()
        }
    }

    @MainActor func testHighlightByDragging() {
        goToPage(2)
        tap("Markup")
        tap("Highlight")
        tap("Yellow")
        XCTAssertTrue(app.buttons["Pink"].firstMatch.waitForNonExistence(timeout: 5), "The Highlight menu ignored a tap")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.19))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.30)))
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: undo)], timeout: 10)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
