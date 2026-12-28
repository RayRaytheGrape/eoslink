import SwiftUI
import UIKit

/// Phase 2: the pictures on the card. Tap to pick several, then save them in one tap.
/// Swipe down to go back.
struct GalleryView: View {
    @ObservedObject var camera: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UInt32> = []

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(camera.photos) { photo in
                        Tile(
                            photo: photo,
                            image: camera.thumbnails[photo.id],
                            isSelected: selected.contains(photo.id)
                        )
                        .onTapGesture { toggle(photo.id) }
                        .task { await camera.loadThumbnail(photo.id) }
                    }
                }
                if let status = camera.galleryStatus {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(Theme.dim)
                        .multilineTextAlignment(.center)
                        .padding(32)
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !selected.isEmpty {
                        Button("Clear") { selected = [] }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
        .task { await camera.loadGallery() }
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 8) {
            if let status = camera.saveStatus {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
            if camera.isSaving {
                ProgressView().tint(.white)
            } else if !selected.isEmpty {
                Button {
                    camera.save(Array(selected))
                    selected = []
                } label: {
                    Text("Save \(selected.count) to Photos")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            } else if camera.saveStatus == nil && !camera.photos.isEmpty {
                Text("Tap pictures to pick them")
                    .font(.footnote)
                    .foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    private func toggle(_ id: UInt32) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }
}

private struct Tile: View {
    let photo: CameraModel.Photo
    let image: UIImage?
    let isSelected: Bool

    var body: some View {
        Color(white: 0.12)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Text(photo.kind)
                    .font(.system(size: 10, weight: .semibold))
                    .shadow(color: .black, radius: 2)
                    .padding(5)
            }
            .overlay {
                if isSelected {
                    Rectangle().strokeBorder(Theme.accent, lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(photo.name)\(isSelected ? ", selected" : "")")
            .accessibilityAddTraits(.isButton)
    }
}
