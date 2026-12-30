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
        // The sheet and its keyboard are still going away.
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        sleep(1)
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
        // Return closes the field, and the sheet opens it again: a slow Mac takes a moment for it, and what is typed meanwhile
        // is lost. (The iPhone's number pad has no Return; only another keyboard gets here.)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        let field = app.textFields.firstMatch
        for _ in 1...3 where field.value as? String != "99" {
            sleep(2)
            let typed = (field.value as? String).map { $0 == "Page number" ? 0 : $0.count } ?? 0
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed) + "99")
            sleep(1)
        }
        XCTAssertEqual(field.value as? String, "99")
        tap("Go")
        let refusal = app.staticTexts["There is no page 99. Enter a number from 1 to 4."].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 20), "It says \(app.staticTexts.allElementsBoundByIndex.map(\.label))")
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

    /// What can be done with a document is in a button on its card, not only behind press and hold.
    @MainActor func testEveryDocumentHasAMenuButton() {
        tap("Documents")
        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Welcome to PDFoundry'")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        for title in ["Open", "Rename", "Duplicate", "Merge with Others", "Share", "Delete"] {
            XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 5), "\(title) is missing")
        }
        XCTAssertTrue(app.buttons["Pin"].firstMatch.exists || app.buttons["Unpin"].firstMatch.exists)
    }

    /// The questions before something is lost stand in the middle of the screen, clear of the bars, and can be cancelled.
    @MainActor func testQuestionsAreInTheMiddle() {
        // Deleting pages.
        tap("Pages")
        tap("Page 2")
        tap("Delete")
        answer("Cancel")
        tap("Done")
        // Deleting a document.
        tap("Documents")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Welcome to PDFoundry'")).firstMatch.tap()
        tap("Delete")
        answer("Cancel")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Welcome to PDFoundry'")).firstMatch.exists)
    }

    /// Answers the question on screen, which has to be in the middle and to offer Cancel.
    @MainActor private func answer(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let question = app.alerts.firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 10), "No question in the middle of the screen", file: file, line: line)
        // It is still growing for a moment.
        sleep(1)
        let screen = app.windows.firstMatch.frame
        XCTAssertLessThan(abs(question.frame.midY - screen.midY), screen.height * 0.15, file: file, line: line)
        XCTAssertTrue(question.buttons["Cancel"].firstMatch.exists, file: file, line: line)
        question.buttons[title].firstMatch.tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 10), file: file, line: line)
    }

    /// The sample has a signature field and links to try.
    @MainActor func testSignatureFieldAndLinkOfTheSample() {
        goToPage(3)
        let window = app.windows.firstMatch
        let field = app.staticTexts["A signature field: tap it to sign."].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        // Below its label, on the box.
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: field.frame.midX, dy: field.frame.maxY + 25)).tap()
        XCTAssertTrue(app.buttons["Use Signature"].firstMatch.waitForExistence(timeout: 10) || app.staticTexts["Signatures"].firstMatch.exists)
        tap("Cancel")
        let link = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Go to the first page'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        for _ in 0..<3 where link.frame.minY > window.frame.height * 0.75 { window.swipeUp(velocity: .slow) }
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["Page 1 of 4"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Boxes on several pages: the pages are counted while they are made, and what was asked for comes after that.
    @MainActor func testRedactingSeveralPages() {
        let window = app.windows.firstMatch
        func box(onPage number: Int) {
            goToPage(number)
            // The last page can't come up to the top: higher up, the box began in the gap above it on a large iPhone.
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.38))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.46)))
            // Tapping on at once sometimes leaves the test waiting a minute for an animation to end.
            sleep(1)
        }
        // On a copy, which is deleted at the end: the other tests need the sample's text.
        let copy = "Welcome to PDFoundry copy"
        tap("Documents")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Welcome to PDFoundry'")).firstMatch.tap()
        tap("Duplicate")
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", copy))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
        let count = cards.count
        cards.firstMatch.tap()

        tap("Markup")
        tap("Redact")
        for number in 1...4 { box(onPage: number) }
        tap("Apply (4)")
        sleep(1)
        app.alerts.buttons["Apply"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Redacting page'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Apply (4)"].firstMatch.waitForNonExistence(timeout: 30))
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        tap("Undo")
        XCTAssertFalse(app.buttons["Undo"].firstMatch.isEnabled, "All pages are one step")

        // Back, with boxes on two pages: Apply makes them and then closes the document.
        for number in 1...2 { box(onPage: number) }
        XCTAssertTrue(app.buttons["Apply (2)"].firstMatch.waitForExistence(timeout: 10))
        tap("Back")
        sleep(1)
        app.alerts.buttons["Apply"].firstMatch.tap()
        let actions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Actions for \(copy)")).firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 30))
        actions.tap()
        tap("Delete")
        answer("Delete")
        wait(for: [expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { cards.count == count - 1 } }, evaluatedWith: nil)], timeout: 10)
    }

    /// The QUICK TEST of the review notes, in its order. A step that names a button which isn't there fails here first.
    @MainActor func testTheReviewNotesStepByStep() {
        let window = app.windows.firstMatch
        func point(_ element: XCUIElement, _ dx: CGFloat, _ dy: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: element.frame.minX + dx, dy: element.frame.midY + dy))
        }
        func text(_ start: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
        }
        // 1. Make Searchable, then search, then close the search. Not on GitHub:
        // its slow Macs time out reading the screen while the search is open.
        if ProcessInfo.processInfo.environment["CI"] == nil {
            tap("More")
            tap("Make Searchable")
            tap("Start")
            XCTAssertTrue(app.staticTexts["Text was added to 1 page."].firstMatch.waitForExistence(timeout: 30))
            tap("Done")
            tap("Search")
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10) || app.keyboards.firstMatch.waitForExistence(timeout: 10))
            app.typeText("lighthouse")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 of 1'")).firstMatch.waitForExistence(timeout: 10)
                || app.buttons["Next Result"].firstMatch.isEnabled)
            tap("Close")
        }

        // 2. Page 2: highlight, then redact.
        goToPage(2)
        tap("Markup")
        tap("Highlight")
        tap("Yellow")
        let sentence = text("Tap Markup, then Highlight")
        XCTAssertTrue(sentence.waitForExistence(timeout: 10))
        point(sentence, 5, 0).press(forDuration: 0.05, thenDragTo: point(sentence, 200, 0))
        tap("Done")
        tap("Redact")
        let number = text("Made-up account number")
        XCTAssertTrue(number.waitForExistence(timeout: 10))
        point(number, -5, -12).press(forDuration: 0.05, thenDragTo: point(number, 200, 12))
        tap("Apply (1)")
        sleep(1)
        app.alerts.buttons["Apply"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Apply (1)"].firstMatch.waitForNonExistence(timeout: 10))
        tap("Done")

        // 3. Page 3: fill in, sign, follow a link.
        goToPage(3)
        // The box to tick, not a text field: the test can't type into PDFKit's field editor.
        let box = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'I have tried the form' AND value == '0'")).firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'I have tried the form' AND value == '1'")).firstMatch
            .waitForExistence(timeout: 10))
        tap("Fill & Sign")
        tap("Signature")
        let line = app.staticTexts["Sign above the line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        sleep(1)
        point(line, -20, -70).press(forDuration: 0.05, thenDragTo: point(line, 110, -40))
        tap("Use Signature")
        tap("Place")
        XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 10))
        tap("Done")
        let link = app.links["Go to the first page"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.buttons["Page 1 of 4"].firstMatch.waitForExistence(timeout: 10))

        // 4. Duplicate the sample, then merge.
        tap("Documents")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for Welcome to PDFoundry'")).firstMatch.tap()
        tap("Duplicate")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Welcome to PDFoundry copy'")).firstMatch.waitForExistence(timeout: 10))
        tap("Tools")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Merge PDFs'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Open from Files"].firstMatch.waitForExistence(timeout: 10))
    }
}
