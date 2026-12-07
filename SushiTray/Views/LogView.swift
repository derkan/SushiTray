import SwiftUI
import AppKit

/// Live tail of the server log in its own window.
struct LogView: View {
    @ObservedObject var logTailer: LogTailer
    @ObservedObject var config: AppConfig
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            LogTextView(
                text: logTailer.lines.isEmpty ? "No log output yet." : logTailer.lines.joined(separator: "\n"),
                isPlaceholder: logTailer.lines.isEmpty,
                follow: follow
            )
        }
        .frame(minWidth: 520, minHeight: 280)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
            Text(displayPath)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(config.logFilePath)
            Spacer()
            Toggle(isOn: $follow) {
                Label("Follow", systemImage: "arrow.down.to.line")
            }
            .toggleStyle(.button)
            .help("Scroll to new log lines as they arrive")
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(logTailer.lines.joined(separator: "\n"), forType: .string)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .disabled(logTailer.lines.isEmpty)
            Button {
                logTailer.clearDisplayedLines()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .disabled(logTailer.lines.isEmpty)
            .help("Clear the lines shown here; the log file is not changed")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: config.logFilePath)])
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .labelStyle(.iconOnly)
            .help("Show the log file in Finder")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var displayPath: String {
        (config.logFilePath as NSString).abbreviatingWithTildeInPath
    }
}

/// Non-wrapping, selectable log text. Following only moves the vertical position,
/// so the horizontal offset stays where the user left it.
private struct LogTextView: NSViewRepresentable {
    let text: String
    let isPlaceholder: Bool
    let follow: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.backgroundColor = .textBackgroundColor
        // Disable line wrapping; long lines scroll horizontally.
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        context.coordinator.attach(scrollView: scrollView, textView: textView)
        update(context.coordinator, textView: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        update(context.coordinator, textView: textView)
    }

    private func update(_ coordinator: Coordinator, textView: NSTextView) {
        let startedFollowing = follow && !coordinator.follow
        coordinator.follow = follow
        textView.textColor = isPlaceholder ? .secondaryLabelColor : .labelColor
        if textView.string != text {
            coordinator.replaceText(text)
        } else if startedFollowing {
            coordinator.scrollToBottom()
        }
    }

    final class Coordinator {
        var follow = false
        private weak var scrollView: NSScrollView?
        private weak var textView: NSTextView?
        private var frameObserver: NSObjectProtocol?

        deinit {
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        }

        func attach(scrollView: NSScrollView, textView: NSTextView) {
            self.scrollView = scrollView
            self.textView = textView
            // The document height settles after layout (first show, resize, new lines):
            // keep the last line in view whenever it changes while following.
            textView.postsFrameChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: textView, queue: .main
            ) { [weak self] _ in
                guard let self, self.follow else { return }
                self.scrollToBottom()
            }
        }

        func replaceText(_ text: String) {
            guard let scrollView, let textView else { return }
            let origin = scrollView.contentView.bounds.origin
            textView.string = text
            if follow { scrollToBottom() } else { scroll(to: origin) }
        }

        func scrollToBottom() {
            guard let scrollView, let textView else { return }
            if let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let clip = scrollView.contentView
            let maxY = max(0, textView.frame.height - clip.bounds.height)
            scroll(to: NSPoint(x: clip.bounds.origin.x, y: maxY))
        }

        private func scroll(to origin: NSPoint) {
            guard let scrollView else { return }
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
