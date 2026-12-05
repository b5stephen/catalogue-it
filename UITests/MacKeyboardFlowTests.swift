//
//  MacKeyboardFlowTests.swift
//  UITests
//

#if os(macOS)
import XCTest

/// The Mac's keyboard-only paths: ⌘N, Tab/Return and Esc in the entry row, ⌘Z, and ⌘A into the
/// multi-item inspector. The seeded catalogue has one text field, Name, and one item.
@MainActor
final class MacKeyboardFlowTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()

        let catalogue = app.descendants(matching: .any)["catalogue-Test Catalogue"]
        XCTAssertTrue(catalogue.waitForExistence(timeout: 5))
        catalogue.click()
        XCTAssertTrue(itemText("Test Item").waitForExistence(timeout: 5))
    }

    override func tearDown() async throws {
        app = nil
    }

    private func itemText(_ name: String) -> XCUIElement {
        app.staticTexts[name].firstMatch
    }

    private func addWithEntryRow(_ names: [String]) {
        app.typeKey("n", modifierFlags: .command)
        for name in names {
            app.typeText(name + "\r")
        }
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
    }

    func testEntryRowAddsEachItemOnReturnAndEscCloses() throws {
        addWithEntryRow(["Second Item", "Third Item"])

        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))
        XCTAssertTrue(itemText("Third Item").waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["3 items"].waitForExistence(timeout: 3))
        // Esc closed the row, so its Add button is gone.
        XCTAssertFalse(app.buttons["Add"].exists)
    }

    func testUndoTakesBackTheLastAddedItem() throws {
        addWithEntryRow(["Second Item"])
        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))

        app.typeKey("z", modifierFlags: .command)

        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: itemText("Second Item"))
        waitForExpectations(timeout: 3)
        XCTAssertTrue(itemText("Test Item").exists)
    }

    func testSelectAllTurnsTheInspectorIntoTheBulkEditor() throws {
        addWithEntryRow(["Second Item"])
        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))

        itemText("Test Item").click()
        app.typeKey("a", modifierFlags: .command)

        XCTAssertTrue(app.staticTexts["2 Items"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Changes apply to every selected item."].exists)
    }
}
#endif
