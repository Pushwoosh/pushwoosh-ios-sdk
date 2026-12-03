//
//  PWInboxFacade.swift
//  PushwooshInboxKit
//
//  Created by André Kis on 29.04.26.
//  Copyright © 2026 Pushwoosh. All rights reserved.
//

#if canImport(UIKit) && !os(watchOS) && os(iOS)
import Foundation
import PushwooshCore

/// Result of a `PWInboxFacade.loadMessages` call. `messages` is the storage-owned
/// list regardless of `error` — a network failure does not imply an empty list,
/// since `PWInbox` falls back to the locally cached messages.
struct InboxLoadResult {
    let messages: [PWInboxMessageProtocol]
    let error: Error?
}

/// Internal Swift wrapper around the inbox backend exposed by
/// `PushwooshFramework`'s `PWInbox` class via the `PWInboxBridge` protocol.
///
/// The bridge guarantees every mutation goes through `PWInboxStorage` so
/// deleted / read / action flags persist across app restarts even when the
/// network request has not yet been acknowledged. Going through the bridge
/// also fires `PWInboxMessagesDidUpdateNotification` so host-app subscribers
/// stay in sync with mutations that originated in `PushwooshInboxKit`.
class PWInboxFacade {

    static let shared = PWInboxFacade()

    /// The bridge points at `PWInbox` once `PWInbox.+load` registers it.
    /// During unit tests it may be `nil` — every method here degrades to a
    /// safe no-op (or empty success in the case of `loadMessages`).
    private var bridge: PWInboxBridge.Type? {
        return PWManagerBridge.shared().inboxBridge as? PWInboxBridge.Type
    }

    /// Loads all messages through the bridge → `PWInbox.loadMessagesWithCompletion`,
    /// which merges the network response into `PWInboxStorage` (preserving
    /// locally-set deleted/read flags) and returns the storage-owned refs.
    ///
    /// `PWInbox` already hands back the storage-owned messages next to a
    /// network error, so `messages` and `error` are forwarded verbatim —
    /// callers decide what an error with cached content means for them.
    func loadMessages(_ completion: @escaping (InboxLoadResult) -> Void) {
        guard let bridge = bridge else {
            DispatchQueue.main.async { completion(InboxLoadResult(messages: [], error: nil)) }
            return
        }
        bridge.loadMessages { messages, error in
            DispatchQueue.main.async {
                completion(InboxLoadResult(messages: messages ?? [], error: error))
            }
        }
    }

    /// The Control-Panel-configured Inbox tab list, as fresh as the last completed
    /// `loadMessages`. `nil` when the bridge is absent (unit tests) or the app has
    /// no tabs configured.
    func tabs() -> PWInboxTabs? {
        bridge?.getTabs?()
    }

    /// Marks the supplied messages as read — both server-side and locally
    /// (persisted to `PWInboxStorage`). Idempotent, no-ops on empty input.
    func read(messages: [PWInboxMessageProtocol]) {
        let codes = messages.compactMap { $0.code }
        guard !codes.isEmpty, let bridge = bridge else { return }
        bridge.readMessages(withCodes: codes)
    }

    /// Performs the action associated with a message — server-side action
    /// status update plus local persistence.
    func performAction(message: PWInboxMessageProtocol) {
        guard let code = message.code, let bridge = bridge else { return }
        bridge.performActionForMessage(withCode: code)
    }

    /// Reports the open (status 3) alone; see `PWInbox.reportActionForMessageWithCode:`.
    func reportAction(message: PWInboxMessageProtocol) {
        guard let code = message.code, let bridge = bridge else { return }
        bridge.reportActionForMessage(withCode: code)
    }

    /// Reports a tap on a server button: the bridge sends the open (status 3) and the click (status 6).
    func reportButtonClick(message: PWInboxMessageProtocol, buttonId: String) {
        guard let code = message.code,
              let bridge = PWManagerBridge.shared().inboxBridge as? PWInboxButtonsBridge.Type else { return }
        bridge.reportButtonClickForMessage(withCode: code, buttonId: buttonId)
    }

    /// Deletes the supplied messages. The bridge persists the deleted flag
    /// to `PWInboxStorage` before sending the network request, so a
    /// process restart before the backend acknowledges the delete will not
    /// resurrect the message in the feed.
    func delete(messages: [PWInboxMessageProtocol]) {
        let codes = messages.compactMap { $0.code }
        guard !codes.isEmpty, let bridge = bridge else { return }
        bridge.deleteMessages(withCodes: codes)
    }

    /// Marks every currently-stored unread message as read in one batch.
    /// Goes through the bridge → `PWInbox.markAllMessagesAsRead`.
    func markAllAsRead() {
        bridge?.markAllMessagesAsRead()
    }

    /// Deletes every read message in one batch. Pinned messages and unread
    /// messages are preserved.
    func deleteAllRead() {
        bridge?.deleteAllReadMessages()
    }
}
#endif
