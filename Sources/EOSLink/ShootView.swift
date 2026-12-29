import SwiftUI
import UIKit

/// The main screen: live picture, the four exposure values and the shutter button.
struct ShootView: View {
    private enum Screen: String, Identifiable {
        case photos, settings, timer
        var id: String { rawValue }
    }

    /// What is open between the picture and the values.
    private enum Adjusting: Equatable {
        case nothing
        case value(UInt32)
        case focus
    }

    @ObservedObject var camera: CameraModel
    @ObservedObject var timer: ShotTimer
    @AppStorage("grid") private var showsGrid = false
    @State private var screen: Screen?
    @State private var adjusting = Adjusting.nothing

    var body: some View {
        GeometryReader { area in
            if area.size.width > area.size.height {
                HStack(spacing: 0) {
                    tools(isVertical: true).padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        picture
                        adjustment
                        dials
                    }
                    VStack(spacing: 14) {
                        modeSwitch
                        photosButton
                        shutter
                        focusButton
                    }
                    .frame(width: 150)
                }
            } else {
                VStack(spacing: 0) {
                    readouts
                    picture
                    Color.clear.frame(height: 68).overlay { adjustment }     // always there, so nothing jumps
                    dials
                    tools(isVertical: false)
                    modeSwitch
                    HStack {
                        photosButton
                        Spacer()
                        shutter
                        Spacer()
                        focusButton
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 16)
                }
            }
        }
        .sheet(item: $screen) { screen in
            switch screen {
            case .photos: GalleryView(gallery: camera.gallery)
            case .settings: SettingsView(camera: camera, gallery: camera.gallery)
            case .timer:
                TimerView(timer: timer, usesWiFi: true, isBulb: camera.isBulb) {
                    timer.start { plan in try await camera.timedRound(plan) }
                }
            }
        }
        .onChange(of: screen) { _, screen in camera.isCovered = screen == .photos }
        .onDisappear { camera.isCovered = false }
    }

    // MARK: Top

    private var readouts: some View {
        HStack {
            ReadoutItem(title: "Mode", value: text(CanonProperty.mode))
            ReadoutItem(title: "Quality", value: quality)
            ReadoutItem(title: "Shots left", value: shotsLeft)
            ReadoutItem(title: "Battery", value: text(CanonProperty.battery))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var quality: String {
        guard let value = camera.values[CanonProperty.quality] else { return "--" }
        let short = CanonLabel.shortQuality(value)
        return short.isEmpty ? "--" : short
    }

    private var shotsLeft: String {
        camera.values[CanonProperty.shotsLeft].map { "\($0.number)" } ?? "--"
    }

    private var picture: some View {
        Viewfinder(
            camera: camera, live: camera.live, showsGrid: showsGrid,
            countdown: timer.isRunning ? timer.status : nil)
    }

    // MARK: Values

    private func text(_ property: UInt32) -> String {
        camera.values[property].map { CanonLabel.text(property, $0) } ?? "--"
    }

    private func isLocked(_ property: UInt32) -> Bool {
        (camera.choices[property]?.count ?? 0) < 2
    }

    /// The camera's own pick if it doesn't leave this value to the owner.
    private func dialText(_ property: UInt32) -> String {
        if isLocked(property), let picked = camera.metered[property] {
            return CanonLabel.text(property, picked)
        }
        return text(property)
    }

    private var dials: some View {
        HStack(spacing: 0) {
            ForEach(CameraSetting.dials) { setting in
                Button { tapDial(setting.property) } label: {
                    VStack(spacing: 2) {
                        Text(dialText(setting.property))
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(color(setting.property))
                        Text(setting.title).font(.caption2).foregroundStyle(Theme.dim)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 8)
    }

    private func color(_ property: UInt32) -> Color {
        if adjusting == .value(property) { return Theme.accent }
        return isLocked(property) ? Theme.dim : .white
    }

    private func tapDial(_ property: UInt32) {
        if isLocked(property) {
            camera.say(CanonLabel.lockReason(property, mode: camera.values[CanonProperty.mode]))
        } else {
            adjusting = adjusting == .value(property) ? .nothing : .value(property)
        }
    }

    @ViewBuilder private var adjustment: some View {
        switch adjusting {
        case .nothing: EmptyView()
        case .focus: focusPanel
        case .value(let property): ruler(property)
        }
    }

    @ViewBuilder private func ruler(_ property: UInt32) -> some View {
        let list = camera.choices[property] ?? []
        if list.count > 1, let setting = CameraSetting.dials.first(where: { $0.property == property }) {
            VStack(spacing: 0) {
                ValueRuler(
                    title: setting.title,
                    names: list.map { CanonLabel.text(property, $0) },
                    index: camera.values[property].flatMap { list.firstIndex(of: $0) } ?? 0
                ) { index in
                    camera.set(property, to: list[index])
                }
                .id(property)
                Text(setting.hint)
                    .font(.caption)
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 12)
            }
        }
    }

    // MARK: Focus

    private var focusPanel: some View {
        HStack(spacing: 6) {
            Text("Near").foregroundStyle(Theme.dim)
            focusStep("chevron.left.2", "Much nearer", farther: false, size: 3)
            focusStep("chevron.left", "Nearer", farther: false, size: 1)
            Button { camera.showsPeaking.toggle() } label: {
                Text("Edges")
                    .foregroundStyle(camera.showsPeaking ? Theme.accent : Color.white)
                    .frame(minWidth: 60, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Mark sharp edges in red")
            .accessibilityAddTraits(camera.showsPeaking ? .isSelected : [])
            focusStep("chevron.right", "Farther", farther: true, size: 1)
            focusStep("chevron.right.2", "Much farther", farther: true, size: 3)
            Text("Far").foregroundStyle(Theme.dim)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private func focusStep(_ symbol: String, _ label: String, farther: Bool, size: UInt32) -> some View {
        Button { camera.moveFocus(farther: farther, size: size) } label: {
            Image(systemName: symbol)
                .frame(width: 44, height: 44)
                .background(Theme.panel, in: Circle())
        }
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    // MARK: Tools

    private func tools(isVertical: Bool) -> some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            Button { screen = .timer } label: {
                ToolLabel(symbol: "timer", title: "Timer").frame(maxWidth: .infinity)
            }
            Button { adjusting = adjusting == .focus ? .nothing : .focus } label: {
                ToolLabel(symbol: "scope", title: "Focus", isOn: adjusting == .focus)
                    .frame(maxWidth: .infinity)
            }
            Button { camera.nextZoom() } label: {
                ZoomLabel(live: camera.live).frame(maxWidth: .infinity)
            }
            Menu {
                Toggle("Grid", isOn: $showsGrid)
                Toggle("Brightness graph", isOn: $camera.showsHistogram)
                Toggle("Sharp edges in red", isOn: $camera.showsPeaking)
            } label: {
                ToolLabel(symbol: "square.grid.3x3", title: "Display").frame(maxWidth: .infinity)
            }
            Button { screen = .settings } label: {
                ToolLabel(symbol: "slider.horizontal.3", title: "Settings").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .frame(width: isVertical ? 64 : nil)
    }

    // MARK: Bottom

    private var modeSwitch: some View {
        TextSwitch(left: "Photo", right: "Video", isRight: camera.isVideo) { camera.choose(video: $0) }
            .disabled(camera.recordingSince != nil || timer.isRunning)
    }

    private var photosButton: some View {
        PhotosButton(gallery: camera.gallery) { screen = .photos }
    }

    @ViewBuilder private var shutter: some View {
        if timer.isRunning {
            ShutterButton(look: .stop, down: {}, up: { if !$0 { timer.stop() } })
        } else if camera.isVideo {
            ShutterButton(
                look: camera.recordingSince == nil ? .video : .stop,
                down: {}, up: { if !$0 { camera.startOrStopRecording() } })
        } else {
            ShutterButton(
                look: .picture, isLit: camera.isFocusing,
                down: { camera.shutterDown() }, up: { camera.shutterUp(cancelled: $0) })
        }
    }

    private var focusButton: some View {
        Button { camera.focusNow() } label: {
            Text("AF")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .frame(width: 50, height: 50)
                .background(Theme.panel, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Focus")
    }
}

/// Redraws with the live picture, so it is apart from the main screen.
private struct ZoomLabel: View {
    @ObservedObject var live: LiveView

    var body: some View {
        let zoom = live.picture?.frame.zoom ?? 1
        ToolLabel(symbol: "plus.magnifyingglass", title: zoom > 1 ? "Zoom \(zoom)x" : "Zoom", isOn: zoom > 1)
    }
}

/// Opens the gallery and shows the newest picture.
private struct PhotosButton: View {
    @ObservedObject var gallery: GalleryModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let newest = gallery.files.first, let image = gallery.thumbnails[newest.id] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 19, weight: .medium))
                }
            }
            .frame(width: 50, height: 50)
            .background(Theme.panel)
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photos")
        .task(id: gallery.files.first?.id) {
            if let newest = gallery.files.first { await gallery.loadThumbnail(newest) }
        }
    }
}
