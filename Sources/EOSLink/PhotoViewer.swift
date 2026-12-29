import SwiftUI
import UIKit

/// One picture on the whole screen. Swipe sideways for the next one, pinch or
/// double tap to zoom, swipe down to close.
struct PhotoViewer: View {
    @ObservedObject var gallery: GalleryModel
    @State private var files: [CardFile]            // stays the same while the gallery grows
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var drag = CGSize.zero
    @State private var scale: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var moved = CGSize.zero          // where a zoomed picture was moved to

    init(gallery: GalleryModel, files: [CardFile], first: CardFile) {
        self.gallery = gallery
        _files = State(initialValue: files)
        _index = State(initialValue: files.firstIndex(of: first) ?? 0)
    }

    private var isZoomed: Bool { scale > 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.subheadline.weight(.semibold))
                    Text(details).font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .fontWeight(.semibold)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            GeometryReader { area in pages(area.size) }
                .clipped()
            bottomBar
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    private var file: CardFile { files[index] }

    private var details: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file)
        return "\(CameraClock.moment(file.time)), \(size)"
    }

    // MARK: Pages

    private func pages(_ size: CGSize) -> some View {
        ZStack {
            ForEach(max(index - 1, 0)..<min(index + 2, files.count), id: \.self) { page in
                let isCurrent = page == index
                PhotoPage(gallery: gallery, file: files[page], isCurrent: isCurrent)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(isCurrent ? scale * pinch : 1)
                    .offset(place(page, size))
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(dragging(size))
        .simultaneousGesture(pinching)
        .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) {
                if isZoomed { resetZoom() } else { scale = 3 }
            }
        }
    }

    private func place(_ page: Int, _ size: CGSize) -> CGSize {
        if isZoomed, page == index {
            return CGSize(width: moved.width + drag.width, height: moved.height + drag.height)
        }
        let sideways = isZoomed ? 0 : drag.width
        return CGSize(
            width: CGFloat(page - index) * (size.width + 20) + sideways,
            height: isZoomed || page != index ? 0 : max(drag.height, 0))
    }

    private func dragging(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { finger in
                if isZoomed {
                    drag = finger.translation
                } else if abs(finger.translation.width) > abs(finger.translation.height) {
                    drag = CGSize(width: finger.translation.width, height: 0)
                } else {
                    drag = CGSize(width: 0, height: finger.translation.height)
                }
            }
            .onEnded { finger in
                if !isZoomed, drag.height > 120 {
                    dismiss()
                    return
                }
                withAnimation(.easeOut(duration: 0.25)) {
                    if isZoomed {
                        moved = limited(
                            CGSize(width: moved.width + drag.width, height: moved.height + drag.height), size)
                    } else if drag.width != 0 {
                        let end = finger.predictedEndTranslation.width
                        if end < -size.width / 2, index < files.count - 1 { index += 1 }
                        if end > size.width / 2, index > 0 { index -= 1 }
                    }
                    drag = .zero
                }
            }
    }

    private var pinching: some Gesture {
        MagnifyGesture()
            .onChanged { pinch = $0.magnification }
            .onEnded { fingers in
                withAnimation(.easeOut(duration: 0.2)) {
                    scale = min(scale * fingers.magnification, 8)
                    pinch = 1
                    if scale <= 1.05 { resetZoom() }
                }
            }
    }

    private func resetZoom() {
        scale = 1
        moved = .zero
    }

    /// Keeps a zoomed picture from being moved off the screen.
    private func limited(_ offset: CGSize, _ size: CGSize) -> CGSize {
        let x = size.width * (scale - 1) / 2, y = size.height * (scale - 1) / 2
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    // MARK: Saving

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 8) {
            if let part = gallery.progress[file.id] { ProgressView(value: min(part, 1)) }
            if gallery.saved.contains(file.id) {
                Label("Saved", systemImage: "checkmark").font(.headline).frame(minHeight: 50)
            } else if gallery.saving != nil {
                HStack(spacing: 16) {
                    Text("Saving").font(.headline)
                    Button("Stop") { gallery.stopSaving() }.fontWeight(.semibold)
                }
                .frame(minHeight: 50)
            } else {
                WideButton(title: "Save to Photos") { gallery.save([file]) }
            }
            if let result = gallery.result, !gallery.saved.contains(file.id) {
                Text(result).font(.footnote).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Shows the small preview at once and the large one when it has arrived.
private struct PhotoPage: View {
    @ObservedObject var gallery: GalleryModel
    let file: CardFile
    let isCurrent: Bool
    @State private var large: UIImage?
    @State private var problem: String?

    var body: some View {
        ZStack {
            if let image = large ?? gallery.thumbnails[file.id] {
                Image(uiImage: image).resizable().scaledToFit()
            }
            if let problem {
                Text(problem)
                    .font(.subheadline)
                    .padding(10)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                    .padding(24)
            } else if large == nil, isCurrent, !file.isVideo {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.name)
        .task { await gallery.loadThumbnail(file) }
        .task(id: isCurrent) { await loadLarge() }
    }

    private func loadLarge() async {
        guard isCurrent, large == nil else { return }
        if file.isVideo {
            problem = "Save the video to watch it."
            return
        }
        problem = nil
        do {
            try await Task.sleep(for: .milliseconds(200))      // not while swiping past
            large = try await gallery.preview(file)
            if large == nil { problem = "No large preview in this file. Save it to see it." }
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
    }
}
