//  PWInboxButtonsSwiftApiTest.swift
//  Created by André Kis

import XCTest
import PushwooshCore
import PushwooshFramework

class PWInboxButtonsSwiftApiTest: XCTestCase {

    /// Verifies that buttons, their actions and the click report read through Swift.
    func testButtonsAndClickReadFromSwift() {
        let buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": [
            ["id": "0", "title": "Copy code", "action": "copy", "copy_text": "WEEKEND20"],
            ["id": "1", "title": "Go to catalog", "action": "open", "url": "https://example.com/catalog"],
            ["id": "2", "title": "Remind later", "action": "custom", "data": ["remind": "1d"]],
        ]]])

        XCTAssertEqual(buttons.map { $0.identifier }, ["0", "1", "2"])
        XCTAssertEqual(buttons[0].textToCopy, "WEEKEND20")

        switch buttons[0].action {
        case .open: XCTFail("expected copy")
        case .copy: break
        case .custom: XCTFail("expected copy")
        @unknown default: XCTFail("unknown action")
        }

        Pushwoosh.inbox.reportButtonClickForMessage(withCode: "unknown", buttonId: "0")
    }
}
