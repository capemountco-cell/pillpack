import XCTest
@testable import PillpackKit

final class LabelParserTests: XCTestCase {
    func testTypicalPharmacyLabel() {
        let text = """
        CVS pharmacy
        RX# 4829173  DR. JANE SMITH
        SERTRALINE HCL 50 MG TABLET
        TAKE ONE TABLET BY MOUTH ONCE DAILY
        QTY: 30   2 REFILLS
        """
        let r = LabelTextParser.parse(text)
        XCTAssertEqual(r.name, "Sertraline Hcl")
        XCTAssertEqual(r.strength, 50)
        XCTAssertEqual(r.strengthUnit, "mg")
        XCTAssertEqual(r.doseAmount, 1)
        XCTAssertEqual(r.timesPerDay, 1)
        XCTAssertEqual(r.rxNumber, "4829173")
        XCTAssertEqual(r.quantity, 30)
        XCTAssertEqual(r.refills, 2)
        XCTAssertEqual(r.prescriber, "Jane Smith")
    }

    func testTwiceDailyAndNoRefills() {
        let r = LabelTextParser.parse("Metformin 500 mg\nTake 2 tablets twice a day with food\nNo refills")
        XCTAssertEqual(r.name, "Metformin")
        XCTAssertEqual(r.doseAmount, 2)
        XCTAssertEqual(r.timesPerDay, 2)
        XCTAssertEqual(r.refills, 0)
    }

    func testGarbageGivesNothing() {
        XCTAssertEqual(LabelTextParser.parse("hello world"), LabelTextParser.Result())
    }
}
