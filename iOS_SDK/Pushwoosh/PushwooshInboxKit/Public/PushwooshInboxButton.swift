//
//  PushwooshInboxButton.swift
//  PushwooshInboxKit
//
//  Created by André Kis on 30.04.26.
//  Copyright © 2026 Pushwoosh. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS)
import UIKit
import PushwooshCore

/// The action a tapped inline CTA button should perform.
///
/// The SDK handles these cases automatically when the host delegate
/// returns `true` from
/// ``PushwooshInboxKitDelegate/inboxKit(_:didTapButton:onMessage:)``:
/// - ``openURL(_:)`` — opens via `UIApplication.shared.open`.
/// - ``copy(_:)`` — puts the text on the pasteboard and shows a short confirmation.
/// - ``dismiss`` — removes the carrying message from the inbox feed.
/// - ``markRead`` — marks the carrying message as read.
///
/// ``custom(_:)`` carries the full server payload and is intentionally
/// passed straight through — the host must intercept it in the delegate
/// and run its own logic by inspecting the dictionary (typically keyed by
/// a `tag` field agreed with the marketer).
public enum PushwooshInboxButtonAction {
    case openURL(URL)
    case copy(String)
    case dismiss
    case markRead
    case custom([String: Any])
}

/// A single inline call-to-action button rendered inside an inbox cell.
///
/// Buttons configured in the Control Panel arrive in the message's `buttons`
/// and carry a server ``id``; older custom-data buttons arrive inside
/// `actionParams["buttons"]` with no ``id``. Both are decoded by ``decode(from:)``.
/// The host can intercept taps via
/// ``PushwooshInboxKitDelegate/inboxKit(_:didTapButton:onMessage:)``.
public struct PushwooshInboxButton {
    /// Visible text on the button.
    public let title: String

    /// The semantic action this button represents. See
    /// ``PushwooshInboxButtonAction`` for the supported variants.
    public let action: PushwooshInboxButtonAction

    /// The Control-Panel button id (`"0"`, `"1"` or `"2"`); `nil` for custom-data buttons.
    public let id: String?

    /// The server text color; `nil` falls back to the style.
    public let textColor: UIColor?

    /// The server background color; `nil` means no fill.
    public let backgroundColor: UIColor?

    public init(title: String,
                action: PushwooshInboxButtonAction,
                id: String? = nil,
                textColor: UIColor? = nil,
                backgroundColor: UIColor? = nil) {
        self.title = title
        self.action = action
        self.id = id
        self.textColor = textColor
        self.backgroundColor = backgroundColor
    }

    init?(server button: PWInboxMessageButton) {
        let action: PushwooshInboxButtonAction
        switch button.action {
        case .open:
            guard let url = button.url.flatMap({ Self.openURL(from: $0) }) else { return nil }
            action = .openURL(url)
        case .copy:
            guard let text = button.textToCopy else { return nil }
            action = .copy(text)
        case .custom:
            action = .custom(button.data ?? [:])
        @unknown default:
            return nil
        }
        self.init(title: button.title,
                  action: action,
                  id: button.identifier,
                  textColor: button.textColor.flatMap(UIColor.init(pwInboxHex:)),
                  backgroundColor: button.backgroundColor.flatMap(UIColor.init(pwInboxHex:)))
    }

    static func openURL(from string: String, parse: (String) -> URL? = { URL(string: $0) }) -> URL? {
        // iOS 17+ re-encodes a whole component, valid %XX included, if anything in it is still invalid.
        let lonePercentEscaped = string.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
        var keepingEscapes = CharacterSet.urlFragmentAllowed
        keepingEscapes.insert(charactersIn: "#%[]")
        return lonePercentEscaped.addingPercentEncoding(withAllowedCharacters: keepingEscapes).flatMap { parse($0) }
    }

    /// Convenience initializer: a non-empty parseable `url` becomes
    /// ``openURL(_:)``; anything else becomes ``custom(_:)`` carrying
    /// `payload`.
    public init(title: String, url: String? = nil, payload: [String: Any] = [:]) {
        self.title = title
        self.id = nil
        self.textColor = nil
        self.backgroundColor = nil
        // Require a scheme — a scheme-less string (e.g. "example.com") parses into a URL that
        // UIApplication.open can't handle, so treat it as a custom action instead (matches the
        // carousel/wallet URL handling).
        if let u = url, !u.isEmpty, let parsed = URL(string: u), parsed.scheme != nil {
            self.action = .openURL(parsed)
        } else {
            self.action = .custom(payload)
        }
    }

    /// The URL string when the action is ``openURL(_:)``, otherwise `nil`.
    public var url: String? {
        if case .openURL(let u) = action { return u.absoluteString }
        return nil
    }

    /// The raw payload dictionary when the action is ``custom(_:)``,
    /// otherwise empty.
    public var payload: [String: Any] {
        if case .custom(let p) = action { return p }
        return [:]
    }

    /// Decodes the button list of a message. Control-Panel buttons from the
    /// message's `buttons` win; a message whose `u.buttons` carries server ids
    /// but none executable gets no buttons. Otherwise the custom-data buttons
    /// are read from `actionParams`, in one of these shapes:
    /// ```
    /// { "buttons": [
    ///     { "title": "Open",   "url": "myapp://path"               },
    ///     { "title": "Read",   "action": "markRead"                },
    ///     { "title": "Close",  "action": "dismiss"                 },
    ///     { "title": "Save",   "action": "custom", "tag": "save"   }
    /// ] }
    /// { "u": { "buttons": [...] } }
    /// { "u": "{\"buttons\":[...]}" }   // JSON-encoded `u` string
    /// ```
    public static func decode(from message: PWInboxMessageProtocol) -> [PushwooshInboxButton] {
        let serverButtons = message.buttons ?? []
        if !serverButtons.isEmpty {
            return serverButtons.compactMap(PushwooshInboxButton.init(server:))
        }
        if PWInboxMessageButton.actionParamsCarryServerButtons(message.actionParams) {
            return []
        }
        guard let params = message.actionParams as NSDictionary? else { return [] }

        if let raw = params["buttons"] as? [Any] {
            return parse(raw)
        }
        if let uValue = params["u"] {
            if let uDict = uValue as? NSDictionary, let raw = uDict["buttons"] as? [Any] {
                return parse(raw)
            }
            if let uString = uValue as? String,
               let data = uString.data(using: .utf8),
               let parsed = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary,
               let raw = parsed["buttons"] as? [Any] {
                return parse(raw)
            }
        }
        return []
    }

    private static func parse(_ raw: [Any]) -> [PushwooshInboxButton] {
        raw.compactMap { item -> PushwooshInboxButton? in
            guard let dict = item as? [String: Any] else { return nil }
            guard let title = dict["title"] as? String, !title.isEmpty else { return nil }
            return PushwooshInboxButton(title: title, action: resolveAction(from: dict))
        }
    }

    /// Resolves the wire shape into a typed ``PushwooshInboxButtonAction``.
    ///
    /// Priority:
    /// 1. Explicit `action` token: `dismiss`, `markRead` (case-insensitive).
    /// 2. Non-empty `url` field — wrapped in ``openURL(_:)``.
    /// 3. Anything else falls into ``custom(_:)`` carrying the full payload
    ///    minus `title` and `action` keys.
    private static func resolveAction(from dict: [String: Any]) -> PushwooshInboxButtonAction {
        let actionToken = (dict["action"] as? String)?.lowercased()
        switch actionToken {
        case "dismiss":
            return .dismiss
        case "markread":
            return .markRead
        default:
            if let urlString = dict["url"] as? String,
               !urlString.isEmpty,
               let url = URL(string: urlString),
               url.scheme != nil {
                return .openURL(url)
            }
            var payload = dict
            payload.removeValue(forKey: "title")
            payload.removeValue(forKey: "action")
            return .custom(payload)
        }
    }
}

extension UIColor {
    /// `#RRGGBB` (opaque) or `#RRGGBBAA` (alpha in the last byte); anything else is `nil`.
    convenience init?(pwInboxHex hex: String) {
        guard hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.count == 6 || digits.count == 8,
              digits.allSatisfy(\.isHexDigit),
              let value = UInt64(digits, radix: 16) else { return nil }
        let rgba = digits.count == 6 ? (value << 8) | 0xFF : value
        self.init(red: CGFloat((rgba >> 24) & 0xFF) / 255,
                  green: CGFloat((rgba >> 16) & 0xFF) / 255,
                  blue: CGFloat((rgba >> 8) & 0xFF) / 255,
                  alpha: CGFloat(rgba & 0xFF) / 255)
    }
}
#endif
