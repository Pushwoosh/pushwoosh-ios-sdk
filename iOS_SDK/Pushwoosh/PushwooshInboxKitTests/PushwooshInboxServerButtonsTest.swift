//
//  PushwooshInboxServerButtonsTest.swift
//  PushwooshInboxKitTests
//
//  Created by André Kis on 28.11.26.
//  Copyright © 2026 Pushwoosh. All rights reserved.
//

import XCTest
import UIKit
import PushwooshCore
@testable import PushwooshInboxKit

private let serverButtonsFixture: [[String: Any]] = [
    ["id": "0", "title": "Copy code", "text_color": "#FFFFFF", "bg_color": "#1A73E8", "action": "copy", "copy_text": "WEEKEND20"],
    ["id": "1", "title": "Go to catalog", "action": "open", "url": "https://example.com/catalog"],
    ["id": "2", "title": "Remind later", "action": "custom", "data": ["remind": "1d"]]
]

private func messageWithServerButtons(code: String = "m1") -> FakeMessage {
    let message = FakeMessage(code: code)
    message.actionParams = ["u": ["buttons": serverButtonsFixture]]
    message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": serverButtonsFixture]])
    return message
}

class PushwooshInboxServerButtonsTest: XCTestCase, InboxScreenTesting {

    var sut: PushwooshInboxKitViewController!
    var facade: TestableInboxFacade!
    var delegate: SpyInboxDelegate!
    var window: UIWindow?
    private var opened: [URL] = []

    override func setUp() {
        super.setUp()
        facade = TestableInboxFacade()
        delegate = SpyInboxDelegate()
        opened = []
        sut = PushwooshInboxKitViewController(attributes: PushwooshInboxKitAttributes())
        sut.facade = facade
        sut.delegate = delegate
        sut.pasteboard = UIPasteboard.withUniqueName()
        sut.urlOpener = { [unowned self] url in self.opened.append(url) }
        sut.loadViewIfNeeded()
        hostInWindow()
    }

    override func tearDown() {
        UIPasteboard.remove(withName: sut.pasteboard.name)
        window?.isHidden = true
        window = nil
        sut = nil
        facade = nil
        delegate = nil
        super.tearDown()
    }

    private func show(_ message: FakeMessage) {
        facade.outcome = .loaded([message], nil)
        loadAndWait()
    }

    private func row0Cell() -> PushwooshInboxCell {
        sut.tableView(sut.tableView, cellForRowAt: IndexPath(row: 0, section: 0)) as! PushwooshInboxCell
    }

    private func buttons(of cell: PushwooshInboxCell) -> [UIButton] {
        cell.buttonsStack.arrangedSubviews.compactMap { $0 as? UIButton }
    }

    /// Fires the button's own touch-up-inside wiring: the test bundle has no host app for `sendActions`
    /// to route through, and the cell has to stay alive because it is the button's (weak) target.
    private func tap(_ title: String) {
        let cell = row0Cell()
        guard let button = buttons(of: cell).first(where: { $0.currentTitle == title }) else {
            return XCTFail("No button titled \(title)")
        }
        for target in button.allTargets {
            for action in button.actions(forTarget: target, forControlEvent: .touchUpInside) ?? [] {
                (target as NSObject).perform(Selector(action), with: button)
            }
        }
        withExtendedLifetime(cell) {}
    }

    /// Verifies that an open button opens its own url, not the message link, and reports the click.
    func testOpenButtonOpensItsOwnUrlEvenWhenTheMessageHasALink() {
        let message = messageWithServerButtons()
        message.actionParams?["l"] = "https://example.com/message"
        show(message)

        tap("Go to catalog")

        XCTAssertEqual(opened, [URL(string: "https://example.com/catalog")!])
        XCTAssertTrue(facade.actionCalls.isEmpty)
        XCTAssertEqual(facade.buttonClicks.map(\.buttonId), ["1"])
    }

    /// Verifies that the click is reported before the delegate is asked.
    func testClickIsReportedBeforeTheDelegateIsAsked() {
        show(messageWithServerButtons())
        var clicksWhenAsked: Int?
        delegate.onDidTapButton = { clicksWhenAsked = self.facade.buttonClicks.count }

        tap("Go to catalog")

        XCTAssertEqual(clicksWhenAsked, 1)
    }

    /// Verifies that a delegate veto keeps the click and opens nothing.
    func testHostVetoOnOpenKeepsTheClickAndOpensNothing() {
        show(messageWithServerButtons())
        delegate.didTapButtonReturn = false

        tap("Go to catalog")

        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(facade.buttonClicks.count, 1)
    }

    /// Verifies that a server open button with an unencoded url still decodes to an openURL button.
    func testServerOpenButtonWithSpaceInUrlStillOpens() {
        let message = FakeMessage(code: "m2")
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": [
            ["id": "1", "title": "Shop", "action": "open", "url": "https://shop.example/?name=John Smith"]]]])

        let decoded = PushwooshInboxButton.decode(from: message)

        XCTAssertEqual(decoded.count, 1)
        guard case .openURL = decoded.first?.action else {
            return XCTFail("Expected .openURL")
        }
    }

    /// Verifies that a lone percent sign in an open url does not drop the button.
    func testServerOpenButtonWithLonePercentStillOpens() {
        let message = FakeMessage(code: "m2")
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": [
            ["id": "1", "title": "Sale", "action": "open", "url": "https://shop.example/sale?d=50%off"]]]])

        let decoded = PushwooshInboxButton.decode(from: message)

        XCTAssertEqual(decoded.count, 1)
        guard case .openURL = decoded.first?.action else {
            return XCTFail("Expected .openURL")
        }
    }

    /// Verifies that valid percent escapes survive while a space in the same url is encoded.
    func testServerOpenButtonKeepsValidEscapesWhenEncodingSpaces() {
        let message = FakeMessage(code: "m2")
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": [
            ["id": "1", "title": "Shop", "action": "open", "url": "https://shop.example/?q=%CE%A0&name=John Smith"]]]])

        let decoded = PushwooshInboxButton.decode(from: message)

        guard case .openURL(let url)? = decoded.first?.action else {
            return XCTFail("Expected .openURL")
        }
        XCTAssertTrue(url.absoluteString.contains("%CE%A0"))
        XCTAssertFalse(url.absoluteString.contains("%25CE"))
    }

    /// Verifies on the system parser that non-ASCII text, a space and a lone percent are encoded once and valid escapes kept.
    func testServerOpenButtonWithLonePercentAndNonASCIIIsEncodedOnce() {
        let message = FakeMessage(code: "m2")
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": [
            ["id": "1", "title": "Sale", "action": "open", "url": "https://shop.example/?q=Καλη μερα 50%&c=%CE%9A"]]]])

        let decoded = PushwooshInboxButton.decode(from: message)

        guard case .openURL(let url)? = decoded.first?.action else {
            return XCTFail("Expected .openURL")
        }
        XCTAssertEqual(url.absoluteString,
                       "https://shop.example/?q=%CE%9A%CE%B1%CE%BB%CE%B7%20%CE%BC%CE%B5%CF%81%CE%B1%2050%25&c=%CE%9A")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.value),
                       ["Καλη μερα 50%", "Κ"])
    }

    /// Verifies that a strict parser that rejects a bare percent (iOS 15/16) still yields a url with it escaped.
    func testOpenURLEscapesLonePercentForAStrictParser() {
        let strict: (String) -> URL? = { s in
            let bad = s.range(of: "%(?![0-9A-Fa-f]{2})", options: .regularExpression) != nil || s.contains(" ")
            return bad ? nil : URL(string: s)
        }

        let url = PushwooshInboxButton.openURL(from: "https://shop.example/sale?d=50%off", parse: strict)

        XCTAssertEqual(url?.absoluteString, "https://shop.example/sale?d=50%25off")
    }

    /// Verifies that a delegate veto on a copy button leaves the pasteboard alone and keeps the click.
    func testHostVetoOnCopyKeepsTheClickAndCopiesNothing() {
        show(messageWithServerButtons())
        delegate.didTapButtonReturn = false

        tap("Copy code")

        XCTAssertNil(sut.pasteboard.string)
        XCTAssertFalse(sut.copyConfirmationForTesting.isShowing)
        XCTAssertEqual(facade.buttonClicks.count, 1)
    }

    /// Verifies that the delegate receives the server id and the typed action.
    func testDelegateGetsTheWholeServerButton() {
        show(messageWithServerButtons())

        tap("Copy code")
        tap("Remind later")

        XCTAssertEqual(delegate.tappedButtons.count, 2)
        XCTAssertEqual(delegate.tappedButtons[0].id, "0")
        guard case .copy(let text) = delegate.tappedButtons[0].action else {
            return XCTFail("Expected .copy, got \(delegate.tappedButtons[0].action)")
        }
        XCTAssertEqual(text, "WEEKEND20")
        XCTAssertEqual(delegate.tappedButtons[1].id, "2")
        guard case .custom(let payload) = delegate.tappedButtons[1].action else {
            return XCTFail("Expected .custom, got \(delegate.tappedButtons[1].action)")
        }
        XCTAssertEqual(payload["remind"] as? String, "1d")
    }

    /// Verifies that a custom button only reports the click.
    func testCustomButtonDoesNothingByDefault() {
        show(messageWithServerButtons())

        tap("Remind later")

        XCTAssertTrue(opened.isEmpty)
        XCTAssertNil(sut.pasteboard.string)
        XCTAssertTrue(facade.actionCalls.isEmpty)
        XCTAssertTrue(facade.deleteCalls.isEmpty)
        XCTAssertEqual(facade.buttonClicks.count, 1)
    }

    /// Verifies that a copy button fills the pasteboard and shows the default confirmation.
    func testCopyButtonPutsTheTextOnThePasteboardAndConfirms() {
        show(messageWithServerButtons())

        tap("Copy code")

        XCTAssertEqual(sut.pasteboard.string, "WEEKEND20")
        XCTAssertTrue(sut.copyConfirmationForTesting.isShowing)
        XCTAssertEqual(sut.copyConfirmationForTesting.text, "Copied")
    }

    /// Verifies that the app confirmation text is shown and blank text falls back to the default.
    func testAppConfirmationTextIsShown() {
        show(messageWithServerButtons())

        sut.setCopyConfirmationText("Code copied")
        tap("Copy code")
        XCTAssertEqual(sut.copyConfirmationForTesting.text, "Code copied")

        sut.setCopyConfirmationText("  ")
        tap("Copy code")
        XCTAssertEqual(sut.copyConfirmationForTesting.text, "Copied")
    }

    /// Verifies that every tap sends its own click.
    func testTwoTapsSendTwoClicks() {
        show(messageWithServerButtons())

        tap("Copy code")
        tap("Copy code")

        XCTAssertEqual(facade.buttonClicks.count, 2)
    }

    /// Verifies that button taps never remove the card.
    func testCardStaysInTheListAfterAButtonTap() {
        show(messageWithServerButtons())

        tap("Copy code")
        tap("Go to catalog")
        tap("Remind later")
        waitAFrame()

        XCTAssertEqual(sut.tableView.numberOfRows(inSection: 0), 1)
        XCTAssertTrue(facade.deleteCalls.isEmpty)
    }

    /// Verifies that a row tap runs the message action and sends no click.
    func testRowTapOnACardWithButtonsSendsNoClick() {
        show(messageWithServerButtons())

        sut.tableView(sut.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))

        XCTAssertEqual(facade.actionCalls.count, 1)
        XCTAssertTrue(facade.buttonClicks.isEmpty)
    }

    /// Verifies that custom-data buttons keep reporting only the open.
    func testOldButtonsKeepReportingOnlyTheOpen() {
        let message = FakeMessage(code: "m1")
        message.actionParams = ["u": ["buttons": [["title": "Open", "url": "https://x.example"]]]]
        show(message)

        tap("Open")

        XCTAssertEqual(facade.reportedActions.count, 1)
        XCTAssertTrue(facade.buttonClicks.isEmpty)
    }

    /// Verifies that unexecutable server buttons are not drawn as custom-data buttons.
    func testMessageWithOnlyUnexecutableServerButtonsDrawsNoOldButtons() {
        let message = FakeMessage(code: "m1")
        message.actionParams = ["u": ["buttons": [["id": "0", "title": "Bad", "action": "open", "url": "javascript:x"]]]]
        show(message)

        XCTAssertTrue(buttons(of: row0Cell()).isEmpty)
        XCTAssertTrue(PushwooshInboxButton.decode(from: message).isEmpty)
    }

    /// Verifies that the message's server buttons are decoded in server order.
    func testServerButtonsWinOverOldDecodingRules() {
        XCTAssertEqual(PushwooshInboxButton.decode(from: messageWithServerButtons()).map(\.id), ["0", "1", "2"])
    }
}

private func rgba(_ color: UIColor?) -> [CGFloat]? {
    guard let color else { return nil }
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
    return [r, g, b, a]
}

class InboxServerButtonsRenderingTest: XCTestCase, InboxScreenTesting {

    var sut: PushwooshInboxKitViewController!
    var window: UIWindow?
    private var facade: TestableInboxFacade!
    private var cellWindow: UIWindow?

    override func setUp() {
        super.setUp()
        facade = TestableInboxFacade()
        sut = PushwooshInboxKitViewController(attributes: PushwooshInboxKitAttributes())
        sut.facade = facade
        sut.loadViewIfNeeded()
        hostInWindow()
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        cellWindow?.isHidden = true
        cellWindow = nil
        sut = nil
        facade = nil
        super.tearDown()
    }

    private func decoded(_ buttons: [[String: Any]] = serverButtonsFixture) -> [PushwooshInboxButton] {
        let message = FakeMessage(code: "m1")
        message.actionParams = ["u": ["buttons": buttons]]
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": buttons]])
        return PushwooshInboxButton.decode(from: message)
    }

    private func cell(buttons: [PushwooshInboxButton],
                      style: PushwooshInboxKitAttributes.Style = .default,
                      traits: UITraitCollection? = nil) -> PushwooshInboxClassicCell {
        let cell = PushwooshInboxClassicCell(style: .default, reuseIdentifier: "classic")
        let win = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        win.makeKeyAndVisible()
        win.addSubview(cell)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 140)
        cell.applyButtons(buttons, style: style, traits: traits)
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        win.layoutIfNeeded()
        cellWindow = win
        return cell
    }

    private func uiButtons(_ cell: PushwooshInboxCell) -> [UIButton] {
        cell.buttonsStack.arrangedSubviews.compactMap { $0 as? UIButton }
    }

    private func assertColor(_ actual: UIColor?, _ expected: [CGFloat], file: StaticString = #filePath, line: UInt = #line) {
        guard let components = rgba(actual) else { return XCTFail("No color", file: file, line: line) }
        for (a, e) in zip(components, expected) {
            XCTAssertEqual(a, e, accuracy: 0.01, file: file, line: line)
        }
    }

    private let blue: [CGFloat] = [0x1A / 255.0, 0x73 / 255.0, 0xE8 / 255.0, 1]

    /// Verifies that three server buttons share one row in equal widths.
    func testThreeServerButtonsSitInOneRowOfEqualWidth() {
        let cell = cell(buttons: decoded())
        let found = uiButtons(cell)

        XCTAssertEqual(found.map { $0.currentTitle }, ["Copy code", "Go to catalog", "Remind later"])
        let frames = found.map { $0.convert($0.bounds, to: cell) }
        for frame in frames {
            XCTAssertEqual(frame.width, frames[0].width, accuracy: 0.5)
            XCTAssertEqual(frame.minY, frames[0].minY, accuracy: 0.5)
        }
        for (a, b) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(a.maxX, b.minX)
        }
    }

    /// Verifies that the server colors win over the app style.
    func testServerColorsWinOverTheStyle() {
        var style = PushwooshInboxKitAttributes.Style.default
        style.buttonTextColor = .red
        style.buttonBackgroundColor = .green
        let first = uiButtons(cell(buttons: decoded(), style: style))[0]

        assertColor(first.titleColor(for: .normal), [1, 1, 1, 1])
        assertColor(first.backgroundColor, blue)
    }

    /// Verifies that the server colors stay the same in dark mode.
    func testServerColorsDoNotChangeInDarkMode() {
        var style = PushwooshInboxKitAttributes.Style.default
        style.buttonTextColor = .red
        style.buttonBackgroundColor = .green
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let first = uiButtons(cell(buttons: decoded(), style: style, traits: dark))[0]

        assertColor(first.titleColor(for: .normal), [1, 1, 1, 1])
        assertColor(first.backgroundColor, blue)
    }

    /// Verifies that Liquid Glass does not tint or replace the server fill.
    func testServerColorsSurviveLiquidGlassStyle() {
        var style = PushwooshInboxKitAttributes.Style.default
        style.isLiquidGlass = true
        let first = uiButtons(cell(buttons: decoded(), style: style))[0]

        XCTAssertFalse(first.subviews.contains { $0 is UIVisualEffectView })
        assertColor(first.backgroundColor, blue)
    }

    /// Verifies that a button without bg_color is link-like and takes the style text color.
    func testMissingBackgroundIsLinkLike() {
        var style = PushwooshInboxKitAttributes.Style.default
        style.isLiquidGlass = true
        let second = uiButtons(cell(buttons: decoded(), style: style))[1]

        XCTAssertTrue(second.backgroundColor == nil || (rgba(second.backgroundColor)?[3] ?? 0) == 0)
        XCTAssertFalse(second.subviews.contains { $0 is UIVisualEffectView })
        assertColor(second.titleColor(for: .normal), rgba(style.buttonTextColor)!)
    }

    /// Verifies that an eight-digit color takes alpha from the last byte.
    func testEightDigitColorReadsAlphaFromTheLastByte() {
        let first = uiButtons(cell(buttons: decoded([
            ["id": "0", "title": "A", "bg_color": "#1A73E880", "action": "custom"]
        ])))[0]

        assertColor(first.backgroundColor, [0x1A / 255.0, 0x73 / 255.0, 0xE8 / 255.0, 0x80 / 255.0])
    }

    /// Verifies that a long title stays on one line with a tail ellipsis and the row keeps its height.
    func testLongTitleStaysOnOneLineWithTailEllipsis() {
        let long = String(repeating: "Long title ", count: 11)
        let buttons = decoded([
            ["id": "0", "title": long, "action": "custom"],
            ["id": "1", "title": "Two", "action": "custom"],
            ["id": "2", "title": "Three", "action": "custom"]
        ])
        let cell = cell(buttons: buttons)
        let first = uiButtons(cell)[0]

        XCTAssertEqual(first.titleLabel?.numberOfLines, 1)
        XCTAssertEqual(first.titleLabel?.lineBreakMode, .byTruncatingTail)
        XCTAssertEqual(first.currentTitle, long)
        XCTAssertEqual(cell.buttonsStack.bounds.height, 34, accuracy: 0.5)
        for button in uiButtons(cell) {
            let frame = button.convert(button.bounds, to: cell)
            XCTAssertEqual(frame.height, 34, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(frame.minX, 0)
            XCTAssertLessThanOrEqual(frame.maxX, cell.bounds.width)
        }
    }

    /// Verifies that a message without displayType still draws its server buttons.
    func testMessageWithoutDisplayTypeDrawsServerButtons() {
        let message = FakeMessage(code: "m1")
        message.actionParams = ["u": ["buttons": serverButtonsFixture]]
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": serverButtonsFixture]])
        facade.outcome = .loaded([message], nil)
        loadAndWait()

        let dequeued = sut.tableView(sut.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(dequeued is PushwooshInboxClassicCell || dequeued is PushwooshInboxCaptionedCell)
        XCTAssertEqual((dequeued as? PushwooshInboxCell).map(uiButtons)?.count, 3)
    }

    /// Verifies that a message without displayType, with an image and no title, draws its server buttons instead of a banner.
    func testImageWithoutTitleAndDisplayTypeDrawsServerButtons() {
        let message = FakeMessage(code: "m1", title: "", imageUrl: "https://example.com/promo.png")
        message.actionParams = ["u": ["buttons": serverButtonsFixture]]
        message.buttons = PWInboxMessageButton.buttons(fromActionParams: ["u": ["buttons": serverButtonsFixture]])
        facade.outcome = .loaded([message], nil)
        loadAndWait()

        let dequeued = sut.tableView(sut.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(dequeued is PushwooshInboxClassicCell)
        XCTAssertEqual((dequeued as? PushwooshInboxCell).map(uiButtons)?.count, 3)
    }
}
