import SwiftUI
import UIKit

/// The pictures on the card by day. Tap one to see it large, or select several
/// and save them in one tap. Swipe down to go back.
struct GalleryView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case jpg = "JPG"
        case raw = "RAW"
        case video = "Videos"
        var id: String { rawValue }

        func matches(_ file: CardFile) -> Bool {
            switch self {
            case .all: return true
            case .jpg: return file.isPicture && !file.isRaw
            case .raw: return file.isRaw
            case .video: return file.isVideo
            }
        }
    }

    private struct Day: Identifiable {
        let id: Int
        var files: [CardFile]
    }

    @ObservedObject var gallery: GalleryModel
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.all
    @State private var isSelecting = false
    @State private var selected: Set<UInt32> = []
    @State private var opened: CardFile?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    private var files: [CardFile] { gallery.files.filter { filter.matches($0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 2, pinnedViews: .sectionHeaders) {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.files) { tile($0) }
                        } header: {
                            header(day)
                        }
                    }
                }
                if let status = gallery.status { hint(status) }
                if gallery.status == nil, files.isEmpty { hint("Nothing here for \(filter.rawValue).") }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(isSelecting ? "\(selected.count) selected" : "Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isSelecting ? "Cancel" : "Select") {
                        isSelecting.toggle()
                        selected = []
                    }
                    .disabled(gallery.files.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
        .fullScreenCover(item: $opened) { file in
            PhotoViewer(gallery: gallery, files: files, first: file)
        }
        .task { await gallery.refreshIfNeeded() }
    }

    /// Files are sorted by time already, so a new day starts where the day changes.
    private var days: [Day] {
        var result: [Day] = []
        for file in files {
            let day = CameraClock.day(file.time)
            if result.last?.id == day {
                result[result.count - 1].files.append(file)
            } else {
                result.append(Day(id: day, files: [file]))
            }
        }
        return result
    }

    private func header(_ day: Day) -> some View {
        HStack {
            Text(CameraClock.dayTitle(day.id)).font(.subheadline.weight(.semibold))
            Spacer()
            if isSelecting {
                Button("Select day") { selected.formUnion(day.files.map { $0.id }) }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(.black.opacity(0.85))
    }

    private func tile(_ file: CardFile) -> some View {
        Tile(
            file: file, image: gallery.thumbnails[file.id],
            isSelected: selected.contains(file.id), isSaved: gallery.saved.contains(file.id))
            .onTapGesture {
                if !isSelecting {
                    opened = file
                } else if selected.contains(file.id) {
                    selected.remove(file.id)
                } else {
                    selected.insert(file.id)
                }
            }
            .task { await gallery.loadThumbnail(file) }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.dim)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(32)
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 8) {
            if let saving = gallery.saving {
                SavingRow(gallery: gallery, title: saving)
            } else if let result = gallery.result {
                Text(result)
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
            if isSelecting {
                WideButton(title: selected.isEmpty ? "Tap pictures to select them" : "Save \(selected.count) to Photos") {
                    gallery.save(files.filter { selected.contains($0.id) })
                    selected = []
                    isSelecting = false
                }
                .disabled(selected.isEmpty)
                .opacity(selected.isEmpty ? 0.5 : 1)
            } else {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }
}

/// Name, progress and a way to stop.
private struct SavingRow: View {
    @ObservedObject var gallery: GalleryModel
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Saving \(title)").font(.footnote).lineLimit(1)
                ProgressView(value: min(gallery.progress.values.max() ?? 0, 1))
            }
            Button("Stop") { gallery.stopSaving() }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
    }
}

private struct Tile: View {
    let file: CardFile
    let image: UIImage?
    let isSelected: Bool
    let isSaved: Bool

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    // The camera adds black bars to its thumbnails. This crops them off.
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(file.isVideo ? 1.34 : 1.13)
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Text(file.kind)
                    .font(.system(size: 10, weight: .semibold))
                    .shadow(color: .black, radius: 2)
                    .padding(5)
            }
            .overlay(alignment: .bottomLeading) {
                if isSaved {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .shadow(color: .black, radius: 2)
                        .padding(5)
                }
            }
            .overlay {
                if isSelected { Rectangle().strokeBorder(Theme.accent, lineWidth: 3) }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(file.name)\(isSaved ? ", saved" : "")")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
