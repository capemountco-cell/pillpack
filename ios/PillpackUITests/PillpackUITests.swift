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
        app.buttons["add.manual"].tap()
        let review = app.buttons["add.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        let confirm = app.switches["review.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        // Toggles in Lists need a tap on the switch itself.
        confirm.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.buttons["review.save"].tap()
        app.buttons["tab.meds"].tap()
        XCTAssertTrue(app.buttons["med.Testamol"].waitForExistence(timeout: 5) || app.staticTexts["Testamol"].waitForExistence(timeout: 2))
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
