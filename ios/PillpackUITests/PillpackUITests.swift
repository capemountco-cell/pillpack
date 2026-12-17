import XCTest

final class PillpackUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ args: [String] = ["-uitest", "-seed"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    func testTabsNavigate() {
        let app = launch()
        for tab in ["meds", "journal", "insights", "profile", "today"] {
            let b = app.buttons["tab.\(tab)"]
            XCTAssertTrue(b.waitForExistence(timeout: 10), "missing tab \(tab)")
            b.tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["dose.Sertraline"].waitForExistence(timeout: 5))
    }

    func testMarkDoseTakenAndUndo() {
        let app = launch()
        let take = app.buttons["take.Sertraline"]
        XCTAssertTrue(take.waitForExistence(timeout: 10))
        take.tap()
        let undo = app.buttons["toast.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(app.buttons["take.Sertraline"].waitForExistence(timeout: 5))
    }

    func testAddMedicationManually() {
        let app = launch()
        app.buttons["addButton"].tap()
        let addMed = app.buttons["add.medication"]
        XCTAssertTrue(addMed.waitForExistence(timeout: 5))
        addMed.tap()
        let search = app.textFields["add.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Testamol")
        dismissKeyboard(app)
        let manual = app.buttons["add.manual"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        scrollIntoView(manual, in: app)
        manual.tap()

        let review = app.buttons["add.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5), "Details step did not open\n\(app.debugDescription)")
        dismissKeyboard(app)
        scrollIntoView(review, in: app)
        XCTAssertTrue(review.isEnabled, "Review is disabled: draft not valid\n\(app.debugDescription)")
        review.tap()

        let confirm = app.descendants(matching: .any)["review.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), "Confirm step did not open\n\(app.debugDescription)")
        scrollIntoView(confirm, in: app)
        let toggle = app.switches["review.confirm"].exists ? app.switches["review.confirm"] : confirm
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let save = app.buttons["review.save"]
        if !save.isEnabled { toggle.tap() }
        XCTAssertTrue(save.isEnabled, "Save still disabled after confirming\n\(app.debugDescription)")
        save.tap()

        let medsTab = app.buttons["tab.meds"]
        XCTAssertTrue(medsTab.waitForExistence(timeout: 8))
        medsTab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["med.Testamol"].waitForExistence(timeout: 8) || app.staticTexts["Testamol"].exists,
                      "Saved medication not listed\n\(app.debugDescription)")
    }

    private func dismissKeyboard(_ app: XCUIApplication) {
        guard app.keyboards.count > 0 else { return }
        for label in ["Return", "return", "Done", "Search", "search"] where app.keyboards.buttons[label].exists {
            app.keyboards.buttons[label].tap()
            return
        }
    }

    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        var tries = 0
        while !element.isHittable && tries < 5 {
            app.swipeUp()
            tries += 1
        }
    }

    func testJournalCheckIn() {
        let app = launch()
        app.buttons["addButton"].tap()
        let j = app.buttons["add.journal"]
        XCTAssertTrue(j.waitForExistence(timeout: 5))
        j.tap()
        let mood = app.buttons["journal.mood.4"]
        XCTAssertTrue(mood.waitForExistence(timeout: 5))
        mood.tap()
        app.buttons["journal.save"].tap()
        app.buttons["tab.journal"].tap()
        XCTAssertTrue(app.navigationBars["Journal"].waitForExistence(timeout: 5))
    }

    func testOnboardingCompletes() {
        let app = launch(["-uitest", "-onboarding"])
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap(); next.tap(); next.tap()
        XCTAssertTrue(app.buttons["tab.today"].waitForExistence(timeout: 10))
    }
}
