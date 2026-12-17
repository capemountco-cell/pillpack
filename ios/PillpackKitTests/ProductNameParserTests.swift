import XCTest
@testable import PillpackKit

final class ProductNameParserTests: XCTestCase {
    func testClinicalDrug() {
        let p = ProductNameParser.parse("sertraline 50 MG Oral Tablet")
        XCTAssertEqual(p.ingredient, "sertraline")
        XCTAssertEqual(p.strength, 50)
        XCTAssertEqual(p.unit, "mg")
        XCTAssertEqual(p.form, .tablet)
        XCTAssertEqual(p.displayName, "Sertraline")
    }

    func testBrandedDrug() {
        let p = ProductNameParser.parse("sertraline 100 MG Oral Tablet [Zoloft]")
        XCTAssertEqual(p.brand, "Zoloft")
        XCTAssertEqual(p.displayName, "Zoloft")
        XCTAssertEqual(p.strength, 100)
    }

    func testLiquidAndPack() {
        let l = ProductNameParser.parse("amoxicillin 250 MG/5ML Oral Suspension")
        XCTAssertEqual(l.form, .liquid)
        XCTAssertEqual(l.strength, 250)
        let pack = ProductNameParser.parse("{28 (norethindrone 0.35 MG Oral Tablet) } Pack [Camila]")
        XCTAssertEqual(pack.ingredient, "norethindrone")
        XCTAssertEqual(pack.strength, 0.35)
        XCTAssertEqual(pack.brand, "Camila")
        XCTAssertEqual(pack.form, .tablet)
    }

    func testFormsAndUnits() {
        XCTAssertEqual(ProductNameParser.form(from: "albuterol 0.09 MG/ACTUAT Metered Dose Inhaler"), .inhaler)
        XCTAssertEqual(ProductNameParser.form(from: "insulin glargine 100 UNT/ML Pen Injector"), .injection)
        XCTAssertEqual(ProductNameParser.form(from: "Vitamin D3 Softgel"), .softgel)
        XCTAssertEqual(ProductNameParser.parse("insulin glargine 100 UNT/ML Pen Injector").unit, "unit")
        XCTAssertNil(ProductNameParser.form(from: "mystery"))
        XCTAssertEqual(ProductNameParser.parse("Ibuprofen").ingredient, "ibuprofen")
    }
}
