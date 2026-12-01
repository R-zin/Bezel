import AppKit
import QuickLookThumbnailing
import SwiftUI

// MARK: - Model

struct ShelfItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var thumbnail: NSImage

    var name: String { url.lastPathComponent }
}

/// Temporary holding tray for files dropped onto the notch. Items are references to the
/// original files (nothing is copied), so dragging them out moves/copies the real file.
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []

    var urls: [URL] { items.map(\.url) }

    func add(_ urls: [URL]) {
        for url in urls where !items.contains(where: { $0.url == url }) {
            let item = ShelfItem(url: url, thumbnail: NSWorkspace.shared.icon(forFile: url.path))
            items.append(item)
            generateThumbnail(for: item)
        }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
    }

    func clear() {
        items.removeAll()
    }

    /// Swaps the whole shelf for new files (e.g. a freshly built .zip).
    func replaceAll(with urls: [URL]) {
        items.removeAll()
        add(urls)
    }

    private func generateThumbnail(for item: ShelfItem) {
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: 112, height: 112),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        let itemID = item.id
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            Task { @MainActor in
                guard let self, let index = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                self.items[index].thumbnail = NSImage(cgImage: cgImage, size: .zero)
            }
        }
    }
}

// MARK: - Views

struct FileShelfView: View {
    @ObservedObject var shelf: ShelfStore
    @ObservedObject var viewModel: NotchViewModel

    var body: some View {
        if shelf.items.isEmpty {
            DropZone(isTargeted: viewModel.isDropTargeted)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    DropActionPills(runner: viewModel.dropActions, urls: shelf.urls) { action in
                        viewModel.runDropAction(action)
                    }
                    Spacer(minLength: 4)
                    Button {
                        AirDropSender.send(shelf.urls)
                    } label: {
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(ChipButtonStyle(tint: .blue))
                    .help("AirDrop")

                    SharePickerButton(
                        urls: shelf.urls,
                        onPresent: { viewModel.setInteractionLocked(true) },
                        onDismiss: { viewModel.setInteractionLocked(false) }
                    )
                    .frame(width: 22, height: 22)
                    .help("Share…")

                    Button {
                        withAnimation(NotchViewModel.spring) { shelf.clear() }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Clear shelf")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(shelf.items) { item in
                            ShelfItemView(item: item) {
                                withAnimation(NotchViewModel.spring) { shelf.remove(item) }
                            }
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .overlay {
                if viewModel.isDropTargeted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

private struct DropZone: View {
    let isTargeted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(
                isTargeted ? Color.accentColor : Color.white.opacity(0.25),
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
            )
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isTargeted ? Color.accentColor.opacity(0.15) : Color.white.opacity(0.04))
            )
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: isTargeted ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                        .font(.system(size: 24, weight: .medium))
                    Text(isTargeted ? "Release to add" : "Drop files here")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Drag them back out or AirDrop them later")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .foregroundStyle(isTargeted ? Color.accentColor : Color.white.opacity(0.75))
            }
            .scaleEffect(isTargeted ? 1.02 : 1)
            .animation(NotchViewModel.spring, value: isTargeted)
    }
}

private struct ShelfItemView: View {
    let item: ShelfItem
    let onRemove: () -> Void

    // Explicit `State` storage (see `ScrubberBar`) so the package builds without Xcode.
    private let hoverState = State<Bool>(initialValue: false)

    private var isHovering: Bool {
        get { hoverState.wrappedValue }
        nonmutating set { hoverState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: item.thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 68)
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(isHovering ? 0.1 : 0))
        )
        .overlay(alignment: .topTrailing) {
            if isHovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.gray.opacity(0.8))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
        .onDrag {
            NSItemProvider(contentsOf: item.url) ?? NSItemProvider(object: item.url as NSURL)
        }
        .help(item.url.path)
    }
}

// MARK: - Sharing

enum AirDropSender {
    @MainActor
    static func send(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        if service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        }
    }
}

/// AppKit button that presents `NSSharingServicePicker` (AirDrop, Messages, Mail, …)
/// anchored to itself.
struct SharePickerButton: NSViewRepresentable {
    let urls: [URL]
    let onPresent: () -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(urls: urls, onPresent: onPresent, onDismiss: onDismiss)
    }

    func makeNSView(context: Context) -> NSButton {
        let image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
            ?? NSImage(named: NSImage.shareTemplateName)
            ?? NSImage()
        let button = NSButton(image: image, target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.urls = urls
        context.coordinator.onPresent = onPresent
        context.coordinator.onDismiss = onDismiss
    }

    @MainActor
    final class Coordinator: NSObject, NSSharingServicePickerDelegate {
        var urls: [URL]
        var onPresent: () -> Void
        var onDismiss: () -> Void

        init(urls: [URL], onPresent: @escaping () -> Void, onDismiss: @escaping () -> Void) {
            self.urls = urls
            self.onPresent = onPresent
            self.onDismiss = onDismiss
        }

        /// Presents the picker as a menu (`standardShareMenuItem`) rather than with
        /// `show(relativeTo:of:preferredEdge:)`. From a borderless, non-activating panel the
        /// popover path blocks the main thread on a synchronous XPC call to the share
        /// extension and freezes the app; the menu form lists the same services
        /// (AirDrop, Messages, Mail, …) without that round trip.
        @objc func share(_ sender: NSButton) {
            guard !urls.isEmpty else { return }
            let picker = NSSharingServicePicker(items: urls)
            picker.delegate = self

            let shareItem = picker.standardShareMenuItem
            let menu: NSMenu
            if let submenu = shareItem.submenu {
                shareItem.submenu = nil
                menu = submenu
            } else {
                menu = NSMenu()
                menu.addItem(shareItem)
            }

            onPresent()
            // `popUp` runs the menu's tracking loop and returns once it closes.
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
            onDismiss()
        }
    }
}
