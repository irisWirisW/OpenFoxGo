import AppKit
import Foundation

/// Manages smart auto-scrolling for chat `NSTableView`s inside an `NSScrollView`.
///
/// Behavior:
/// - Automatically stays pinned to the newest message only while the user is at the bottom
///   (or when `forceScrollToBottom == true`, e.g., right after sending a message or switching peers).
/// - The instant the user scrolls upward to inspect earlier messages, auto-scroll disengages
///   and incoming messages never pull the viewport back down — even when capped message buffers
///   trim older rows from the front.
/// - Skips redundant `reloadData()` calls when message IDs are unchanged.
/// - Tracks unread count accumulated while scrolled up so the host can display a subtle
///   "回到底部 / N 条新消息" floating pill.
@MainActor
final class ChatTableScrollController: NSObject {
    private weak var scrollView: NSScrollView?
    private weak var tableView: NSTableView?

    private(set) var isPinnedToBottom: Bool = true
    private(set) var unreadCountWhileScrolledUp: Int = 0
    private var lastMessageIDs: [String] = []
    private var lastObservedOriginY: CGFloat = 0
    private var isProgrammaticScroll: Bool = false
    private var pendingScrollToBottomAfterLayout: Bool = false

    /// Distance from the bottom edge (in points) within which downward scrolling re-pins to bottom.
    var bottomTolerance: CGFloat = 28

    /// Invoked whenever `isPinnedToBottom` or `unreadCountWhileScrolledUp` changes.
    var onScrollStateChanged: ((_ isPinnedToBottom: Bool, _ unreadCount: Int) -> Void)?

    init(scrollView: NSScrollView, tableView: NSTableView) {
        self.scrollView = scrollView
        self.tableView = tableView
        super.init()

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClipViewBoundsChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollViewFrameChanged(_:)),
            name: NSView.frameDidChangeNotification,
            object: scrollView
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Reconciles the table with the latest ordered list of message identifiers.
    func update(messageIDs: [String], forceScrollToBottom: Bool = false) {
        guard let scrollView, let tableView else { return }

        if messageIDs == lastMessageIDs {
            if forceScrollToBottom && !messageIDs.isEmpty {
                scrollToBottom()
            }
            return
        }

        if messageIDs.isEmpty {
            lastMessageIDs = []
            pendingScrollToBottomAfterLayout = false
            isProgrammaticScroll = true
            tableView.reloadData()
            tableView.tile()
            lastObservedOriginY = scrollView.contentView.bounds.origin.y
            isProgrammaticScroll = false
            updateState(pinned: true, unread: 0)
            return
        }

        let diff = Self.computeDiff(previous: lastMessageIDs, current: messageIDs)
        let wasEmpty = lastMessageIDs.isEmpty
        let shouldStickToBottom = forceScrollToBottom || wasEmpty || (isPinnedToBottom && isCurrentlyNearBottom())

        if shouldStickToBottom {
            lastMessageIDs = messageIDs
            isProgrammaticScroll = true
            tableView.reloadData()
            tableView.tile()
            isProgrammaticScroll = false

            if scrollView.contentView.bounds.height <= 1 {
                pendingScrollToBottomAfterLayout = true
                updateState(pinned: true, unread: 0)
            } else {
                scrollToBottom()
            }
        } else {
            let savedOrigin = scrollView.contentView.bounds.origin
            lastMessageIDs = messageIDs

            isProgrammaticScroll = true
            tableView.reloadData()
            tableView.tile()

            let rowStride = tableView.rowHeight + tableView.intercellSpacing.height
            let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
            let adjustedY = min(maxY, max(0, savedOrigin.y - CGFloat(diff.droppedFromFront) * rowStride))
            scrollView.contentView.scroll(to: NSPoint(x: savedOrigin.x, y: adjustedY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            lastObservedOriginY = scrollView.contentView.bounds.origin.y
            isProgrammaticScroll = false

            let nextUnread = unreadCountWhileScrolledUp + diff.newlyAppended
            updateState(pinned: false, unread: nextUnread)
        }
    }

    /// Explicitly jumps to the newest message and resumes auto-scrolling.
    func scrollToBottom() {
        guard let scrollView, let tableView else { return }
        pendingScrollToBottomAfterLayout = false
        let count = tableView.numberOfRows
        guard count > 0 else {
            updateState(pinned: true, unread: 0)
            return
        }

        isProgrammaticScroll = true
        tableView.tile()
        let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        lastObservedOriginY = scrollView.contentView.bounds.origin.y
        isProgrammaticScroll = false

        updateState(pinned: true, unread: 0)
    }

    /// Re-applies bottom pinning after visibility changes or layout passes if pinned.
    func syncAfterLayoutIfPinned() {
        guard let scrollView else { return }
        guard scrollView.contentView.bounds.height > 1 else { return }
        if pendingScrollToBottomAfterLayout || (isPinnedToBottom && !lastMessageIDs.isEmpty) {
            scrollToBottom()
        }
    }

    // MARK: - Scroll Observation

    @objc private func handleClipViewBoundsChanged(_ notification: Notification) {
        guard !isProgrammaticScroll, let scrollView, let tableView else { return }
        let clipBounds = scrollView.contentView.bounds
        guard clipBounds.height > 1 else { return }

        let currentY = clipBounds.origin.y
        let docHeight = tableView.bounds.height
        let distanceFromBottom = docHeight - clipBounds.maxY

        let nextPinned: Bool
        if docHeight <= clipBounds.height + 2 || distanceFromBottom <= 2 {
            nextPinned = true
        } else if currentY < lastObservedOriginY - 0.5 {
            // User scrolled upward — immediately release auto-scroll lock so incoming messages never yank back.
            nextPinned = false
        } else if distanceFromBottom <= bottomTolerance {
            nextPinned = true
        } else {
            nextPinned = false
        }

        lastObservedOriginY = currentY
        let nextUnread = nextPinned ? 0 : unreadCountWhileScrolledUp
        updateState(pinned: nextPinned, unread: nextUnread)
    }

    @objc private func handleScrollViewFrameChanged(_ notification: Notification) {
        guard !isProgrammaticScroll, let scrollView, let tableView else { return }
        let clipBounds = scrollView.contentView.bounds
        guard clipBounds.height > 1 else { return }

        if pendingScrollToBottomAfterLayout || (isPinnedToBottom && !lastMessageIDs.isEmpty) {
            scrollToBottom()
        } else if tableView.bounds.height <= clipBounds.height + 2 {
            updateState(pinned: true, unread: 0)
        }
    }

    private func isCurrentlyNearBottom() -> Bool {
        guard let scrollView, let tableView else { return true }
        let clipBounds = scrollView.contentView.bounds
        if clipBounds.height <= 1 {
            return isPinnedToBottom
        }
        let docHeight = tableView.bounds.height
        if docHeight <= clipBounds.height + 2 {
            return true
        }
        return (docHeight - clipBounds.maxY) <= bottomTolerance
    }

    private func updateState(pinned: Bool, unread: Int) {
        let changed = (isPinnedToBottom != pinned) || (unreadCountWhileScrolledUp != unread)
        isPinnedToBottom = pinned
        unreadCountWhileScrolledUp = unread
        if changed {
            onScrollStateChanged?(pinned, unread)
        }
    }

    // MARK: - Diff Helper (Test-Accessible)

    struct MessageListDiff: Equatable {
        var droppedFromFront: Int
        var newlyAppended: Int
    }

    static func computeDiff(previous: [String], current: [String]) -> MessageListDiff {
        guard !previous.isEmpty else {
            return MessageListDiff(droppedFromFront: 0, newlyAppended: current.count)
        }
        let droppedFromFront: Int
        if let firstNewID = current.first,
           let oldIdxOfFirst = previous.firstIndex(of: firstNewID) {
            droppedFromFront = oldIdxOfFirst
        } else {
            droppedFromFront = 0
        }

        let newlyAppended: Int
        if let lastOldID = previous.last,
           let newIdxOfLast = current.lastIndex(of: lastOldID) {
            newlyAppended = max(0, current.count - 1 - newIdxOfLast)
        } else {
            newlyAppended = current.count
        }
        return MessageListDiff(droppedFromFront: droppedFromFront, newlyAppended: newlyAppended)
    }
}
