//
//  MacKeyboardFlowTests.swift
//  UITests
//

#if os(macOS)
import XCTest
import AppKit

/// The Mac's keyboard paths: ⌘N, Tab/Return and Esc in the entry row, ⌘Z, ⌘A into the
/// multi-item inspector, editing a cell in place and pasting down a column. The seeded catalogue
/// has one text field, Name, and one item.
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

        // While the entry row still has a focused field, ⌘Z goes to that field's typing undo.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["Add"])
        waitForExpectations(timeout: 3)

        app.typeKey("z", modifierFlags: .command)

        expectation(for: gone, evaluatedWith: itemText("Second Item"))
        waitForExpectations(timeout: 3)
        XCTAssertTrue(itemText("Test Item").exists)
    }

    func testSelectAllTurnsTheInspectorIntoTheBulkEditor() throws {
        addWithEntryRow(["Second Item"])
        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))

        itemText("Test Item").click()
        app.typeKey("a", modifierFlags: .command)

        XCTAssertTrue(app.staticTexts["2 Items Selected"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Changes apply to all 2."].exists)
    }

    func testReturnInThePreviewEditsTheItemInTheInspector() throws {
        itemText("Test Item").click()
        app.typeKey(" ", modifierFlags: [])
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))

        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])
        let closed = NSPredicate(format: "exists == false")
        expectation(for: closed, evaluatedWith: edit)
        waitForExpectations(timeout: 3)

        // The cursor is in the inspector's name field.
        app.typeText(" Renamed\r")
        let renamed = app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'Renamed' OR label CONTAINS 'Renamed'"))
        XCTAssertTrue(renamed.firstMatch.waitForExistence(timeout: 3))
    }

    func testPreviewingASelectionStepsThroughItWithACount() throws {
        addWithEntryRow(["Second Item"])
        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))

        itemText("Test Item").click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(app.staticTexts["1 of 2"].waitForExistence(timeout: 3))

        app.typeKey(XCUIKeyboardKey.downArrow, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 3))
        // Stepping the card leaves both items selected.
        XCTAssertTrue(app.staticTexts["2 Items Selected"].exists)
    }

    func testDoubleClickEditsACellInPlaceAndUndoRestoresIt() throws {
        itemText("Test Item").doubleClick()
        // The editor opens with its text selected, so typing replaces it.
        app.typeText("Edited Item\r")

        XCTAssertTrue(itemText("Edited Item").waitForExistence(timeout: 3))

        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(itemText("Test Item").waitForExistence(timeout: 3))
    }

    func testPasteFillsTheClickedColumnOfEachSelectedRow() throws {
        addWithEntryRow(["Second Item"])
        XCTAssertTrue(itemText("Second Item").waitForExistence(timeout: 3))

        // The click outlines the Name column; ⌘A then picks both rows.
        itemText("Test Item").click()
        app.typeKey("a", modifierFlags: .command)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Pasted One\nPasted Two", forType: .string)
        app.typeKey("v", modifierFlags: .command)

        XCTAssertTrue(itemText("Pasted One").waitForExistence(timeout: 3))
        XCTAssertTrue(itemText("Pasted Two").exists)
        XCTAssertFalse(itemText("Second Item").exists)
    }
}
#endif
